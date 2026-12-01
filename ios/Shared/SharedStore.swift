import Foundation

public enum SharedStore {
    public static var appGroupID: String {
        if let groups = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String],
           let first = groups.first, !first.isEmpty {
            return first
        }
        return "group.com.carplaylyrics.shared"
    }
    private static let snapshotKey = "lyrics_widget_snapshot_v1"
    private static let offsetPrefix = "track_offset_ms_"

    private static var defaults: UserDefaults {
        UserDefaults(suiteName: appGroupID) ?? .standard
    }

    public static func saveSnapshot(_ snapshot: LyricsWidgetSnapshot) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(snapshot) {
            defaults.set(data, forKey: snapshotKey)
        }
    }

    public static func loadSnapshot() -> LyricsWidgetSnapshot {
        guard let data = defaults.data(forKey: snapshotKey) else {
            return .empty
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(LyricsWidgetSnapshot.self, from: data)) ?? .empty
    }

    public static func saveOffsetMs(_ offsetMs: Int, forTrackId trackId: String) {
        defaults.set(offsetMs, forKey: offsetPrefix + trackId)
    }

    public static func loadOffsetMs(forTrackId trackId: String) -> Int {
        defaults.integer(forKey: offsetPrefix + trackId)
    }
}
