import Foundation

public enum LRCParser {
    private static let lineTagPattern = #"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]"#
    private static let wordTagPattern = #"<(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?>"#

    public static func parse(_ lrcText: String) -> [LyricLine] {
        guard !lrcText.isEmpty else { return [] }
        guard let lineRegex = try? NSRegularExpression(pattern: lineTagPattern) else { return [] }

        var offsetMs = 0
        var entries: [(timeMs: Int, text: String, words: [LyricWordToken]?)] = []

        let rawLines = lrcText.components(separatedBy: .newlines)
        for raw in rawLines {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let nsLine = trimmed as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)
            let matches = lineRegex.matches(in: trimmed, range: fullRange)

            if matches.isEmpty {
                if trimmed.lowercased().hasPrefix("[offset:"), trimmed.hasSuffix("]") {
                    let inner = String(trimmed.dropFirst(8).dropLast()).trimmingCharacters(in: .whitespaces)
                    if let parsedOffset = Int(inner) {
                        offsetMs = parsedOffset
                    }
                }
                continue
            }

            let content = lineRegex
                .stringByReplacingMatches(in: trimmed, range: fullRange, withTemplate: "")
                .trimmingCharacters(in: .whitespaces)

            for match in matches {
                let timeMs = timestampMs(from: match, in: nsLine)
                let (plainText, tokens) = parseWordTokens(content, baseTimeMs: timeMs)
                entries.append((timeMs: timeMs, text: plainText, words: tokens))
            }
        }

        return entries
            .map { entry in
                let adjustedTime = max(0, entry.timeMs - offsetMs)
                let adjustedWords = entry.words?.map {
                    LyricWordToken(timeMs: max(0, $0.timeMs - offsetMs), text: $0.text)
                }
                return LyricLine(timeMs: adjustedTime, text: entry.text, words: adjustedWords)
            }
            .sorted { $0.timeMs < $1.timeMs }
    }

    public static func activeLineIndex(
        in lines: [LyricLine],
        positionMs: Int,
        userOffsetMs: Int = 0
    ) -> Int? {
        guard !lines.isEmpty else { return nil }
        let effectiveMs = positionMs + userOffsetMs
        guard effectiveMs >= lines[0].timeMs else { return nil }

        var lo = 0
        var hi = lines.count - 1
        var answer: Int?

        while lo <= hi {
            let mid = (lo + hi) / 2
            if lines[mid].timeMs <= effectiveMs {
                answer = mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        return answer
    }

    private static func timestampMs(from match: NSTextCheckingResult, in nsString: NSString) -> Int {
        let minStr = nsString.substring(with: match.range(at: 1))
        let secStr = nsString.substring(with: match.range(at: 2))
        let fracRange = match.range(at: 3)
        let fracStr = fracRange.location != NSNotFound ? nsString.substring(with: fracRange) : ""

        let minutes = Int(minStr) ?? 0
        let seconds = Int(secStr) ?? 0
        var millis = 0
        if !fracStr.isEmpty {
            let normalized = String(fracStr.prefix(3)).padding(toLength: 3, withPad: "0", startingAt: 0)
            millis = Int(normalized) ?? 0
        }
        return minutes * 60_000 + seconds * 1_000 + millis
    }

    private static func parseWordTokens(_ rawText: String, baseTimeMs: Int) -> (String, [LyricWordToken]?) {
        guard let wordRegex = try? NSRegularExpression(pattern: wordTagPattern) else {
            return (rawText, nil)
        }
        let nsText = rawText as NSString
        let matches = wordRegex.matches(in: rawText, range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else {
            return (rawText, nil)
        }

        var tokens: [LyricWordToken] = []
        var plain = ""

        if matches[0].range.location > 0 {
            let prefix = nsText.substring(to: matches[0].range.location)
            plain += prefix
            if !prefix.trimmingCharacters(in: .whitespaces).isEmpty {
                tokens.append(LyricWordToken(timeMs: baseTimeMs, text: prefix))
            }
        }

        for (index, match) in matches.enumerated() {
            let wordTime = timestampMs(from: match, in: nsText)
            let start = match.range.location + match.range.length
            let end = index + 1 < matches.count ? matches[index + 1].range.location : nsText.length
            let segment = nsText.substring(with: NSRange(location: start, length: max(0, end - start)))
            plain += segment
            if !segment.isEmpty {
                tokens.append(LyricWordToken(timeMs: wordTime, text: segment))
            }
        }

        return (plain.trimmingCharacters(in: .whitespaces), tokens.isEmpty ? nil : tokens)
    }
}
