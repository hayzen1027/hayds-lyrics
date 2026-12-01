import SwiftUI

@main
struct CarPlayLyricsApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var localBridge: SpotifyLocalBridge
    @StateObject private var sync: SpotifyPlaybackSync

    init() {
        let bridge = SpotifyLocalBridge()
        _localBridge = StateObject(wrappedValue: bridge)
        _sync = StateObject(wrappedValue: SpotifyPlaybackSync(localBridge: bridge))
    }

    var body: some Scene {
        WindowGroup {
            ContentView(localBridge: localBridge, sync: sync)
                .onAppear {
                    sync.start()
                    localBridge.connectIfPossible()
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        localBridge.connectIfPossible()
                    }
                }
                .onOpenURL { url in
                    localBridge.handleRedirectURL(url)
                }
        }
    }
}
