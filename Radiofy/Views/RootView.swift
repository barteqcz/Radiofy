import SwiftUI

struct RootView: View {
    enum AppTab: Hashable { case stations, favorites }

    @Environment(PlayerManager.self) private var player
    @Environment(StationStore.self) private var store
    @Namespace private var playerNamespace
    @State private var tab: AppTab = .stations
    @State private var showNowPlaying = false

    var body: some View {
        // Keep the system TabView tab bar; the player uses its native bottom accessory.
        TabView(selection: $tab) {
            Tab("Stations", systemImage: "dot.radiowaves.left.and.right", value: AppTab.stations) {
                StationsScreen(mode: .all)
            }
            Tab("Favorites", systemImage: "heart.fill", value: AppTab.favorites) {
                StationsScreen(mode: .favorites)
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .onChange(of: tab, initial: true) { _, newTab in
            player.stepsThroughFavorites = newTab == .favorites
        }
        .modifier(MiniPlayerAccessory(
            isEnabled: player.currentStation != nil,
            namespace: playerNamespace
        ) {
            showNowPlaying = true
        })
        .animation(.snappy(duration: 0.3), value: player.currentStationID != nil)
        .sheet(isPresented: $showNowPlaying) {
            NowPlayingView()
                .navigationTransition(.zoom(sourceID: PlayerTransition.sourceID, in: playerNamespace))
                .presentationSizing(.page)
                .presentationCompactAdaptation(.fullScreenCover)
                .presentationDragIndicator(.hidden)
                .presentationCornerRadius(0)
                // The zoom can show the sheet's backdrop before its content, so the backdrop
                // uses the player's own colours instead of plain black or white.
                .presentationBackground {
                    AmbientBackground(
                        hue: player.currentStation?.hue ?? 0.62,
                        logoPalette: player.currentStation.map { store.logoPalette(for: $0) } ?? []
                    )
                }
        }
    }
}

private struct MiniPlayerAccessory: ViewModifier {
    let isEnabled: Bool
    let namespace: Namespace.ID
    let onOpen: () -> Void

    func body(content: Content) -> some View {
        content.tabViewBottomAccessory(isEnabled: isEnabled) {
            MiniPlayerView(namespace: namespace, onOpen: onOpen)
                .frame(height: 48)
        }
    }
}
