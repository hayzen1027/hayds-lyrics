import SwiftUI
import WidgetKit

struct LyricsTimelineEntry: TimelineEntry {
    let date: Date
    let trackTitle: String
    let artistName: String
    let currentLine: String
    let translatedLine: String?
    let nextLine: String?
    let direction: ScriptDirection
    let isPlaying: Bool
}

struct CarPlayLyricsProvider: TimelineProvider {
    func placeholder(in context: Context) -> LyricsTimelineEntry {
        LyricsTimelineEntry(
            date: Date(),
            trackTitle: "Midnight Drive",
            artistName: "Spotify",
            currentLine: "高まるリズムに合わせて",
            translatedLine: "Moving in time with the rising rhythm",
            nextLine: "夜明けまで走ろう",
            direction: .ltr,
            isPlaying: true
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (LyricsTimelineEntry) -> Void) {
        let snapshot = SharedStore.loadSnapshot()
        completion(entry(from: snapshot, at: Date()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<LyricsTimelineEntry>) -> Void) {
        let snapshot = SharedStore.loadSnapshot()
        let now = Date()

        guard snapshot.isPlaying, !snapshot.lines.isEmpty else {
            let single = entry(from: snapshot, at: now)
            completion(Timeline(entries: [single], policy: .after(now.addingTimeInterval(60))))
            return
        }

        // Pre-generate timeline entries for upcoming lyric timestamps (bounded to respect WidgetKit budget)
        var entries: [LyricsTimelineEntry] = [entry(from: snapshot, at: now)]
        let currentPosMs = snapshot.estimatedPositionMs(at: now) + snapshot.userOffsetMs

        let upcomingLines = snapshot.lines.filter { $0.timeMs > currentPosMs }.prefix(25)
        for line in upcomingLines {
            let deltaSec = Double(line.timeMs - currentPosMs) / 1000.0
            if deltaSec > 0.2 {
                let fireDate = now.addingTimeInterval(deltaSec)
                entries.append(entry(from: snapshot, at: fireDate))
            }
        }

        let reloadDate = entries.last?.date.addingTimeInterval(2) ?? now.addingTimeInterval(30)
        completion(Timeline(entries: entries, policy: .after(reloadDate)))
    }

    private func entry(from snapshot: LyricsWidgetSnapshot, at date: Date) -> LyricsTimelineEntry {
        let posMs = snapshot.estimatedPositionMs(at: date)
        let activeIdx = LRCParser.activeLineIndex(
            in: snapshot.lines,
            positionMs: posMs,
            userOffsetMs: snapshot.userOffsetMs
        )
        let current = activeIdx.flatMap { snapshot.lines.indices.contains($0) ? snapshot.lines[$0] : nil }
        let next = activeIdx.flatMap { snapshot.lines.indices.contains($0 + 1) ? snapshot.lines[$0 + 1] : nil }

        return LyricsTimelineEntry(
            date: date,
            trackTitle: snapshot.track?.name ?? "Hayd's Lyrics",
            artistName: snapshot.track?.artists ?? "Open app to sync Spotify",
            currentLine: current?.text ?? (snapshot.track == nil ? "Connect Spotify in app" : "♪ … ♪"),
            translatedLine: snapshot.showTranslation ? current?.translatedText : nil,
            nextLine: next?.text,
            direction: current?.direction ?? .ltr,
            isPlaying: snapshot.isPlaying
        )
    }
}

struct CarPlayLyricsWidget: Widget {
    let kind: String = "CarPlayLyricsWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: CarPlayLyricsProvider()) { entry in
            CarPlayLyricsWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Hayd's Lyrics")
        .description("Glanceable multilingual synced lyrics for Spotify on CarPlay and Home Screen.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct CarPlayLyricsWidgetView: View {
    let entry: LyricsTimelineEntry

    @Environment(\.widgetFamily) private var widgetFamily
    @Environment(\.showsWidgetContainerBackground) private var showsBackground
    @Environment(\.widgetRenderingMode) private var renderingMode

    private var isCompactGlance: Bool {
        widgetFamily == .systemSmall || !showsBackground || renderingMode != .fullColor
    }

    var body: some View {
        VStack(
            alignment: entry.direction == .rtl ? .trailing : .leading,
            spacing: isCompactGlance ? 6 : 4
        ) {
            HStack(spacing: 6) {
                Image(systemName: "music.mic")
                    .font(.caption2)
                    .foregroundStyle(.cyan)
                Text(entry.trackTitle)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }

            Spacer(minLength: 2)

            Text(entry.currentLine.isEmpty ? "♪" : entry.currentLine)
                .font(isCompactGlance ? .headline.weight(.bold) : .subheadline.weight(.bold))
                .foregroundStyle(.primary)
                .lineLimit(3)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, alignment: entry.direction == .rtl ? .trailing : .leading)

            if let translated = entry.translatedLine, !translated.isEmpty {
                Text(translated)
                    .font(.caption)
                    .foregroundStyle(.cyan)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: entry.direction == .rtl ? .trailing : .leading)
            } else if let next = entry.nextLine, !next.isEmpty {
                Text(next)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: entry.direction == .rtl ? .trailing : .leading)
            }

            Spacer(minLength: 0)
        }
        .environment(\.layoutDirection, entry.direction == .rtl ? .rightToLeft : .leftToRight)
        .padding(showsBackground ? 4 : 6)
    }
}
