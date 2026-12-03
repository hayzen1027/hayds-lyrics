import ActivityKit
import Combine
import Foundation
import SwiftUI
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
    let pipController = FloatingLyricsPiPController()
    private let lrclib = LRCLIBClient()
    private let keepAlive = BackgroundKeepAlive()

    private var pollTask: Task<Void, Never>?
    private var tickTimer: DispatchSourceTimer?
    private var tickCount: Int = 0
    private var pollIteration: Int = 0

    private var isLiveActivityEnabledByUser: Bool = true
    private var isRequestingActivity: Bool = false
    private var activityUpdateTask: Task<Void, Never>?
    private var hasPendingActivitySync: Bool = false
    private var pendingForceActivityUpdate: Bool = false
    private var activityUpdateStartedAt: Date = .distantPast
    private var lastActivityPushAt: Date = .distantPast
    private var lastSyncedLineForActivity: Int?
    private var lastSyncedTrackIdForActivity: String?
    private var lastSyncedPlayingForActivity: Bool?
    private var lastPushedActivityState: LyricsActivityAttributes.ContentState?
    private var currentActivityBackgroundPushes: Int = 0
    private var needsFreshForegroundActivity: Bool = true
    private var activityPushCount: Int = 0

    private var anchorDate: Date = Date()
    private var anchorPositionMs: Int = 0
    private var lastTickAt: Date = .distantPast
    private var lastPiPRenderAt: Date = .distantPast
    private var lastLocalSnapshotAt: Date = .distantPast
    private var lastWebFallbackPollAt: Date = .distantPast
    private var rateLimitedUntil: Date = .distantPast
    private var consecutiveEmptyPolls: Int = 0

    init(localBridge: SpotifyLocalBridge) {
        self.localBridge = localBridge
        keepAlive.onAudioTick = { [weak self] in
            self?.handleTick()
        }
        pipController.onTogglePlayPause = { [weak localBridge, weak self] shouldPlay in
            guard let localBridge, let self else { return }
            if shouldPlay != self.isPlaying {
                localBridge.togglePlayPause(currentlyPlaying: self.isPlaying)
            }
        }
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
                self.triggerLiveActivitySync(force: true)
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
        guard pollTask == nil else { return }
        needsFreshForegroundActivity = true
        keepAlive.startIfNeeded()
        refreshPiPFrame()
        startTickTimer()
        pollTask = Task(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            await Self.pruneActivities(keepOne: false)
            await self.runPollLoop()
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        stopTickTimer()
        activityUpdateTask?.cancel()
        activityUpdateTask = nil
        keepAlive.stop()
    }

    func handleScenePhaseChange(_ phase: ScenePhase) {
        switch phase {
        case .active:
            keepAlive.ensurePlaying()
            reconnectNow()
            if ProcessInfo.processInfo.isLowPowerModeEnabled {
                statusText = "Disable Low Power Mode so iOS updates Live Activities in background"
            } else if localBridge.isWebTokenRejected && localBridge.hasSavedToken {
                statusText = "Re-link Spotify in Settings to refresh locked-screen song changes"
            }
        case .inactive:
            if localBridge.hasSavedToken || currentTrack != nil {
                keepAlive.ensurePlaying()
            }
            if isLiveActivityEnabledByUser && currentTrack == nil && localBridge.hasSavedToken {
                triggerLiveActivitySync(force: true)
            }
        case .background:
            if localBridge.hasSavedToken || currentTrack != nil {
                keepAlive.ensurePlaying()
            }
        @unknown default:
            break
        }
    }

    /// Called when the app returns to foreground so any dropped local IPC socket recovers immediately.
    func reconnectNow() {
        if currentActivityBackgroundPushes >= 10 {
            needsFreshForegroundActivity = true
        }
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
        refreshPiPFrame()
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
        refreshPiPFrame()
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
            if currentTrack == nil && !localBridge.hasSavedToken {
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
        consecutiveEmptyPolls = 0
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
            capturedAt: snapshot.capturedAt,
            isFromWebAPI: false
        )
    }

    private func ingestPlaybackUpdate(
        track: TrackMetadata,
        serverIsPlaying: Bool,
        positionMs: Int,
        capturedAt: Date,
        isFromWebAPI: Bool
    ) async {
        let estimatedNow = currentPositionMs()
        let drift = abs(estimatedNow - positionMs)
        let driftThreshold = isFromWebAPI ? 2_500 : 450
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
                refreshPiPFrame()
                triggerLiveActivitySync(force: true)
            }
        } else if playStateChanged || !serverIsPlaying || drift > driftThreshold {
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
            refreshPiPFrame()
            triggerLiveActivitySync(force: true)
        }
    }

    // MARK: - Background Loops (Local IPC + Locked-Screen Web API Fallback)

    private func runPollLoop() async {
        while !Task.isCancelled {
            pollIteration += 1
            if localBridge.isActuallyConnected {
                if pollIteration % 2 == 0 {
                    localBridge.refreshStateNow()
                }
            } else {
                localBridge.reloadTokenIfNeeded()
                if localBridge.hasSavedToken || currentTrack != nil || UIApplication.shared.applicationState == .active {
                    keepAlive.ensurePlaying()
                }

                if UIApplication.shared.applicationState == .active {
                    localBridge.connectIfPossible()
                }

                if let token = localBridge.currentAccessToken,
                   !token.isEmpty,
                   !localBridge.isWebTokenRejected,
                   Date() >= rateLimitedUntil {
                    let now = Date()
                    let fallbackInterval: TimeInterval
                    if isPlaying, let track = currentTrack, (track.durationMs - currentPositionMs(at: now)) <= 1_800 {
                        fallbackInterval = 2.5
                    } else if now.timeIntervalSince(lastLocalSnapshotAt) < 12.0 {
                        fallbackInterval = 3.0
                    } else if currentTrack == nil {
                        fallbackInterval = 6.0
                    } else {
                        fallbackInterval = 8.0
                    }

                    if now.timeIntervalSince(lastWebFallbackPollAt) >= fallbackInterval {
                        lastWebFallbackPollAt = now
                        await pollWebAPIFallback(token: token)
                    }
                }
            }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private func startTickTimer() {
        stopTickTimer()
        tickCount = 0
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(250), leeway: .milliseconds(40))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.handleTick()
            }
        }
        timer.resume()
        tickTimer = timer
    }

    private func stopTickTimer() {
        tickTimer?.cancel()
        tickTimer = nil
    }

    private func handleTick() {
        let now = Date()
        guard now.timeIntervalSince(lastTickAt) >= 0.12 else { return }
        lastTickAt = now

        tickCount += 1
        if tickCount % 15 == 0 {
            if localBridge.hasSavedToken || currentTrack != nil {
                keepAlive.ensurePlaying()
            }
            writeRuntimeTelemetry()
        }

        if currentTrack != nil {
            let pos = currentPositionMs(at: now)
            displayPositionMs = pos
            var lineChanged = false
            if let lines = lyrics?.lines, !lines.isEmpty {
                let nextIdx = LRCParser.activeLineIndex(in: lines, positionMs: pos, userOffsetMs: userOffsetMs)
                if nextIdx != activeLineIndex {
                    activeLineIndex = nextIdx
                    lineChanged = true
                    triggerLiveActivitySync(force: false)
                }
            }
            if lineChanged || (isPlaying && now.timeIntervalSince(lastPiPRenderAt) >= 1.0) {
                refreshPiPFrame(at: now)
            }
        }
    }

    private func refreshPiPFrame(at date: Date = Date()) {
        lastPiPRenderAt = date
        guard let track = currentTrack else {
            pipController.updateFrame(
                trackTitle: "Hayd's Lyrics",
                artistName: localBridge.hasSavedToken ? "Spotify Linked" : "Spotify Companion",
                currentLine: "Play any song in Spotify",
                translatedLine: nil,
                nextLine: "Floating lyrics sync here automatically",
                direction: .ltr,
                isPlaying: false,
                progress: 0.0
            )
            return
        }

        let lines = lyrics?.lines ?? []
        let pos = currentPositionMs(at: date)
        let idx = LRCParser.activeLineIndex(in: lines, positionMs: pos, userOffsetMs: userOffsetMs)
        let current = idx.flatMap { lines.indices.contains($0) ? lines[$0] : nil }
        let next = idx.flatMap { lines.indices.contains($0 + 1) ? lines[$0 + 1] : nil }
        let duration = max(1, track.durationMs)
        let progress = min(1.0, max(0.0, Double(pos) / Double(duration)))

        pipController.updateFrame(
            trackTitle: track.name,
            artistName: track.artists,
            currentLine: current?.text ?? (lyrics?.isInstrumental == true ? "♪ Instrumental ♪" : "♪ … ♪"),
            translatedLine: showTranslation ? current?.translatedText : nil,
            nextLine: next?.text,
            direction: current?.direction ?? .ltr,
            isPlaying: isPlaying,
            progress: progress
        )
    }

    private func writeRuntimeTelemetry() {
        let stateLabel: String
        switch UIApplication.shared.applicationState {
        case .active: stateLabel = "active"
        case .inactive: stateLabel = "inactive"
        case .background: stateLabel = "background"
        @unknown default: stateLabel = "unknown"
        }
        let payload: [String: Any] = [
            "tickCount": tickCount,
            "appState": stateLabel,
            "hasSavedToken": localBridge.hasSavedToken,
            "audioPlaying": keepAlive.isCurrentlyPlaying,
            "audioRate": keepAlive.currentRate,
            "audioError": keepAlive.lastAudioError ?? NSNull(),
            "isPlaying": isPlaying,
            "posMs": displayPositionMs,
            "activeLineIndex": activeLineIndex ?? NSNull(),
            "activityPushCount": activityPushCount,
            "lowPowerMode": ProcessInfo.processInfo.isLowPowerModeEnabled,
            "frequentPushesEnabled": ActivityAuthorizationInfo().frequentPushesEnabled,
            "activitiesCount": Activity<LyricsActivityAttributes>.activities.count,
            "bgPushCount": currentActivityBackgroundPushes,
            "lastLineLength": lastPushedActivityState?.currentLine.count ?? 0
        ]
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("sync_telemetry.json")
            try? data.write(to: url, options: [.atomic, .noFileProtection])
        }
    }

    private func pollWebAPIFallback(token: String) async {
        guard let url = URL(string: "https://api.spotify.com/v1/me/player/currently-playing?additional_types=track") else {
            return
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 6
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.networkServiceType = .responsiveData
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let started = Date()
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            let finished = Date()
            let rttMs = Int(finished.timeIntervalSince(started) * 1000.0)
            guard let http = response as? HTTPURLResponse else { return }

            if http.statusCode == 204 {
                consecutiveEmptyPolls += 1
                if consecutiveEmptyPolls >= 2, isPlaying {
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
                localBridge.notifyWebTokenRejected()
                return
            }
            guard (200..<300).contains(http.statusCode) else { return }
            consecutiveEmptyPolls = 0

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
                capturedAt: finished,
                isFromWebAPI: true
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

    /// Non-blocking, coalescing Live Activity dispatcher; never drops pending line updates.
    private func triggerLiveActivitySync(force: Bool) {
        guard isLiveActivityEnabledByUser, (currentTrack != nil || localBridge.hasSavedToken) else { return }

        let targetTrackId = currentTrack?.id ?? "__idle__"
        if activityUpdateTask == nil,
           !force,
           lastSyncedLineForActivity == activeLineIndex,
           lastSyncedTrackIdForActivity == targetTrackId,
           lastSyncedPlayingForActivity == isPlaying {
            return
        }

        if let existingTask = activityUpdateTask {
            if Date().timeIntervalSince(activityUpdateStartedAt) > 3.5 {
                existingTask.cancel()
                activityUpdateTask = nil
                isRequestingActivity = false
            } else {
                hasPendingActivitySync = true
                if force {
                    pendingForceActivityUpdate = true
                }
                return
            }
        }

        hasPendingActivitySync = true
        pendingForceActivityUpdate = force
        activityUpdateStartedAt = Date()
        activityUpdateTask = Task(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            defer { self.activityUpdateTask = nil }

            repeat {
                self.hasPendingActivitySync = false
                let isForced = self.pendingForceActivityUpdate
                self.pendingForceActivityUpdate = false

                guard self.isLiveActivityEnabledByUser,
                      (self.currentTrack != nil || self.localBridge.hasSavedToken) else {
                    break
                }

                if !isForced {
                    let minInterval: TimeInterval = (UIApplication.shared.applicationState == .active) ? 0.35 : 8.0
                    let elapsed = Date().timeIntervalSince(self.lastActivityPushAt)
                    if elapsed < minInterval {
                        let remainingNs = UInt64((minInterval - elapsed) * 1_000_000_000)
                        try? await Task.sleep(nanoseconds: remainingNs)
                    }
                }

                guard !Task.isCancelled,
                      self.isLiveActivityEnabledByUser,
                      (self.currentTrack != nil || self.localBridge.hasSavedToken) else {
                    break
                }

                let loopTrackId = self.currentTrack?.id ?? "__idle__"
                let state = self.buildActivityContentState(at: Date())
                let hasUsableActivity = Activity<LyricsActivityAttributes>.activities.contains {
                    $0.activityState == .active || $0.activityState == .stale
                }

                if !self.needsFreshForegroundActivity,
                   hasUsableActivity,
                   self.lastPushedActivityState == state {
                    continue
                }

                self.lastSyncedLineForActivity = self.activeLineIndex
                self.lastSyncedTrackIdForActivity = loopTrackId
                self.lastSyncedPlayingForActivity = self.isPlaying
                self.lastActivityPushAt = Date()
                self.activityUpdateStartedAt = Date()

                let canRequest = (UIApplication.shared.applicationState != .background) && !self.isRequestingActivity
                let recreateInForeground = self.needsFreshForegroundActivity && (UIApplication.shared.applicationState == .active)
                if canRequest && (!hasUsableActivity || recreateInForeground) {
                    self.isRequestingActivity = true
                }
                let running = await Self.syncSingleActivity(
                    state: state,
                    canRequestNew: canRequest,
                    recreateInForeground: recreateInForeground
                )
                self.isRequestingActivity = false
                self.isLiveActivityRunning = running
                if running {
                    self.lastPushedActivityState = state
                    if recreateInForeground || !hasUsableActivity {
                        self.needsFreshForegroundActivity = false
                        self.currentActivityBackgroundPushes = 0
                    } else if UIApplication.shared.applicationState == .background {
                        self.currentActivityBackgroundPushes += 1
                    }
                    self.activityPushCount += 1
                }
            } while self.hasPendingActivitySync && !Task.isCancelled
        }
    }

    private nonisolated static func syncSingleActivity(
        state: LyricsActivityAttributes.ContentState,
        canRequestNew: Bool,
        recreateInForeground: Bool
    ) async -> Bool {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            return false
        }

        let content = ActivityContent(
            state: state,
            staleDate: Date().addingTimeInterval(1800),
            relevanceScore: 100.0
        )

        if recreateInForeground {
            for existing in Activity<LyricsActivityAttributes>.activities {
                await existing.end(nil, dismissalPolicy: .immediate)
            }
            guard canRequestNew else { return false }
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

        let usable = Activity<LyricsActivityAttributes>.activities.filter {
            $0.activityState == .active || $0.activityState == .stale
        }
        if usable.count > 1 {
            for duplicate in usable.dropFirst() {
                await duplicate.end(nil, dismissalPolicy: .immediate)
            }
        }

        if let active = usable.first {
            await active.update(content, alertConfiguration: nil, timestamp: Date())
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
        guard let track = currentTrack else {
            return LyricsActivityAttributes.ContentState(
                trackTitle: "Hayd's Lyrics",
                artistName: "Spotify Linked",
                currentLine: "Play any song in Spotify",
                translatedLine: nil,
                nextLine: "Lyrics sync here automatically",
                direction: .ltr,
                isPlaying: false,
                trackStartDate: nil,
                trackEndDate: nil
            )
        }

        let lines = lyrics?.lines ?? []
        let pos = currentPositionMs(at: date)
        let idx = LRCParser.activeLineIndex(in: lines, positionMs: pos, userOffsetMs: userOffsetMs)
        let current = idx.flatMap { lines.indices.contains($0) ? lines[$0] : nil }
        let next = idx.flatMap { lines.indices.contains($0 + 1) ? lines[$0 + 1] : nil }

        let duration = max(1, track.durationMs)
        let startDate: Date?
        let endDate: Date?
        if isPlaying {
            let startEpoch = (date.timeIntervalSince1970 - (Double(pos) / 1000.0)).rounded()
            let start = Date(timeIntervalSince1970: startEpoch)
            startDate = start
            endDate = start.addingTimeInterval(Double(duration) / 1000.0)
        } else {
            startDate = nil
            endDate = nil
        }

        return LyricsActivityAttributes.ContentState(
            trackTitle: track.name,
            artistName: track.artists,
            currentLine: current?.text ?? (lyrics?.isInstrumental == true ? "♪ Instrumental ♪" : "♪ … ♪"),
            translatedLine: showTranslation ? current?.translatedText : nil,
            nextLine: next?.text,
            direction: current?.direction ?? .ltr,
            isPlaying: isPlaying,
            trackStartDate: startDate,
            trackEndDate: endDate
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
