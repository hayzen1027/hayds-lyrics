import ActivityKit
import Combine
import Foundation
import UIKit
import WidgetKit

@MainActor
final class SpotifyPlaybackSync: ObservableObject {
    @Published private(set) var currentTrack: TrackMetadata?
    @Published private(set) var lyrics: SyncedLyrics?
    @Published private(set) var isPlaying: Bool = false
    @Published private(set) var displayPositionMs: Int = 0
    @Published private(set) var activeLineIndex: Int?
    @Published private(set) var statusText: String = "Link Spotify to stream synced lyrics"
    @Published private(set) var isLiveActivityRunning: Bool = false

    @Published var userOffsetMs: Int = 0 {
        didSet {
            let clamped = max(-2000, min(2000, userOffsetMs))
            if clamped != userOffsetMs {
                userOffsetMs = clamped
                return
            }
            if let trackId = currentTrack?.id {
                SharedStore.saveOffsetMs(clamped, forTrackId: trackId)
            }
            if let lines = lyrics?.lines, !lines.isEmpty {
                activeLineIndex = LRCParser.activeLineIndex(
                    in: lines,
                    positionMs: currentPositionMs(),
                    userOffsetMs: clamped
                )
            }
            persistWidgetSnapshot()
            Task { await pushLiveActivityUpdate(force: true) }
        }
    }

    @Published var showTranslation: Bool = true {
        didSet {
            persistWidgetSnapshot()
            Task { await pushLiveActivityUpdate(force: true) }
        }
    }

    let localBridge: SpotifyLocalBridge
    private let lrclib = LRCLIBClient()
    private var pollTask: Task<Void, Never>?
    private var tickTask: Task<Void, Never>?
    private var currentActivityID: String?

    private var anchorDate: Date = Date()
    private var anchorPositionMs: Int = 0
    private var lastSyncedLineForActivity: Int?

    init(localBridge: SpotifyLocalBridge) {
        self.localBridge = localBridge
        localBridge.onPlayerSnapshot = { [weak self] snapshot in
            guard let self else { return }
            Task { @MainActor in
                await self.ingestLocalSnapshot(snapshot)
            }
        }
        localBridge.onConnectionChanged = { [weak self] connected in
            guard let self else { return }
            if connected {
                if self.currentTrack == nil {
                    self.statusText = "Connected — play a track in Spotify"
                }
            } else {
                UIApplication.shared.isIdleTimerDisabled = false
                if self.currentTrack == nil {
                    self.statusText = "Link Spotify to stream synced lyrics"
                }
            }
        }
    }

    func start() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            await self?.runPollLoop()
        }
        tickTask = Task { [weak self] in
            await self?.runTickLoop()
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        tickTask?.cancel()
        tickTask = nil
    }

    func currentPositionMs(at date: Date = Date()) -> Int {
        guard isPlaying else { return anchorPositionMs }
        let elapsed = Int(date.timeIntervalSince(anchorDate) * 1000.0)
        let maxDuration = currentTrack?.durationMs ?? Int.max
        return min(maxDuration, max(0, anchorPositionMs + elapsed))
    }

    func seekToLine(_ line: LyricLine) {
        guard localBridge.isConnected else { return }
        let targetMs = max(0, line.timeMs - userOffsetMs)
        localBridge.seek(toPositionMs: targetMs)
        anchorDate = Date()
        anchorPositionMs = targetMs
        displayPositionMs = targetMs
        if let lines = lyrics?.lines {
            activeLineIndex = LRCParser.activeLineIndex(
                in: lines,
                positionMs: targetMs,
                userOffsetMs: userOffsetMs
            )
        }
        persistWidgetSnapshot()
        Task { await pushLiveActivityUpdate(force: true) }
    }

    func applyTranslations(_ translatedLines: [String]) {
        guard var current = lyrics, translatedLines.count == current.lines.count else { return }
        for idx in current.lines.indices {
            let trimmed = translatedLines[idx].trimmingCharacters(in: .whitespacesAndNewlines)
            current.lines[idx].translatedText = (trimmed.isEmpty || trimmed == current.lines[idx].text) ? nil : trimmed
        }
        self.lyrics = current
        persistWidgetSnapshot()
        Task { await pushLiveActivityUpdate(force: true) }
    }

    func toggleLiveActivity() async {
        if currentActivityID != nil {
            await endLiveActivity()
        } else {
            await startOrRestartLiveActivity()
        }
    }

    func startOrRestartLiveActivity() async {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            statusText = "Live Activities are disabled in iOS Settings."
            return
        }
        guard let track = currentTrack else {
            statusText = "Play a song on Spotify first to start CarPlay Live."
            return
        }

        await endLiveActivity()

        let attributes = LyricsActivityAttributes(
            trackTitle: track.name,
            artistName: track.artists
        )
        let state = buildActivityContentState(at: Date())
        do {
            let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(30))
            let activity = try Activity.request(attributes: attributes, content: content, pushType: nil)
            currentActivityID = activity.id
            isLiveActivityRunning = true
        } catch {
            statusText = "Live Activity unavailable: \(error.localizedDescription)"
        }
    }

    func endLiveActivity() async {
        if let activityID = currentActivityID {
            currentActivityID = nil
            await Self.endLiveActivity(id: activityID)
        }
        isLiveActivityRunning = false
    }

    // MARK: - Local IPC Ingestion & Background Loops

    private func ingestLocalSnapshot(_ snapshot: LocalPlayerSnapshot) async {
        if snapshot.isAdOrPodcast || snapshot.trackName.isEmpty {
            isPlaying = false
            UIApplication.shared.isIdleTimerDisabled = false
            statusText = snapshot.isAdOrPodcast ? "Podcast / Ad playing in Spotify" : "Play a song in Spotify"
            return
        }

        let track = TrackMetadata(
            id: snapshot.trackId,
            name: snapshot.trackName,
            artists: snapshot.artistName,
            album: snapshot.albumName,
            albumArtURL: nil,
            durationMs: max(1, snapshot.durationMs)
        )
        let posMs = min(max(1, snapshot.durationMs), snapshot.positionMs)
        let estimatedNow = currentPositionMs()
        let drift = abs(estimatedNow - posMs)
        let trackChanged = track.id != currentTrack?.id || track.name != currentTrack?.name

        isPlaying = snapshot.isPlaying
        UIApplication.shared.isIdleTimerDisabled = snapshot.isPlaying

        if trackChanged {
            currentTrack = track
            anchorDate = snapshot.capturedAt
            anchorPositionMs = posMs
            displayPositionMs = posMs
            userOffsetMs = SharedStore.loadOffsetMs(forTrackId: track.id)
            activeLineIndex = nil
            lastSyncedLineForActivity = nil
            statusText = "Searching LRCLIB…"

            let fetched = await lrclib.fetchLyrics(for: track)
            if currentTrack?.id == track.id {
                lyrics = fetched
                statusText = fetched.isSynced
                    ? "LRCLIB · \(fetched.lines.count) synced lines"
                    : (fetched.isInstrumental ? "Instrumental track" : "No time-synced lyrics on LRCLIB")
                persistWidgetSnapshot()
                await startOrRestartLiveActivity()
            }
        } else if !snapshot.isPlaying || drift > 450 {
            anchorDate = snapshot.capturedAt
            anchorPositionMs = posMs
            displayPositionMs = posMs
            persistWidgetSnapshot()
            await pushLiveActivityUpdate(force: true)
        }
    }

    private func runPollLoop() async {
        while !Task.isCancelled {
            if localBridge.isConnected {
                localBridge.refreshStateNow()
            } else if localBridge.hasSavedToken {
                localBridge.connectIfPossible()
            }
            try? await Task.sleep(for: .seconds(5))
        }
    }

    private func runTickLoop() async {
        while !Task.isCancelled {
            let now = Date()
            if currentTrack != nil {
                let pos = currentPositionMs(at: now)
                displayPositionMs = pos
                if let lines = lyrics?.lines, !lines.isEmpty {
                    let nextIdx = LRCParser.activeLineIndex(in: lines, positionMs: pos, userOffsetMs: userOffsetMs)
                    if nextIdx != activeLineIndex {
                        activeLineIndex = nextIdx
                        await pushLiveActivityUpdate()
                    }
                }
            }
            try? await Task.sleep(for: .milliseconds(120))
        }
    }

    // MARK: - Widget & Live Activity Sync

    private func persistWidgetSnapshot() {
        let snapshot = LyricsWidgetSnapshot(
            track: currentTrack,
            lines: lyrics?.lines ?? [],
            anchorDate: anchorDate,
            anchorPositionMs: anchorPositionMs,
            userOffsetMs: userOffsetMs,
            isPlaying: isPlaying,
            showTranslation: showTranslation
        )
        SharedStore.saveSnapshot(snapshot)
        WidgetCenter.shared.reloadTimelines(ofKind: "CarPlayLyricsWidget")
    }

    private func pushLiveActivityUpdate(force: Bool = false) async {
        guard let activityID = currentActivityID else { return }
        if !force && lastSyncedLineForActivity == activeLineIndex {
            return
        }
        lastSyncedLineForActivity = activeLineIndex
        let state = buildActivityContentState(at: Date())
        await Self.updateLiveActivity(id: activityID, state: state)
    }

    private nonisolated static func updateLiveActivity(
        id: String,
        state: LyricsActivityAttributes.ContentState
    ) async {
        guard let activity = Activity<LyricsActivityAttributes>.activities.first(where: { $0.id == id }) else {
            return
        }
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(25))
        await activity.update(content)
    }

    private nonisolated static func endLiveActivity(id: String) async {
        let ids = Activity<LyricsActivityAttributes>.activities.map(\.id)
        for existingId in ids where existingId == id {
            if let activity = Activity<LyricsActivityAttributes>.activities.first(where: { $0.id == existingId }) {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    private func buildActivityContentState(at date: Date) -> LyricsActivityAttributes.ContentState {
        let lines = lyrics?.lines ?? []
        let pos = currentPositionMs(at: date)
        let idx = LRCParser.activeLineIndex(in: lines, positionMs: pos, userOffsetMs: userOffsetMs)
        let current = idx.flatMap { lines.indices.contains($0) ? lines[$0] : nil }
        let next = idx.flatMap { lines.indices.contains($0 + 1) ? lines[$0 + 1] : nil }

        let duration = max(1, currentTrack?.durationMs ?? 1)
        let progress = min(1.0, max(0.0, Double(pos) / Double(duration)))
        let remainingSec = Double(max(0, duration - pos)) / 1000.0
        let endDate = isPlaying ? date.addingTimeInterval(remainingSec) : nil

        return LyricsActivityAttributes.ContentState(
            currentLine: current?.text ?? (lyrics?.isInstrumental == true ? "♪ Instrumental ♪" : "♪ … ♪"),
            translatedLine: showTranslation ? current?.translatedText : nil,
            nextLine: next?.text,
            direction: current?.direction ?? .ltr,
            isPlaying: isPlaying,
            progress: progress,
            trackEndDate: endDate
        )
    }
}
