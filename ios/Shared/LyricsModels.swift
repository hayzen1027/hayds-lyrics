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

public struct LyricsActivityAttributes: ActivityAttributes, Sendable {
    public struct ContentState: Codable, Hashable, Sendable {
        public let currentLine: String
        public let translatedLine: String?
        public let nextLine: String?
        public let direction: ScriptDirection
        public let isPlaying: Bool
        public let progress: Double
        public let trackEndDate: Date?

        public init(
            currentLine: String,
            translatedLine: String?,
            nextLine: String?,
            direction: ScriptDirection,
            isPlaying: Bool,
            progress: Double,
            trackEndDate: Date?
        ) {
            self.currentLine = currentLine
            self.translatedLine = translatedLine
            self.nextLine = nextLine
            self.direction = direction
            self.isPlaying = isPlaying
            self.progress = progress
            self.trackEndDate = trackEndDate
        }
    }

    public let trackTitle: String
    public let artistName: String

    public init(trackTitle: String, artistName: String) {
        self.trackTitle = trackTitle
        self.artistName = artistName
    }
}
