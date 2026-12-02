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
            triggerLiveActivitySync(force: true)
        }
    }

    @Published var showTranslation: Bool = true {
        didSet {
            persistWidgetSnapshot()
            triggerLiveActivitySync(force: true)
        }
    }

    let localBridge: SpotifyLocalBridge
    private let lrclib = LRCLIBClient()
    private let keepAlive = BackgroundKeepAlive()

    private var pollTask: Task<Void, Never>?
    private var tickTask: Task<Void, Never>?

    private var isLiveActivityEnabledByUser: Bool = true
    private var isRequestingActivity: Bool = false
    private var activityUpdateTask: Task<Void, Never>?
    private var pendingForceActivityUpdate: Bool = false
    private var lastActivityPushAt: Date = .distantPast
    private var lastSyncedLineForActivity: Int?
    private var lastSyncedTrackIdForActivity: String?
    private var lastSyncedPlayingForActivity: Bool?

    private var anchorDate: Date = Date()
    private var anchorPositionMs: Int = 0
    private var lastLocalSnapshotAt: Date = .distantPast
    private var lastWebFallbackPollAt: Date = .distantPast
    private var rateLimitedUntil: Date = .distantPast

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
                self.keepAlive.startIfNeeded()
                if self.currentTrack == nil {
                    self.statusText = "Connected — play a track in Spotify"
                }
            } else {
                if self.currentTrack == nil {
                    self.statusText = self.localBridge.hasSavedToken
                        ? "Reconnecting to Spotify…"
                        : "Link Spotify to stream synced lyrics"
                }
            }
        }
        localBridge.onUnlinked = { [weak self] in
            guard let self else { return }
            self.handleSpotifyUnlinked()
        }
    }

    func start() {
        Task {
            await Self.pruneActivities(keepOne: false)
        }
        if localBridge.hasSavedToken {
            keepAlive.startIfNeeded()
        }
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
        activityUpdateTask?.cancel()
        activityUpdateTask = nil
        keepAlive.stop()
    }

    /// Called when the app returns to foreground so any dropped local IPC socket recovers immediately.
    func reconnectNow() {
        if localBridge.hasSavedToken {
            keepAlive.startIfNeeded()
        }
        localBridge.resetConnectionWatchdogAndReconnect()
        if localBridge.isActuallyConnected {
            localBridge.refreshStateNow()
        }
        if currentTrack != nil {
            triggerLiveActivitySync(force: true)
        }
    }

    func currentPositionMs(at date: Date = Date()) -> Int {
        guard isPlaying else { return anchorPositionMs }
        let elapsed = Int(date.timeIntervalSince(anchorDate) * 1000.0)
        let maxDuration = currentTrack?.durationMs ?? Int.max
        return min(maxDuration, max(0, anchorPositionMs + elapsed))
    }

    func seekToLine(_ line: LyricLine) {
        guard localBridge.isActuallyConnected else { return }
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
        triggerLiveActivitySync(force: true)
    }

    func applyTranslations(_ translatedLines: [String]) {
        guard var current = lyrics, translatedLines.count == current.lines.count else { return }
        for idx in current.lines.indices {
            let trimmed = translatedLines[idx].trimmingCharacters(in: .whitespacesAndNewlines)
            current.lines[idx].translatedText = (trimmed.isEmpty || trimmed == current.lines[idx].text) ? nil : trimmed
        }
        self.lyrics = current
        persistWidgetSnapshot()
        triggerLiveActivitySync(force: true)
    }

    func toggleLiveActivity() async {
        isLiveActivityEnabledByUser.toggle()
        if isLiveActivityEnabledByUser {
            guard ActivityAuthorizationInfo().areActivitiesEnabled else {
                isLiveActivityEnabledByUser = false
                isLiveActivityRunning = false
                statusText = "Live Activities are disabled in iOS Settings."
                return
            }
            if currentTrack == nil {
                statusText = "Play a song on Spotify first to start CarPlay Live."
            } else {
                triggerLiveActivitySync(force: true)
            }
        } else {
            activityUpdateTask?.cancel()
            activityUpdateTask = nil
            isLiveActivityRunning = false
            await Self.pruneActivities(keepOne: false)
        }
    }

    // MARK: - Playback Ingestion

    private func handleSpotifyUnlinked() {
        keepAlive.stop()
        UIApplication.shared.isIdleTimerDisabled = false
        currentTrack = nil
        lyrics = nil
        isPlaying = false
        displayPositionMs = 0
        activeLineIndex = nil
        statusText = "Link Spotify to stream synced lyrics"
        activityUpdateTask?.cancel()
        activityUpdateTask = nil
        isLiveActivityRunning = false
        persistWidgetSnapshot()
        Task {
            await Self.pruneActivities(keepOne: false)
        }
    }

    private func ingestLocalSnapshot(_ snapshot: LocalPlayerSnapshot) async {
        lastLocalSnapshotAt = Date()
        keepAlive.startIfNeeded()

        if snapshot.isAdOrPodcast || snapshot.trackName.isEmpty {
            isPlaying = false
            UIApplication.shared.isIdleTimerDisabled = false
            statusText = snapshot.isAdOrPodcast ? "Podcast / Ad playing in Spotify" : "Play a song in Spotify"
            triggerLiveActivitySync(force: true)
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
        await ingestPlaybackUpdate(
            track: track,
            serverIsPlaying: snapshot.isPlaying,
            positionMs: posMs,
            capturedAt: snapshot.capturedAt
        )
    }

    private func ingestPlaybackUpdate(
        track: TrackMetadata,
        serverIsPlaying: Bool,
        positionMs: Int,
        capturedAt: Date
    ) async {
        let estimatedNow = currentPositionMs()
        let drift = abs(estimatedNow - positionMs)
        let trackChanged = track.id != currentTrack?.id || track.name != currentTrack?.name
        let playStateChanged = isPlaying != serverIsPlaying

        isPlaying = serverIsPlaying
        UIApplication.shared.isIdleTimerDisabled = serverIsPlaying
        if serverIsPlaying {
            keepAlive.startIfNeeded()
        }

        if trackChanged {
            currentTrack = track
            anchorDate = capturedAt
            anchorPositionMs = positionMs
            displayPositionMs = positionMs
            userOffsetMs = SharedStore.loadOffsetMs(forTrackId: track.id)
            activeLineIndex = nil
            lastSyncedLineForActivity = nil
            statusText = "Searching LRCLIB…"

            // Immediately update Live Activity with the new track name/artist so CarPlay never shows stale song text
            triggerLiveActivitySync(force: true)

            let fetched = await lrclib.fetchLyrics(for: track)
            if currentTrack?.id == track.id {
                lyrics = fetched
                statusText = fetched.isSynced
                    ? "LRCLIB · \(fetched.lines.count) synced lines"
                    : (fetched.isInstrumental ? "Instrumental track" : "No time-synced lyrics on LRCLIB")
                if !fetched.lines.isEmpty {
                    activeLineIndex = LRCParser.activeLineIndex(
                        in: fetched.lines,
                        positionMs: currentPositionMs(),
                        userOffsetMs: userOffsetMs
                    )
                }
                persistWidgetSnapshot()
                triggerLiveActivitySync(force: true)
            }
        } else if playStateChanged || !serverIsPlaying || drift > 450 {
            anchorDate = capturedAt
            anchorPositionMs = positionMs
            displayPositionMs = positionMs
            if let lines = lyrics?.lines, !lines.isEmpty {
                activeLineIndex = LRCParser.activeLineIndex(
                    in: lines,
                    positionMs: positionMs,
                    userOffsetMs: userOffsetMs
                )
            }
            persistWidgetSnapshot()
            triggerLiveActivitySync(force: true)
        }
    }

    // MARK: - Background Loops (Local IPC + Locked-Screen Web API Fallback)

    private func runPollLoop() async {
        while !Task.isCancelled {
            if localBridge.isActuallyConnected {
                localBridge.refreshStateNow()
            } else {
                if localBridge.hasSavedToken {
                    keepAlive.startIfNeeded()
                } else {
                    keepAlive.stop()
                }

                if UIApplication.shared.applicationState == .active {
                    localBridge.connectIfPossible()
                }

                if let token = localBridge.currentAccessToken,
                   !token.isEmpty,
                   Date() >= rateLimitedUntil,
                   Date().timeIntervalSince(lastLocalSnapshotAt) >= 6.0,
                   Date().timeIntervalSince(lastWebFallbackPollAt) >= 10.0 {
                    lastWebFallbackPollAt = Date()
                    await pollWebAPIFallback(token: token)
                }
            }
            try? await Task.sleep(for: .seconds(4))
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
                        triggerLiveActivitySync(force: false)
                    }
                }
            }
            try? await Task.sleep(for: .milliseconds(120))
        }
    }

    private func pollWebAPIFallback(token: String) async {
        guard let url = URL(string: "https://api.spotify.com/v1/me/player/currently-playing?additional_types=track") else {
            return
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 6
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let started = Date()
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            let finished = Date()
            let rttMs = Int(finished.timeIntervalSince(started) * 1000.0)
            guard let http = response as? HTTPURLResponse else { return }

            if http.statusCode == 204 {
                if isPlaying {
                    isPlaying = false
                    triggerLiveActivitySync(force: true)
                }
                return
            }
            if http.statusCode == 429 {
                let retryAfter = Int(http.value(forHTTPHeaderField: "Retry-After") ?? "15") ?? 15
                rateLimitedUntil = Date().addingTimeInterval(TimeInterval(max(5, retryAfter)))
                return
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                return
            }
            guard (200..<300).contains(http.statusCode) else { return }

            let decoded = try JSONDecoder().decode(SpotifyCurrentlyPlayingResponse.self, from: data)
            guard let item = decoded.item else { return }

            let rawProgress = decoded.progressMs ?? 0
            let compensated = decoded.isPlaying ? rawProgress + (rttMs / 2) : rawProgress
            let track = TrackMetadata(
                id: item.id,
                name: item.name,
                artists: item.artists.map(\.name).joined(separator: ", "),
                album: item.album?.name ?? "",
                albumArtURL: item.album?.images.first?.url,
                durationMs: max(1, item.durationMs)
            )
            await ingestPlaybackUpdate(
                track: track,
                serverIsPlaying: decoded.isPlaying,
                positionMs: min(max(1, item.durationMs), compensated),
                capturedAt: finished
            )
        } catch {
            // Silently ignore transient network hiccups during background fallback
        }
    }

    // MARK: - Widget & Non-Blocking Singleton Live Activity Sync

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

    /// Non-blocking, coalescing Live Activity dispatcher; safe to invoke from the 120ms tick loop.
    private func triggerLiveActivitySync(force: Bool) {
        guard isLiveActivityEnabledByUser, currentTrack != nil else { return }

        if !force,
           lastSyncedLineForActivity == activeLineIndex,
           lastSyncedTrackIdForActivity == currentTrack?.id,
           lastSyncedPlayingForActivity == isPlaying {
            return
        }

        if activityUpdateTask != nil {
            if force {
                pendingForceActivityUpdate = true
            }
            return
        }

        pendingForceActivityUpdate = force
        activityUpdateTask = Task { [weak self] in
            guard let self else { return }
            defer { self.activityUpdateTask = nil }

            repeat {
                let isForced = self.pendingForceActivityUpdate
                self.pendingForceActivityUpdate = false

                guard self.isLiveActivityEnabledByUser, let track = self.currentTrack else {
                    break
                }

                if !isForced {
                    let elapsed = Date().timeIntervalSince(self.lastActivityPushAt)
                    if elapsed < 0.35 {
                        let remainingNs = UInt64((0.35 - elapsed) * 1_000_000_000)
                        try? await Task.sleep(nanoseconds: remainingNs)
                    }
                }

                guard !Task.isCancelled,
                      self.isLiveActivityEnabledByUser,
                      self.currentTrack != nil else {
                    break
                }

                let state = self.buildActivityContentState(at: Date())
                self.lastSyncedLineForActivity = self.activeLineIndex
                self.lastSyncedTrackIdForActivity = track.id
                self.lastSyncedPlayingForActivity = self.isPlaying
                self.lastActivityPushAt = Date()

                let canRequest = (UIApplication.shared.applicationState == .active) && !self.isRequestingActivity
                if canRequest && Activity<LyricsActivityAttributes>.activities.isEmpty {
                    self.isRequestingActivity = true
                }
                let running = await Self.syncSingleActivity(state: state, canRequestNew: canRequest)
                self.isRequestingActivity = false
                self.isLiveActivityRunning = running
            } while self.pendingForceActivityUpdate && !Task.isCancelled
        }
    }

    private nonisolated static func syncSingleActivity(
        state: LyricsActivityAttributes.ContentState,
        canRequestNew: Bool
    ) async -> Bool {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            return false
        }

        let existing = Activity<LyricsActivityAttributes>.activities
        if existing.count > 1 {
            for duplicate in existing.dropFirst() {
                await duplicate.end(nil, dismissalPolicy: .immediate)
            }
        }

        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(300))

        if let active = existing.first {
            await active.update(content)
            return true
        }

        guard canRequestNew else {
            return false
        }

        do {
            _ = try Activity.request(
                attributes: LyricsActivityAttributes(),
                content: content,
                pushType: nil
            )
            return true
        } catch {
            return false
        }
    }

    private nonisolated static func pruneActivities(keepOne: Bool) async {
        let all = Activity<LyricsActivityAttributes>.activities
        let targets = keepOne ? Array(all.dropFirst()) : all
        for activity in targets {
            await activity.end(nil, dismissalPolicy: .immediate)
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

        return LyricsActivityAttributes.ContentState(
            trackTitle: currentTrack?.name ?? "Hayd's Lyrics",
            artistName: currentTrack?.artists ?? "",
            currentLine: current?.text ?? (lyrics?.isInstrumental == true ? "♪ Instrumental ♪" : "♪ … ♪"),
            translatedLine: showTranslation ? current?.translatedText : nil,
            nextLine: next?.text,
            direction: current?.direction ?? .ltr,
            isPlaying: isPlaying,
            progress: progress
        )
    }
}

private struct SpotifyCurrentlyPlayingResponse: Decodable {
    let isPlaying: Bool
    let progressMs: Int?
    let item: SpotifyTrackItem?

    enum CodingKeys: String, CodingKey {
        case isPlaying = "is_playing"
        case progressMs = "progress_ms"
        case item
    }
}

private struct SpotifyTrackItem: Decodable {
    let id: String
    let name: String
    let durationMs: Int
    let artists: [SpotifyArtist]
    let album: SpotifyAlbum?

    enum CodingKeys: String, CodingKey {
        case id, name, artists, album
        case durationMs = "duration_ms"
    }
}

private struct SpotifyArtist: Decodable {
    let name: String
}

private struct SpotifyAlbum: Decodable {
    let name: String
    let images: [SpotifyImage]
}

private struct SpotifyImage: Decodable {
    let url: String
}
