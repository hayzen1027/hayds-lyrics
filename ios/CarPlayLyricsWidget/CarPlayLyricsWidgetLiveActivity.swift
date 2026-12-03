import ActivityKit
import SwiftUI
import WidgetKit

struct CarPlayLyricsLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LyricsActivityAttributes.self) { context in
            LiveActivityBannerView(state: context.state)
                .activityBackgroundTint(Color(red: 0.04, green: 0.06, blue: 0.11).opacity(0.92))
                .activitySystemActionForegroundColor(.mint)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 5) {
                        Image(systemName: context.state.isPlaying ? "waveform" : "pause.fill")
                            .foregroundStyle(.mint)
                        Text(context.state.trackTitle)
                            .font(.caption.weight(.bold))
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.artistName)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    let isRTL = context.state.direction == .rtl
                    VStack(alignment: isRTL ? .trailing : .leading, spacing: 4) {
                        Text(context.state.currentLine.isEmpty ? "♪" : context.state.currentLine)
                            .id(context.state.currentLine)
                            .font(.system(.subheadline, design: .rounded, weight: .bold))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(isRTL ? .trailing : .leading)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: isRTL ? .trailing : .leading)

                        if let translated = context.state.translatedLine, !translated.isEmpty {
                            Text(translated)
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .foregroundStyle(Color(red: 0.42, green: 0.94, blue: 0.84))
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: ScriptDirection.detect(in: translated) == .rtl ? .trailing : .leading)
                        }
                    }
                    .environment(\.layoutDirection, isRTL ? .rightToLeft : .leftToRight)
                    .padding(.top, 2)
                }
            } compactLeading: {
                Image(systemName: context.state.isPlaying ? "waveform" : "pause.fill")
                    .foregroundStyle(.mint)
            } compactTrailing: {
                Text(context.state.currentLine)
                    .id(context.state.currentLine)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .frame(maxWidth: 105)
                    .lineLimit(1)
            } minimal: {
                Image(systemName: "waveform")
                    .foregroundStyle(.mint)
            }
        }
        .supplementalActivityFamilies([.small])
    }
}

private struct LiveActivityBannerView: View {
    let state: LyricsActivityAttributes.ContentState

    @Environment(\.activityFamily) private var activityFamily

    var body: some View {
        let isSmallCarPlay = (activityFamily == .small)
        let isRTL = (state.direction == .rtl)

        VStack(alignment: isRTL ? .trailing : .leading, spacing: isSmallCarPlay ? 5 : 7) {
            HStack(spacing: 6) {
                Image(systemName: state.isPlaying ? "waveform" : "pause.fill")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.mint)

                Text(isSmallCarPlay ? state.trackTitle : "\(state.trackTitle) · \(state.artistName)")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.68))
                    .lineLimit(1)

                Spacer(minLength: 0)

                if !isSmallCarPlay, !state.isPlaying {
                    Text("PAUSED")
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.75))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.white.opacity(0.14)))
                }
            }
            .environment(\.layoutDirection, .leftToRight)

            Text(state.currentLine.isEmpty ? "♪" : state.currentLine)
                .id(state.currentLine)
                .font(.system(size: isSmallCarPlay ? 16 : 19, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .multilineTextAlignment(isRTL ? .trailing : .leading)
                .lineLimit(2)
                .minimumScaleFactor(0.78)
                .frame(maxWidth: .infinity, alignment: isRTL ? .trailing : .leading)

            if let translated = state.translatedLine, !translated.isEmpty {
                let transRTL = ScriptDirection.detect(in: translated) == .rtl
                Text(translated)
                    .font(.system(size: isSmallCarPlay ? 12 : 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color(red: 0.42, green: 0.94, blue: 0.84))
                    .multilineTextAlignment(transRTL ? .trailing : .leading)
                    .lineLimit(isSmallCarPlay ? 1 : 2)
                    .frame(maxWidth: .infinity, alignment: transRTL ? .trailing : .leading)
            } else if let next = state.nextLine, !next.isEmpty {
                let nextRTL = ScriptDirection.detect(in: next) == .rtl
                Text(next)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.46))
                    .multilineTextAlignment(nextRTL ? .trailing : .leading)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: nextRTL ? .trailing : .leading)
            }

            if !isSmallCarPlay,
               state.isPlaying,
               let start = state.trackStartDate,
               let end = state.trackEndDate,
               start < end {
                ProgressView(timerInterval: start...end, countsDown: false)
                    .tint(.mint)
            }
        }
        .environment(\.layoutDirection, isRTL ? .rightToLeft : .leftToRight)
        .padding(.horizontal, isSmallCarPlay ? 12 : 15)
        .padding(.vertical, isSmallCarPlay ? 10 : 12)
    }
}
