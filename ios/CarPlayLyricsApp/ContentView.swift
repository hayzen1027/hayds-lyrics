import SwiftUI
import Translation
import UIKit

struct ContentView: View {
    @ObservedObject var localBridge: SpotifyLocalBridge
    @ObservedObject var sync: SpotifyPlaybackSync
    @ObservedObject private var pipController: FloatingLyricsPiPController

    @AppStorage("hayds_target_lang") private var targetLangCode: String = "en"
    @State private var translationConfig: TranslationSession.Configuration?
    @State private var showingSettings = false
    @State private var showingOffsetDrawer = false

    init(localBridge: SpotifyLocalBridge, sync: SpotifyPlaybackSync) {
        self.localBridge = localBridge
        self.sync = sync
        self.pipController = sync.pipController
    }

    private let supportedTargetLanguages: [(code: String, label: String, short: String)] = [
        ("off", "Original Only (No Translation)", "Off"),
        ("en", "English", "EN"),
        ("es", "Spanish · Español", "ES"),
        ("ja", "Japanese · 日本語", "JA"),
        ("ko", "Korean · 한국어", "KO"),
        ("zh-Hans", "Chinese · 简体中文", "ZH"),
        ("zh-Hant", "Chinese · 繁體中文", "繁中"),
        ("ar", "Arabic · العربية", "AR"),
        ("hi", "Hindi · हिन्दी", "HI"),
        ("fr", "French · Français", "FR"),
        ("de", "German · Deutsch", "DE"),
        ("pt", "Portuguese · Português", "PT")
    ]

    var body: some View {
        ZStack {
            PiPHostRepresentable(pipController: pipController)
                .frame(width: 160, height: 44)
                .allowsHitTesting(false)

            ambientArtworkBackdrop
                .ignoresSafeArea()

            VStack(spacing: 12) {
                topPlayerCard
                lyricsStage
                bottomFloatingDock
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 10)
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showingSettings) {
            SettingsSheetView(localBridge: localBridge, sync: sync)
                .preferredColorScheme(.dark)
        }
        .onAppear {
            sync.showTranslation = (targetLangCode != "off")
        }
        .onChange(of: sync.lyrics?.trackId) { _, _ in
            triggerBatchTranslation()
        }
        .onChange(of: targetLangCode) { _, newCode in
            if newCode == "off" {
                sync.showTranslation = false
            } else {
                sync.showTranslation = true
                triggerBatchTranslation()
            }
        }
        .translationTask(translationConfig) { session in
            await translateCurrentLyrics(using: session)
        }
    }

    // MARK: - Ambient Blurred Album Artwork Backdrop

    private var ambientArtworkBackdrop: some View {
        GeometryReader { geo in
            ZStack {
                Color(red: 0.03, green: 0.04, blue: 0.08)

                if let uiImage = localBridge.currentArtwork {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width * 1.35, height: geo.size.height * 1.35)
                        .saturation(1.45)
                        .blur(radius: 78)
                        .opacity(0.58)
                        .position(x: geo.size.width / 2, y: geo.size.height * 0.42)
                        .animation(.easeInOut(duration: 0.8), value: sync.currentTrack?.id)
                } else {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [
                                    Color(red: 0.08, green: 0.65, blue: 0.52).opacity(0.28),
                                    Color.clear
                                ],
                                center: .center,
                                startRadius: 10,
                                endRadius: 280
                            )
                        )
                        .frame(width: 480, height: 480)
                        .offset(x: -90, y: -180)

                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [
                                    Color(red: 0.16, green: 0.52, blue: 0.92).opacity(0.24),
                                    Color.clear
                                ],
                                center: .center,
                                startRadius: 10,
                                endRadius: 300
                            )
                        )
                        .frame(width: 500, height: 500)
                        .offset(x: 110, y: 190)
                }

                LinearGradient(
                    colors: [
                        Color.black.opacity(0.42),
                        Color(red: 0.03, green: 0.04, blue: 0.08).opacity(0.68),
                        Color(red: 0.02, green: 0.03, blue: 0.06).opacity(0.90)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
    }

    // MARK: - Top Glass Now Playing Header

    private var topPlayerCard: some View {
        VStack(spacing: 11) {
            HStack(spacing: 13) {
                albumArtworkThumbnail

                VStack(alignment: .leading, spacing: 3) {
                    Text(sync.currentTrack?.name ?? "Hayd's Lyrics")
                        .font(.system(.headline, design: .rounded, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    Text(sync.currentTrack?.artists ?? "Real-Time CarPlay Companion")
                        .font(.system(.subheadline, design: .rounded, weight: .medium))
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        Circle()
                            .fill(localBridge.isConnected ? Color.mint : Color.white.opacity(0.35))
                            .frame(width: 6, height: 6)

                        Text(sync.statusText)
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .foregroundStyle(.white.opacity(0.56))
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                HStack(spacing: 8) {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        pipController.toggleAutoPiP()
                    } label: {
                        Image(systemName: pipController.isAutoPiPEnabled ? "pip.fill" : "pip")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(pipController.isAutoPiPEnabled ? Color.black : Color.white)
                            .frame(width: 34, height: 34)
                            .background(
                                Circle().fill(
                                    pipController.isAutoPiPEnabled
                                        ? AnyShapeStyle(
                                            LinearGradient(
                                                colors: [Color.mint, Color.cyan],
                                                startPoint: .topLeading,
                                                endPoint: .bottomTrailing
                                            )
                                        )
                                        : AnyShapeStyle(Color.white.opacity(0.12))
                                )
                            )
                    }
                    .accessibilityLabel("Toggle Floating PiP Lyrics")

                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        Task { await sync.toggleLiveActivity() }
                    } label: {
                        Image(systemName: sync.isLiveActivityRunning ? "car.fill" : "car")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(sync.isLiveActivityRunning ? Color.black : Color.white)
                            .frame(width: 34, height: 34)
                            .background(
                                Circle().fill(
                                    sync.isLiveActivityRunning
                                        ? AnyShapeStyle(
                                            LinearGradient(
                                                colors: [Color.mint, Color.cyan],
                                                startPoint: .topLeading,
                                                endPoint: .bottomTrailing
                                            )
                                        )
                                        : AnyShapeStyle(Color.white.opacity(0.12))
                                )
                            )
                    }
                    .accessibilityLabel("Toggle CarPlay Live Activity")

                    Button {
                        showingSettings = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.white.opacity(0.9))
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(Color.white.opacity(0.12)))
                    }
                    .accessibilityLabel("Settings")
                }
            }

            if let track = sync.currentTrack, track.durationMs > 0 {
                let clampedPos = min(track.durationMs, max(0, sync.displayPositionMs))
                let progress = Double(clampedPos) / Double(track.durationMs)

                VStack(spacing: 5) {
                    GeometryReader { barGeo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.white.opacity(0.14))
                            Capsule()
                                .fill(
                                    LinearGradient(
                                        colors: [.mint, .cyan],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                .frame(width: max(6, barGeo.size.width * progress))
                        }
                    }
                    .frame(height: 4)

                    HStack {
                        Text(Self.formatMilliseconds(clampedPos))
                        Spacer()
                        Text("-\(Self.formatMilliseconds(max(0, track.durationMs - clampedPos)))")
                    }
                    .font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.46))
                }
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.white.opacity(0.13), lineWidth: 0.8)
        )
        .shadow(color: .black.opacity(0.28), radius: 16, y: 8)
    }

    @ViewBuilder
    private var albumArtworkThumbnail: some View {
        if let uiImage = localBridge.currentArtwork {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFill()
                .frame(width: 60, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6)
                )
                .shadow(color: .black.opacity(0.4), radius: 8, y: 4)
        } else if let urlStr = sync.currentTrack?.albumArtURL, let url = URL(string: urlStr) {
            AsyncImage(url: url) { phase in
                if let image = phase.image {
                    image
                        .resizable()
                        .scaledToFill()
                } else {
                    artworkPlaceholder
                }
            }
            .frame(width: 60, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        } else {
            artworkPlaceholder
        }
    }

    private var artworkPlaceholder: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [
                        Color(red: 0.10, green: 0.72, blue: 0.56).opacity(0.55),
                        Color(red: 0.14, green: 0.52, blue: 0.88).opacity(0.45)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .frame(width: 60, height: 60)
            .overlay {
                Image(systemName: sync.isPlaying ? "waveform" : "music.quarternote.3")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(.white)
                    .symbolEffect(.variableColor.iterative, isActive: sync.isPlaying)
            }
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6)
            )
    }

    // MARK: - Flowing Time-Synced Lyrics Stage

    @ViewBuilder
    private var lyricsStage: some View {
        if let lines = sync.lyrics?.lines, !lines.isEmpty {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 22) {
                        ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                            let isActive = (index == sync.activeLineIndex)
                            let activeRef = sync.activeLineIndex ?? -1
                            let distance = activeRef >= 0 ? abs(index - activeRef) : index

                            LyricRowView(
                                line: line,
                                isActive: isActive,
                                distance: distance,
                                showTranslation: sync.showTranslation,
                                activeTrigger: sync.activeLineIndex
                            ) {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                sync.seekToLine(line)
                            }
                            .id(index)
                        }
                    }
                    .padding(.vertical, 90)
                    .padding(.horizontal, 8)
                }
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: .black, location: 0.09),
                            .init(color: .black, location: 0.91),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .onChange(of: sync.activeLineIndex) { _, newValue in
                    guard let newValue else { return }
                    withAnimation(.spring(response: 0.46, dampingFraction: 0.86)) {
                        proxy.scrollTo(newValue, anchor: UnitPoint(x: 0.5, y: 0.38))
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let plainLines = sync.lyrics?.plainLines, !plainLines.isEmpty {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    Label("Unsynced Lyrics", systemImage: "text.alignleft")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.mint)
                        .padding(.bottom, 4)

                    ForEach(Array(plainLines.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(size: 18, weight: .medium, design: .rounded))
                            .foregroundStyle(.white.opacity(0.86))
                            .frame(maxWidth: .infinity, alignment: ScriptDirection.detect(in: line) == .rtl ? .trailing : .leading)
                    }
                }
                .padding(20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            emptyStateCard
        }
    }

    private var emptyStateCard: some View {
        VStack(spacing: 18) {
            Spacer()

            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [Color.mint.opacity(0.24), Color.cyan.opacity(0.14)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 84, height: 84)

                Image(systemName: localBridge.isConnected ? "music.quarternote.3" : "iphone.radiowaves.left.and.right")
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [.mint, .cyan],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            }

            VStack(spacing: 8) {
                Text(
                    localBridge.isConnected
                        ? (sync.currentTrack != nil ? "No Synced Lyrics Found" : "Ready for Music")
                        : "Connect Your Spotify App"
                )
                .font(.system(.title3, design: .rounded, weight: .bold))
                .foregroundStyle(.white)

                Text(
                    localBridge.isConnected
                        ? (sync.currentTrack != nil
                            ? "LRCLIB doesn't have time-synced lyrics for this track yet."
                            : "Play any song in Spotify — synced multilingual lyrics will stream here and onto your CarPlay Dashboard.")
                        : "Link directly to Spotify on this iPhone for instant track & lyric sync with zero cloud rate limits."
                )
                .font(.system(.subheadline, design: .rounded))
                .foregroundStyle(.white.opacity(0.64))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            }

            if !localBridge.isConnected {
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    if localBridge.resolvedClientID.isEmpty {
                        showingSettings = true
                    } else {
                        localBridge.authorizeWithSpotifyApp()
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: localBridge.resolvedClientID.isEmpty ? "gearshape.fill" : "bolt.horizontal.fill")
                        Text(localBridge.resolvedClientID.isEmpty ? "Set Up Spotify Client ID" : "Link Spotify App")
                    }
                    .font(.system(.subheadline, design: .rounded, weight: .bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 12)
                    .background(
                        Capsule().fill(
                            LinearGradient(
                                colors: [.mint, .cyan],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                    )
                }
                .padding(.top, 4)
            }

            if let err = localBridge.lastError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Bottom Floating Glass Dock (Translation, Transport, Offset Drawer)

    private var bottomFloatingDock: some View {
        VStack(spacing: 10) {
            if showingOffsetDrawer {
                VStack(spacing: 8) {
                    HStack {
                        Label("Bluetooth Audio Offset", systemImage: "speaker.wave.2.fill")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.78))

                        Spacer()

                        HStack(spacing: 6) {
                            offsetStepButton("-50", delta: -50)
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                sync.userOffsetMs = 0
                            } label: {
                                Text("\(sync.userOffsetMs >= 0 ? "+" : "")\(sync.userOffsetMs) ms")
                                    .font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
                                    .foregroundStyle(.mint)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Capsule().fill(Color.mint.opacity(0.15)))
                            }
                            offsetStepButton("+50", delta: 50)
                        }
                    }

                    Slider(
                        value: Binding(
                            get: { Double(sync.userOffsetMs) },
                            set: { sync.userOffsetMs = Int(($0 / 25.0).rounded()) * 25 }
                        ),
                        in: -2000...2000,
                        step: 25
                    )
                    .tint(.mint)
                }
                .padding(.horizontal, 6)
                .padding(.top, 4)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            HStack(spacing: 12) {
                // 1. Translation Language Menu Pill
                Menu {
                    Picker("Translation Language", selection: $targetLangCode) {
                        ForEach(supportedTargetLanguages, id: \.code) { item in
                            Text(item.label).tag(item.code)
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "character.bubble.fill")
                            .font(.system(size: 12, weight: .bold))
                        Text(activeLanguageShortLabel)
                            .font(.system(size: 12, weight: .bold, design: .rounded))
                    }
                    .foregroundStyle(targetLangCode == "off" ? .white.opacity(0.7) : .mint)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        Capsule().fill(
                            targetLangCode == "off" ? Color.white.opacity(0.08) : Color.mint.opacity(0.16)
                        )
                    )
                }

                Spacer()

                // 2. Direct Spotify Transport Controls
                if localBridge.isConnected {
                    HStack(spacing: 18) {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            localBridge.skipPrevious()
                        } label: {
                            Image(systemName: "backward.fill")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(.white.opacity(0.88))
                        }

                        Button {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            localBridge.togglePlayPause(currentlyPlaying: sync.isPlaying)
                        } label: {
                            Image(systemName: sync.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 17, weight: .bold))
                                .foregroundStyle(.black)
                                .frame(width: 36, height: 36)
                                .background(Circle().fill(Color.white))
                        }

                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            localBridge.skipNext()
                        } label: {
                            Image(systemName: "forward.fill")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(.white.opacity(0.88))
                        }
                    }
                } else {
                    Text("CarPlay Ready")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.45))
                }

                Spacer()

                // 3. Audio Delay Offset Toggle Pill
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                        showingOffsetDrawer.toggle()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "timer")
                            .font(.system(size: 12, weight: .bold))
                        Text(sync.userOffsetMs == 0 ? "Sync" : "\(sync.userOffsetMs > 0 ? "+" : "")\(sync.userOffsetMs)ms")
                            .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
                    }
                    .foregroundStyle(showingOffsetDrawer || sync.userOffsetMs != 0 ? .cyan : .white.opacity(0.7))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        Capsule().fill(
                            showingOffsetDrawer || sync.userOffsetMs != 0
                                ? Color.cyan.opacity(0.16)
                                : Color.white.opacity(0.08)
                        )
                    )
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.white.opacity(0.13), lineWidth: 0.8)
        )
        .shadow(color: .black.opacity(0.32), radius: 16, y: 6)
    }

    private func offsetStepButton(_ title: String, delta: Int) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            sync.userOffsetMs += delta
        } label: {
            Text(title)
                .font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.white.opacity(0.12)))
        }
    }

    private var activeLanguageShortLabel: String {
        supportedTargetLanguages.first(where: { $0.code == targetLangCode })?.short ?? "EN"
    }

    private static func formatMilliseconds(_ ms: Int) -> String {
        let totalSec = max(0, ms / 1000)
        let m = totalSec / 60
        let s = totalSec % 60
        return String(format: "%d:%02d", m, s)
    }

    // MARK: - On-Device Apple Translation

    private func triggerBatchTranslation() {
        guard targetLangCode != "off",
              let lines = sync.lyrics?.lines,
              !lines.isEmpty else {
            return
        }
        let target = Locale.Language(identifier: targetLangCode)
        if translationConfig?.target == target {
            translationConfig?.invalidate()
        } else {
            translationConfig = TranslationSession.Configuration(source: nil, target: target)
        }
    }

    private func translateCurrentLyrics(using session: TranslationSession) async {
        guard targetLangCode != "off",
              let lines = sync.lyrics?.lines,
              !lines.isEmpty else {
            return
        }
        do {
            let requests = lines.enumerated().map { idx, line in
                TranslationSession.Request(sourceText: line.text, clientIdentifier: String(idx))
            }
            var translated = Array(repeating: "", count: lines.count)
            for try await response in session.translate(batch: requests) {
                if let idStr = response.clientIdentifier,
                   let idx = Int(idStr),
                   translated.indices.contains(idx) {
                    translated[idx] = response.targetText
                }
            }
            sync.applyTranslations(translated)
        } catch {
            // Language pack not yet downloaded or offline
        }
    }
}

// MARK: - Lyric Row Subview

private struct LyricRowView: View {
    let line: LyricLine
    let isActive: Bool
    let distance: Int
    let showTranslation: Bool
    let activeTrigger: Int?
    let onTap: () -> Void

    private var isRTL: Bool {
        line.direction == .rtl
    }

    private var inactiveOpacity: Double {
        switch distance {
        case 0: return 1.0
        case 1: return 0.52
        case 2: return 0.30
        default: return 0.18
        }
    }

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: isRTL ? .trailing : .leading, spacing: 6) {
                Text(line.text.isEmpty ? "♪" : line.text)
                    .font(.system(size: isActive ? 26 : 20, weight: isActive ? .bold : .semibold, design: .rounded))
                    .foregroundStyle(isActive ? Color.white : Color.white.opacity(inactiveOpacity))
                    .multilineTextAlignment(isRTL ? .trailing : .leading)
                    .lineSpacing(3)
                    .shadow(color: isActive ? Color.black.opacity(0.42) : Color.clear, radius: 10, y: 3)

                if showTranslation, let translated = line.translatedText, !translated.isEmpty {
                    let transRTL = (ScriptDirection.detect(in: translated) == .rtl)
                    let mintTint = Color(red: 0.42, green: 0.94, blue: 0.84)
                    Text(translated)
                        .font(.system(size: isActive ? 16 : 14, weight: .semibold, design: .rounded))
                        .foregroundStyle(isActive ? mintTint : mintTint.opacity(inactiveOpacity * 0.85))
                        .multilineTextAlignment(transRTL ? .trailing : .leading)
                }
            }
            .environment(\.layoutDirection, isRTL ? .rightToLeft : .leftToRight)
            .frame(maxWidth: .infinity, alignment: isRTL ? .trailing : .leading)
            .padding(.vertical, 4)
            .padding(.horizontal, 6)
            .scaleEffect(isActive ? 1.0 : 0.96, anchor: isRTL ? .trailing : .leading)
            .blur(radius: isActive ? 0 : (distance >= 3 ? 0.45 : 0))
            .animation(.spring(response: 0.42, dampingFraction: 0.84), value: activeTrigger)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Settings Sheet

private struct SettingsSheetView: View {
    @ObservedObject var localBridge: SpotifyLocalBridge
    @ObservedObject var sync: SpotifyPlaybackSync
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Spotify Connection") {
                    if !localBridge.hasBuildConfiguredClientID {
                        TextField("Spotify Client ID", text: $localBridge.customClientID)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.footnote.monospaced())

                        LabeledContent("Your Bundle ID", value: Bundle.main.bundleIdentifier ?? "com.carplaylyrics")
                            .font(.caption.monospaced())
                            .textSelection(.enabled)

                        LabeledContent("Redirect URI", value: SpotifyLocalBridge.redirectURIString)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }

                    if localBridge.isConnected {
                        Label("Connected to Spotify", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.mint)
                        Button("Disconnect Spotify", role: .destructive) {
                            localBridge.unlinkSpotifyApp()
                        }
                    } else {
                        Button {
                            dismiss()
                            localBridge.authorizeWithSpotifyApp()
                        } label: {
                            Label("Link Spotify App", systemImage: "iphone.radiowaves.left.and.right")
                        }
                        .disabled(localBridge.resolvedClientID.isEmpty)
                    }

                    if let err = localBridge.lastError {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }

                Section("CarPlay & Floating Lyrics Tips") {
                    Label("Floating PiP Lyrics pop out automatically when you swipe home so real-time verses float over any iPhone app.", systemImage: "pip.fill")
                    Label("Keep the app open on a mount for instant line-by-line CarPlay Dashboard Live Activity updates.", systemImage: "car.fill")
                    Label("Tap any lyric line to jump straight to that verse in Spotify.", systemImage: "hand.tap.fill")
                    Label("Use the bottom Sync pill to fine-tune Bluetooth speaker delay per song.", systemImage: "speaker.wave.2.fill")
                }
                .font(.footnote)
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
