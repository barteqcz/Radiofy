import SwiftUI
import AppIntents

@main
struct RadiofyApp: App {
    @State private var store: StationStore
    @State private var player: PlayerManager

    init() {
        let store = StationStore()
        let player = PlayerManager()
        player.configure(store: store)

        _store = State(initialValue: store)
        _player = State(initialValue: player)

        // Make the live player available to foreground App Intents.
        AppDependencyManager.shared.add(dependency: player)
        RadiofyShortcuts.updateAppShortcutParameters()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .environment(player)
        }
    }
}
