import Foundation

actor LRCLIBClient {
    private var cache: [String: SyncedLyrics] = [:]

    func fetchLyrics(for track: TrackMetadata) async -> SyncedLyrics {
        let cleanTitle = normalizeTitle(track.name)
        let primaryArtist = track.artists.split(separator: ",").first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? track.artists
        let durationSec = track.durationMs > 0 ? Int((Double(track.durationMs) / 1000.0).rounded()) : 0
        let cacheKey = "\(cleanTitle.lowercased())|\(primaryArtist.lowercased())|\(durationSec)"

        if let cached = cache[cacheKey] {
            return cached
        }

        var match = await queryExact(
            trackName: track.name,
            artistName: primaryArtist,
            albumName: track.album,
            durationSec: durationSec
        )

        if match == nil {
            match = await querySearch(
                trackName: cleanTitle.isEmpty ? track.name : cleanTitle,
                artistName: primaryArtist,
                targetDurationSec: durationSec
            )
        }

        if match == nil {
            match = await queryBroadSearch(
                query: "\(cleanTitle.isEmpty ? track.name : cleanTitle) \(primaryArtist)",
                targetDurationSec: durationSec
            )
        }

        let result: SyncedLyrics
        if let match {
            let parsedLines = match.syncedLyrics.map { LRCParser.parse($0) } ?? []
            let plain = match.plainLyrics?
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty } ?? []

            result = SyncedLyrics(
                trackId: track.id,
                trackName: match.trackName ?? track.name,
                artistName: match.artistName ?? track.artists,
                durationMs: track.durationMs,
                lines: parsedLines,
                plainLines: plain,
                isInstrumental: match.instrumental ?? false
            )
        } else {
            result = SyncedLyrics(
                trackId: track.id,
                trackName: track.name,
                artistName: track.artists,
                durationMs: track.durationMs,
                lines: [],
                plainLines: [],
                isInstrumental: false
            )
        }

        cache[cacheKey] = result
        return result
    }

    private func queryExact(trackName: String, artistName: String, albumName: String, durationSec: Int) async -> LRCLIBRecord? {
        var components = URLComponents(string: "https://lrclib.net/api/get")!
        var items = [
            URLQueryItem(name: "track_name", value: trackName),
            URLQueryItem(name: "artist_name", value: artistName),
        ]
        if !albumName.isEmpty { items.append(URLQueryItem(name: "album_name", value: albumName)) }
        if durationSec > 0 { items.append(URLQueryItem(name: "duration", value: String(durationSec))) }
        components.queryItems = items

        guard let url = components.url else { return nil }
        return await fetchJSON(url: url, as: LRCLIBRecord.self)
    }

    private func querySearch(trackName: String, artistName: String, targetDurationSec: Int) async -> LRCLIBRecord? {
        var components = URLComponents(string: "https://lrclib.net/api/search")!
        components.queryItems = [
            URLQueryItem(name: "track_name", value: trackName),
            URLQueryItem(name: "artist_name", value: artistName),
        ]
        guard let url = components.url,
              let candidates = await fetchJSON(url: url, as: [LRCLIBRecord].self) else {
            return nil
        }
        return bestCandidate(from: candidates, targetDurationSec: targetDurationSec)
    }

    private func queryBroadSearch(query: String, targetDurationSec: Int) async -> LRCLIBRecord? {
        var components = URLComponents(string: "https://lrclib.net/api/search")!
        components.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = components.url,
              let candidates = await fetchJSON(url: url, as: [LRCLIBRecord].self) else {
            return nil
        }
        return bestCandidate(from: candidates, targetDurationSec: targetDurationSec)
    }

    private func bestCandidate(from candidates: [LRCLIBRecord], targetDurationSec: Int) -> LRCLIBRecord? {
        candidates.max { lhs, rhs in
            score(lhs, targetDurationSec: targetDurationSec) < score(rhs, targetDurationSec: targetDurationSec)
        }
    }

    private func score(_ item: LRCLIBRecord, targetDurationSec: Int) -> Int {
        var total = 0
        if item.syncedLyrics != nil { total += 100 }
        else if item.plainLyrics != nil { total += 20 }
        if targetDurationSec > 0, let dur = item.duration {
            let diff = abs(Int(dur.rounded()) - targetDurationSec)
            if diff <= 2 { total += 50 }
            else if diff <= 5 { total += 30 }
            else if diff <= 15 { total += 10 }
            else { total -= min(40, diff) }
        }
        return total
    }

    private func fetchJSON<T: Decodable>(url: URL, as type: T.Type) async -> T? {
        var req = URLRequest(url: url)
        req.setValue("CarPlayLyrics-iOS/1.0", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return nil
            }
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            return nil
        }
    }

    private func normalizeTitle(_ title: String) -> String {
        let patterns = [
            #"\s*\([^)]*(remaster|live|deluxe|version|edit|mono|stereo|feat\.|ft\.)[^)]*\)"#,
            #"\s*-\s*(remaster(ed)?|live|single|radio edit|mono|stereo).*$"#,
        ]
        var cleaned = title
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) {
                let range = NSRange(location: 0, length: (cleaned as NSString).length)
                cleaned = regex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: "")
            }
        }
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private struct LRCLIBRecord: Decodable {
    let trackName: String?
    let artistName: String?
    let duration: Double?
    let instrumental: Bool?
    let plainLyrics: String?
    let syncedLyrics: String?
}
