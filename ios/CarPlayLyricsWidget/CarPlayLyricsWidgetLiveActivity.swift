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
                    if context.state.isPlaying && !context.state.timedCues.isEmpty {
                        GatedLyricCueStack(
                            cues: context.state.timedCues,
                            primarySize: 15,
                            primaryLineLimit: 2,
                            subtextSize: 12,
                            subtextLineLimit: 1,
                            spacing: 3
                        )
                        .padding(.top, 2)
                    } else {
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
                }
            } compactLeading: {
                Image(systemName: context.state.isPlaying ? "waveform" : "pause.fill")
                    .foregroundStyle(.mint)
            } compactTrailing: {
                if context.state.isPlaying,
                   let start = context.state.trackStartDate,
                   let end = context.state.trackEndDate,
                   start < end {
                    Text(timerInterval: start...end, countsDown: false, showsHours: false)
                        .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.mint)
                        .frame(maxWidth: 52)
                } else {
                    Text(context.state.currentLine)
                        .id(context.state.currentLine)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .frame(maxWidth: 105)
                        .lineLimit(1)
                }
            } minimal: {
                Image(systemName: "waveform")
                    .foregroundStyle(.mint)
            }
        }
        .supplementalActivityFamilies([.small])
    }
}

private struct GatedLyricCueStack: View {
    let cues: [TimedLyricCue]
    let primarySize: CGFloat
    let primaryLineLimit: Int
    let subtextSize: CGFloat
    let subtextLineLimit: Int
    let spacing: CGFloat

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(cues.enumerated()), id: \.offset) { idx, cue in
                HStack(alignment: .top, spacing: 0) {
                    if idx > 0 {
                        Text(timerInterval: cue.startDate.addingTimeInterval(-600)...cue.startDate, countsDown: true, showsHours: false)
                            .font(.custom("LyricsGate", fixedSize: 2))
                            .foregroundStyle(.clear)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .layoutPriority(2)
                            .environment(\.locale, Locale(identifier: "en_US_POSIX"))
                    }

                    if idx < cues.count - 1 {
                        Text(timerInterval: cue.endDate.addingTimeInterval(-1.0)...cue.endDate.addingTimeInterval(86_400), countsDown: false, showsHours: false)
                            .font(.custom("LyricsGate", fixedSize: 2))
                            .foregroundStyle(.clear)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .layoutPriority(2)
                            .environment(\.locale, Locale(identifier: "en_US_POSIX"))
                    }

                    VStack(alignment: cue.isRTL ? .trailing : .leading, spacing: spacing) {
                        Text(cue.text.isEmpty ? "♪" : cue.text)
                            .font(.system(size: primarySize, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(cue.isRTL ? .trailing : .leading)
                            .lineLimit(primaryLineLimit)
                            .minimumScaleFactor(0.78)
                            .frame(maxWidth: .infinity, alignment: cue.isRTL ? .trailing : .leading)

                        if let sub = cue.subtext, !sub.isEmpty {
                            let subRTL = ScriptDirection.detect(in: sub) == .rtl
                            Text(sub)
                                .font(.system(size: subtextSize, weight: cue.isTranslated ? .semibold : .medium, design: .rounded))
                                .foregroundStyle(cue.isTranslated ? Color(red: 0.42, green: 0.94, blue: 0.84) : .white.opacity(0.46))
                                .multilineTextAlignment(subRTL ? .trailing : .leading)
                                .lineLimit(subtextLineLimit)
                                .frame(maxWidth: .infinity, alignment: subRTL ? .trailing : .leading)
                        }
                    }
                    .environment(\.layoutDirection, cue.isRTL ? .rightToLeft : .leftToRight)
                }
                .environment(\.layoutDirection, .leftToRight)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .clipped()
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

            if state.isPlaying && !state.timedCues.isEmpty {
                GatedLyricCueStack(
                    cues: state.timedCues,
                    primarySize: isSmallCarPlay ? 16 : 19,
                    primaryLineLimit: 2,
                    subtextSize: isSmallCarPlay ? 12 : 14,
                    subtextLineLimit: 1,
                    spacing: isSmallCarPlay ? 3 : 5
                )
            } else {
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
        .environment(\.layoutDirection, (state.isPlaying && !state.timedCues.isEmpty) ? .leftToRight : (isRTL ? .rightToLeft : .leftToRight))
        .padding(.horizontal, isSmallCarPlay ? 12 : 15)
        .padding(.vertical, isSmallCarPlay ? 10 : 12)
    }
}
