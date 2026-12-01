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
    private static let tokenKeychainKey = "spotify_app_remote_token"
    private static let clientIdDefaultsKey = "spotify_client_id"

    @Published private(set) var isConnected: Bool = false
    @Published private(set) var isConnecting: Bool = false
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

    private var lastArtworkTrackURI: String = ""
    private var accessToken: String?
    private var appRemote: SPTAppRemote?

    override init() {
        let bundled = (Bundle.main.object(forInfoDictionaryKey: "SpotifyClientID") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isConfiguredInBuild = !bundled.isEmpty && !bundled.hasPrefix("$(")
        self.hasBuildConfiguredClientID = isConfiguredInBuild

        let savedCustom = UserDefaults.standard.string(forKey: Self.clientIdDefaultsKey) ?? ""
        self.customClientID = isConfiguredInBuild ? bundled : savedCustom

        super.init()
        if let tokenData = Self.loadKeychain(key: Self.tokenKeychainKey),
           let savedToken = String(data: tokenData, encoding: .utf8),
           !savedToken.isEmpty {
            self.accessToken = savedToken
        }
        rebuildAppRemote()
    }

    var resolvedClientID: String {
        customClientID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func rebuildAppRemote() {
        if appRemote?.isConnected == true {
            appRemote?.disconnect()
        }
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

    /// Wakes the installed Spotify iOS app to authorize local IPC and redirects right back via `carplaylyrics://callback`.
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

        appRemote?.authorizeAndPlayURI("") { [weak self] spotifyInstalled in
            Task { @MainActor in
                if !spotifyInstalled {
                    self?.isConnecting = false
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
            if let data = token.data(using: .utf8) {
                Self.saveKeychain(data: data, key: Self.tokenKeychainKey)
            }
            lastError = nil
            remote.connectionParameters.accessToken = token
            isConnecting = true
            remote.connect()
            return
        }

        if let errDesc = params[SPTAppRemoteErrorDescriptionKey] {
            isConnecting = false
            lastError = "Couldn't link Spotify (\(errDesc)). Make sure a song is playing in Spotify and try again."
        }
    }

    /// Reconnects silently on foreground resume whenever a local IPC token is already stored.
    func connectIfPossible() {
        guard let remote = appRemote,
              let token = accessToken, !token.isEmpty else { return }
        guard !remote.isConnected, !isConnecting else { return }
        remote.connectionParameters.accessToken = token
        isConnecting = true
        remote.connect()
    }

    func disconnectIfConnected() {
        isConnecting = false
        if appRemote?.isConnected == true {
            appRemote?.disconnect()
        }
        isConnected = false
    }

    func unlinkSpotifyApp() {
        disconnectIfConnected()
        accessToken = nil
        currentArtwork = nil
        lastArtworkTrackURI = ""
        lastError = nil
        Self.deleteKeychain(key: Self.tokenKeychainKey)
    }

    func refreshStateNow() {
        guard let remote = appRemote, remote.isConnected else { return }
        remote.playerAPI?.getPlayerState { [weak self] result, _ in
            guard let state = result as? any SPTAppRemotePlayerState else { return }
            Self.forwardStateAndArtwork(state: state, remote: remote, bridge: self)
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

    fileprivate func applyArtworkData(_ data: Data?, forTrackURI uri: String) {
        guard let data, let image = UIImage(data: data) else { return }
        lastArtworkTrackURI = uri
        currentArtwork = image
    }

    fileprivate func shouldFetchArtwork(forTrackURI uri: String) -> Bool {
        !uri.isEmpty && (uri != lastArtworkTrackURI || currentArtwork == nil)
    }

    // MARK: - Snapshot & Artwork Extraction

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

    nonisolated fileprivate static func forwardStateAndArtwork(
        state: any SPTAppRemotePlayerState,
        remote: SPTAppRemote?,
        bridge: SpotifyLocalBridge?
    ) {
        let snapshot = extractSnapshot(from: state)
        let trackItem = state.track
        let trackURI = snapshot.trackURI

        Task { @MainActor [weak bridge] in
            guard let bridge else { return }
            bridge.onPlayerSnapshot?(snapshot)
        }

        guard let imageAPI = remote?.imageAPI, !trackURI.isEmpty else { return }
        imageAPI.fetchImage(forItem: trackItem, with: CGSize(width: 640, height: 640)) { [weak bridge] result, _ in
            guard let img = result as? UIImage,
                  let imgData = img.jpegData(compressionQuality: 0.88) else {
                return
            }
            Task { @MainActor [weak bridge] in
                guard let bridge, bridge.shouldFetchArtwork(forTrackURI: trackURI) else { return }
                bridge.applyArtworkData(imgData, forTrackURI: trackURI)
            }
        }
    }

    // MARK: - Keychain Helpers

    private static func saveKeychain(data: Data, key: String) {
        deleteKeychain(key: key)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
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
        appRemote.playerAPI?.subscribe(toPlayerState: { [weak self, weak appRemote] result, _ in
            if let state = result as? any SPTAppRemotePlayerState {
                Self.forwardStateAndArtwork(state: state, remote: appRemote, bridge: self)
            }
        })
        appRemote.playerAPI?.getPlayerState { [weak self, weak appRemote] result, _ in
            if let state = result as? any SPTAppRemotePlayerState {
                Self.forwardStateAndArtwork(state: state, remote: appRemote, bridge: self)
            }
        }
        Task { @MainActor [weak self] in
            self?.isConnecting = false
            self?.isConnected = true
            self?.lastError = nil
            self?.onConnectionChanged?(true)
        }
    }

    nonisolated func appRemote(_ appRemote: SPTAppRemote, didFailConnectionAttemptWithError error: (any Error)?) {
        let desc = error?.localizedDescription
        Task { @MainActor [weak self] in
            self?.isConnecting = false
            self?.isConnected = false
            if let desc, !desc.isEmpty {
                self?.lastError = "Paused — play a song in Spotify to reconnect."
            }
            self?.onConnectionChanged?(false)
        }
    }

    nonisolated func appRemote(_ appRemote: SPTAppRemote, didDisconnectWithError error: (any Error)?) {
        Task { @MainActor [weak self] in
            self?.isConnecting = false
            self?.isConnected = false
            self?.onConnectionChanged?(false)
        }
    }

    nonisolated func playerStateDidChange(_ playerState: any SPTAppRemotePlayerState) {
        let snapshot = Self.extractSnapshot(from: playerState)
        let trackItem = playerState.track
        let trackURI = snapshot.trackURI

        Task { @MainActor [weak self] in
            guard let self else { return }
            self.onPlayerSnapshot?(snapshot)
            if self.shouldFetchArtwork(forTrackURI: trackURI), let imageAPI = self.appRemote?.imageAPI {
                imageAPI.fetchImage(forItem: trackItem, with: CGSize(width: 640, height: 640)) { [weak self] result, _ in
                    guard let img = result as? UIImage,
                          let imgData = img.jpegData(compressionQuality: 0.88) else {
                        return
                    }
                    Task { @MainActor [weak self] in
                        self?.applyArtworkData(imgData, forTrackURI: trackURI)
                    }
                }
            }
        }
    }
}
