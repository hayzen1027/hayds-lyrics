import Foundation
import ActivityKit

public enum ScriptDirection: String, Codable, Sendable {
    case ltr
    case rtl

    public static func detect(in text: String) -> ScriptDirection {
        for scalar in text.unicodeScalars {
            let v = scalar.value
            // Hebrew, Arabic, Syriac, Thaana, NKo, Arabic Presentation Forms
            if (0x0590...0x08FF).contains(v) || (0xFB1D...0xFDFF).contains(v) || (0xFE70...0xFEFF).contains(v) {
                return .rtl
            }
            // Strong LTR ranges (Latin, Cyrillic, CJK, Kana, Hangul, Devanagari, Thai)
            if (0x0041...0x024F).contains(v)
                || (0x0400...0x04FF).contains(v)
                || (0x0900...0x097F).contains(v)
                || (0x0E00...0x0E7F).contains(v)
                || (0x3040...0x30FF).contains(v)
                || (0x3400...0x9FFF).contains(v)
                || (0xAC00...0xD7AF).contains(v) {
                return .ltr
            }
        }
        return .ltr
    }
}

public struct LyricWordToken: Codable, Hashable, Sendable {
    public let timeMs: Int
    public let text: String

    public init(timeMs: Int, text: String) {
        self.timeMs = timeMs
        self.text = text
    }
}

public struct LyricLine: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let timeMs: Int
    public let text: String
    public var translatedText: String?
    public let direction: ScriptDirection
    public let words: [LyricWordToken]?

    public init(
        timeMs: Int,
        text: String,
        translatedText: String? = nil,
        direction: ScriptDirection? = nil,
        words: [LyricWordToken]? = nil
    ) {
        self.id = "\(timeMs)-\(text.hashValue)"
        self.timeMs = timeMs
        self.text = text
        self.translatedText = translatedText
        self.direction = direction ?? ScriptDirection.detect(in: text)
        self.words = words
    }
}

public struct SyncedLyrics: Codable, Sendable {
    public let trackId: String
    public let trackName: String
    public let artistName: String
    public let durationMs: Int
    public var lines: [LyricLine]
    public let plainLines: [String]
    public let isInstrumental: Bool

    public var isSynced: Bool { !lines.isEmpty }
}

public struct TrackMetadata: Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let artists: String
    public let album: String
    public let albumArtURL: String?
    public let durationMs: Int
}

public struct LyricsWidgetSnapshot: Codable, Sendable {
    public let track: TrackMetadata?
    public let lines: [LyricLine]
    public let anchorDate: Date
    public let anchorPositionMs: Int
    public let userOffsetMs: Int
    public let isPlaying: Bool
    public let showTranslation: Bool

    public static let empty = LyricsWidgetSnapshot(
        track: nil,
        lines: [],
        anchorDate: Date(),
        anchorPositionMs: 0,
        userOffsetMs: 0,
        isPlaying: false,
        showTranslation: true
    )

    public func estimatedPositionMs(at date: Date) -> Int {
        guard isPlaying else { return anchorPositionMs }
        let elapsedMs = Int(date.timeIntervalSince(anchorDate) * 1000.0)
        let maxDuration = track?.durationMs ?? Int.max
        return min(maxDuration, max(0, anchorPositionMs + elapsedMs))
    }
}

public struct TimedLyricCue: Codable, Hashable, Sendable {
    public let startEpoch: Double
    public let endEpoch: Double
    public let text: String
    public let subtext: String?
    public let isTranslated: Bool
    public let isRTL: Bool

    private enum CodingKeys: String, CodingKey {
        case startEpoch = "s"
        case endEpoch = "e"
        case text = "t"
        case subtext = "u"
        case isTranslated = "x"
        case isRTL = "r"
    }

    public var startDate: Date { Date(timeIntervalSince1970: startEpoch) }
    public var endDate: Date { Date(timeIntervalSince1970: endEpoch) }

    public init(
        startEpoch: Double,
        endEpoch: Double,
        text: String,
        subtext: String?,
        isTranslated: Bool,
        isRTL: Bool
    ) {
        let roundedStart = (startEpoch * 20.0).rounded() / 20.0
        let roundedEnd = (endEpoch * 20.0).rounded() / 20.0
        self.startEpoch = roundedStart
        self.endEpoch = max(roundedStart + 0.25, roundedEnd)
        self.text = String(text.prefix(110))
        self.subtext = subtext.map { String($0.prefix(100)) }
        self.isTranslated = isTranslated
        self.isRTL = isRTL
    }
}

public struct LyricsActivityAttributes: ActivityAttributes, Sendable {
    public struct ContentState: Codable, Hashable, Sendable {
        public let trackTitle: String
        public let artistName: String
        public let currentLine: String
        public let translatedLine: String?
        public let nextLine: String?
        public let direction: ScriptDirection
        public let isPlaying: Bool
        public let trackStartDate: Date?
        public let trackEndDate: Date?
        public let timedCues: [TimedLyricCue]

        public init(
            trackTitle: String,
            artistName: String,
            currentLine: String,
            translatedLine: String?,
            nextLine: String?,
            direction: ScriptDirection,
            isPlaying: Bool,
            trackStartDate: Date?,
            trackEndDate: Date?,
            timedCues: [TimedLyricCue] = []
        ) {
            self.trackTitle = String(trackTitle.prefix(90))
            self.artistName = String(artistName.prefix(80))
            self.currentLine = String(currentLine.prefix(180))
            self.translatedLine = translatedLine.map { String($0.prefix(180)) }
            self.nextLine = nextLine.map { String($0.prefix(140)) }
            self.direction = direction
            self.isPlaying = isPlaying
            self.trackStartDate = trackStartDate
            self.trackEndDate = trackEndDate
            self.timedCues = timedCues
        }
    }

    public let sessionName: String

    public init(sessionName: String = "Hayd's Lyrics") {
        self.sessionName = sessionName
    }
}
