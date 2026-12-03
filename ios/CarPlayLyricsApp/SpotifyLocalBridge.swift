import Foundation
import Security
@preconcurrency import SpotifyiOS
import UIKit

struct LocalPlayerSnapshot: Sendable, Equatable {
    let trackId: String
    let trackURI: String
    let trackName: String
    let artistName: String
    let albumName: String
    let durationMs: Int
    let positionMs: Int
    let isPlaying: Bool
    let isAdOrPodcast: Bool
    let capturedAt: Date
}

/// On-device IPC bridge to the installed Spotify iOS app via `SPTAppRemote`.
/// Reads `SpotifyClientID` from `LocalConfig.xcconfig` (`Info.plist`) when present, or from `UserDefaults` for open-source users.
@MainActor
final class SpotifyLocalBridge: NSObject, ObservableObject {
    static let redirectURIString = "carplaylyrics://callback"
    private static let redirectURI = URL(string: redirectURIString)!
    private static let legacyTokenKeychainKey = "spotify_app_remote_token"
    private static let tokenKeychainKey = "spotify_app_remote_token_v2"
    private static let clientIdDefaultsKey = "spotify_client_id"

    @Published private(set) var isConnected: Bool = false
    @Published private(set) var isConnecting: Bool = false
    @Published private(set) var isWebTokenRejected: Bool = false
    @Published private(set) var currentArtwork: UIImage?
    @Published var lastError: String?

    /// True when `SPOTIFY_CLIENT_ID` was baked in at build time via `LocalConfig.xcconfig`.
    let hasBuildConfiguredClientID: Bool

    @Published var customClientID: String {
        didSet {
            let trimmed = customClientID.trimmingCharacters(in: .whitespacesAndNewlines)
            UserDefaults.standard.set(trimmed, forKey: Self.clientIdDefaultsKey)
            if trimmed != oldValue.trimmingCharacters(in: .whitespacesAndNewlines) {
                rebuildAppRemote()
            }
        }
    }

    var onPlayerSnapshot: ((LocalPlayerSnapshot) -> Void)?
    var onConnectionChanged: ((Bool) -> Void)?
    var onUnlinked: (() -> Void)?

    var currentAccessToken: String? { accessToken }
    var isActuallyConnected: Bool { appRemote?.isConnected == true }

    private var lastArtworkTrackURI: String = ""
    private var inFlightArtworkURI: String = ""
    private var connectingStartedAt: Date?
    private var accessToken: String?
    private var appRemote: SPTAppRemote?
    nonisolated(unsafe) private var protectedDataObserver: NSObjectProtocol?

    override init() {
        let bundled = (Bundle.main.object(forInfoDictionaryKey: "SpotifyClientID") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isConfiguredInBuild = !bundled.isEmpty && !bundled.hasPrefix("$(")
        self.hasBuildConfiguredClientID = isConfiguredInBuild

        let savedCustom = UserDefaults.standard.string(forKey: Self.clientIdDefaultsKey) ?? ""
        self.customClientID = isConfiguredInBuild ? bundled : savedCustom

        super.init()
        Self.deleteKeychain(key: Self.legacyTokenKeychainKey)
        if let tokenData = Self.loadKeychain(key: Self.tokenKeychainKey),
           let savedToken = String(data: tokenData, encoding: .utf8),
           !savedToken.isEmpty {
            self.accessToken = savedToken
            Self.saveKeychain(data: tokenData, key: Self.tokenKeychainKey)
        }

        protectedDataObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataDidBecomeAvailableNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reloadTokenIfNeeded()
            }
        }
        rebuildAppRemote()
    }

    deinit {
        if let protectedDataObserver {
            NotificationCenter.default.removeObserver(protectedDataObserver)
        }
    }

    var resolvedClientID: String {
        customClientID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func rebuildAppRemote() {
        if appRemote?.isConnected == true {
            appRemote?.disconnect()
        }
        isConnected = false
        isConnecting = false
        connectingStartedAt = nil

        let cid = resolvedClientID
        guard !cid.isEmpty else {
            appRemote = nil
            return
        }
        let config = SPTConfiguration(clientID: cid, redirectURL: Self.redirectURI)
        config.playURI = ""
        let remote = SPTAppRemote(configuration: config, logLevel: .error)
        remote.connectionParameters.accessToken = accessToken
        remote.delegate = self
        self.appRemote = remote
    }

    var hasSavedToken: Bool {
        guard let accessToken else { return false }
        return !accessToken.isEmpty
    }

    /// Wakes the installed Spotify iOS app to authorize local IPC + playback-read fallback scopes
    /// and redirects right back via `carplaylyrics://callback`.
    func authorizeWithSpotifyApp() {
        guard !resolvedClientID.isEmpty else {
            lastError = "Add your Spotify Client ID in Settings first."
            return
        }
        if appRemote == nil {
            rebuildAppRemote()
        }
        lastError = nil
        isConnecting = true
        connectingStartedAt = Date()

        appRemote?.authorizeAndPlayURI(
            "",
            asRadio: false,
            additionalScopes: ["user-read-currently-playing", "user-read-playback-state"]
        ) { [weak self] spotifyInstalled in
            Task { @MainActor in
                if !spotifyInstalled {
                    self?.isConnecting = false
                    self?.connectingStartedAt = nil
                    self?.lastError = "Spotify is not installed on this iPhone."
                }
            }
        }
    }

    /// Handles the incoming `carplaylyrics://callback` URL from Spotify.
    func handleRedirectURL(_ url: URL) {
        if appRemote == nil {
            rebuildAppRemote()
        }
        guard let remote = appRemote,
              let params = remote.authorizationParameters(from: url) else { return }

        if let token = params[SPTAppRemoteAccessTokenKey], !token.isEmpty {
            self.accessToken = token
            self.isWebTokenRejected = false
            if let data = token.data(using: .utf8) {
                Self.saveKeychain(data: data, key: Self.tokenKeychainKey)
            }
            lastError = nil
            remote.connectionParameters.accessToken = token
            isConnecting = true
            connectingStartedAt = Date()
            remote.connect()
            return
        }

        if let errDesc = params[SPTAppRemoteErrorDescriptionKey] {
            isConnecting = false
            connectingStartedAt = nil
            lastError = "Couldn't link Spotify (\(errDesc)). Make sure a song is playing in Spotify and try again."
        }
    }

    func reloadTokenIfNeeded() {
        guard accessToken == nil || accessToken?.isEmpty == true else { return }
        guard let tokenData = Self.loadKeychain(key: Self.tokenKeychainKey),
              let savedToken = String(data: tokenData, encoding: .utf8),
              !savedToken.isEmpty else {
            return
        }
        self.accessToken = savedToken
        Self.saveKeychain(data: tokenData, key: Self.tokenKeychainKey)
        appRemote?.connectionParameters.accessToken = savedToken
        if UIApplication.shared.applicationState == .active {
            connectIfPossible()
        }
    }

    /// Reconnects when a local IPC token is stored, with a 4.5s watchdog against wedged `isConnecting` states.
    func connectIfPossible() {
        reloadTokenIfNeeded()
        if appRemote?.isConnected == true {
            isConnected = true
            isConnecting = false
            connectingStartedAt = nil
            return
        }

        isConnected = false

        if isConnecting {
            let elapsed = Date().timeIntervalSince(connectingStartedAt ?? .distantPast)
            if elapsed > 4.5 {
                isConnecting = false
                connectingStartedAt = nil
            } else {
                return
            }
        }

        guard let remote = appRemote,
              let token = accessToken, !token.isEmpty else { return }

        remote.connectionParameters.accessToken = token
        isConnecting = true
        connectingStartedAt = Date()
        remote.connect()
    }

    func resetConnectionWatchdogAndReconnect() {
        reloadTokenIfNeeded()
        isConnecting = false
        connectingStartedAt = nil
        connectIfPossible()
    }

    func disconnectIfConnected() {
        isConnecting = false
        connectingStartedAt = nil
        if appRemote?.isConnected == true {
            appRemote?.disconnect()
        }
        isConnected = false
    }

    func unlinkSpotifyApp() {
        disconnectIfConnected()
        accessToken = nil
        isWebTokenRejected = false
        currentArtwork = nil
        lastArtworkTrackURI = ""
        inFlightArtworkURI = ""
        lastError = nil
        Self.deleteKeychain(key: Self.tokenKeychainKey)
        onUnlinked?()
    }

    func notifyWebTokenRejected() {
        isWebTokenRejected = true
    }

    /// Polls lightweight player state only; artwork is fetched on `@MainActor` solely when the track changes.
    func refreshStateNow() {
        guard let remote = appRemote, remote.isConnected else {
            isConnected = false
            return
        }
        remote.playerAPI?.getPlayerState { [weak self] result, error in
            if error != nil {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isConnected = (self.appRemote?.isConnected == true)
                }
                return
            }
            guard let state = result as? any SPTAppRemotePlayerState else { return }
            let snapshot = Self.extractSnapshot(from: state)
            let trackItem = state.track
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isConnected = (self.appRemote?.isConnected == true)
                self.onPlayerSnapshot?(snapshot)
                self.fetchArtworkIfNeeded(forTrackURI: snapshot.trackURI, trackItem: trackItem)
            }
        }
    }

    // MARK: - Direct Local Playback & Seek Controls

    func togglePlayPause(currentlyPlaying: Bool) {
        guard let remote = appRemote, remote.isConnected else { return }
        if currentlyPlaying {
            remote.playerAPI?.pause(nil)
        } else {
            remote.playerAPI?.resume(nil)
        }
    }

    func skipNext() {
        guard let remote = appRemote, remote.isConnected else { return }
        remote.playerAPI?.skip(toNext: nil)
    }

    func skipPrevious() {
        guard let remote = appRemote, remote.isConnected else { return }
        remote.playerAPI?.skip(toPrevious: nil)
    }

    func seek(toPositionMs ms: Int) {
        guard let remote = appRemote, remote.isConnected else { return }
        remote.playerAPI?.seek(toPosition: max(0, ms), callback: nil)
    }

    func applyExternalArtwork(_ image: UIImage, forTrackID trackID: String) {
        guard !trackID.isEmpty else { return }
        lastArtworkTrackURI = trackID
        currentArtwork = image
    }

    // MARK: - Artwork Deduplication & Snapshot Extraction

    private func fetchArtworkIfNeeded(forTrackURI trackURI: String, trackItem: any SPTAppRemoteTrack) {
        guard !trackURI.isEmpty else { return }
        let needsArtwork = (trackURI != lastArtworkTrackURI || currentArtwork == nil)
        guard needsArtwork, inFlightArtworkURI != trackURI else { return }
        guard let imageAPI = appRemote?.imageAPI, appRemote?.isConnected == true else { return }

        inFlightArtworkURI = trackURI
        imageAPI.fetchImage(forItem: trackItem, with: CGSize(width: 640, height: 640)) { [weak self] result, _ in
            let imgData = (result as? UIImage)?.jpegData(compressionQuality: 0.88)
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.inFlightArtworkURI == trackURI {
                    self.inFlightArtworkURI = ""
                }
                if let imgData, let image = UIImage(data: imgData) {
                    self.lastArtworkTrackURI = trackURI
                    self.currentArtwork = image
                }
            }
        }
    }

    nonisolated fileprivate static func extractSnapshot(from state: any SPTAppRemotePlayerState) -> LocalPlayerSnapshot {
        let track = state.track
        let rawURI = track.uri
        let cleanId = rawURI.replacingOccurrences(of: "spotify:track:", with: "")
        return LocalPlayerSnapshot(
            trackId: cleanId.isEmpty ? track.name : cleanId,
            trackURI: rawURI,
            trackName: track.name,
            artistName: track.artist.name,
            albumName: track.album.name,
            durationMs: Int(track.duration),
            positionMs: max(0, state.playbackPosition),
            isPlaying: !state.isPaused,
            isAdOrPodcast: track.isAdvertisement || track.isPodcast || track.isEpisode,
            capturedAt: Date()
        )
    }

    // MARK: - Keychain Helpers

    private static func saveKeychain(data: Data, key: String) {
        deleteKeychain(key: key)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: data
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    private static func loadKeychain(key: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return status == errSecSuccess ? (result as? Data) : nil
    }

    private static func deleteKeychain(key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - SPTAppRemoteDelegate & SPTAppRemotePlayerStateDelegate

extension SpotifyLocalBridge: SPTAppRemoteDelegate, SPTAppRemotePlayerStateDelegate {
    nonisolated func appRemoteDidEstablishConnection(_ appRemote: SPTAppRemote) {
        appRemote.playerAPI?.delegate = self
        appRemote.playerAPI?.subscribe(toPlayerState: { [weak self] result, _ in
            guard let state = result as? any SPTAppRemotePlayerState else { return }
            let snapshot = Self.extractSnapshot(from: state)
            let trackItem = state.track
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.onPlayerSnapshot?(snapshot)
                self.fetchArtworkIfNeeded(forTrackURI: snapshot.trackURI, trackItem: trackItem)
            }
        })
        appRemote.playerAPI?.getPlayerState { [weak self] result, _ in
            guard let state = result as? any SPTAppRemotePlayerState else { return }
            let snapshot = Self.extractSnapshot(from: state)
            let trackItem = state.track
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.onPlayerSnapshot?(snapshot)
                self.fetchArtworkIfNeeded(forTrackURI: snapshot.trackURI, trackItem: trackItem)
            }
        }
        Task { @MainActor [weak self] in
            self?.isConnecting = false
            self?.connectingStartedAt = nil
            self?.isConnected = true
            self?.lastError = nil
            self?.onConnectionChanged?(true)
        }
    }

    nonisolated func appRemote(_ appRemote: SPTAppRemote, didFailConnectionAttemptWithError error: (any Error)?) {
        let desc = error?.localizedDescription ?? ""
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isConnecting = false
            self.connectingStartedAt = nil
            self.isConnected = false

            let lower = desc.lowercased()
            if lower.contains("token") || lower.contains("unauthoriz") || lower.contains("expired") || lower.contains("revoked") {
                self.accessToken = nil
                Self.deleteKeychain(key: Self.tokenKeychainKey)
                self.lastError = "Spotify session expired — tap Link Spotify App."
            } else if !desc.isEmpty {
                self.lastError = "Paused — play a song in Spotify to reconnect."
            }
            self.onConnectionChanged?(false)
        }
    }

    nonisolated func appRemote(_ appRemote: SPTAppRemote, didDisconnectWithError error: (any Error)?) {
        Task { @MainActor [weak self] in
            self?.isConnecting = false
            self?.connectingStartedAt = nil
            self?.isConnected = false
            self?.onConnectionChanged?(false)
        }
    }

    nonisolated func playerStateDidChange(_ playerState: any SPTAppRemotePlayerState) {
        let snapshot = Self.extractSnapshot(from: playerState)
        let trackItem = playerState.track

        Task { @MainActor [weak self] in
            guard let self else { return }
            self.onPlayerSnapshot?(snapshot)
            self.fetchArtworkIfNeeded(forTrackURI: snapshot.trackURI, trackItem: trackItem)
        }
    }
}
