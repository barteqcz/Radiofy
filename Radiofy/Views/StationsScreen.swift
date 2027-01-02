import SwiftUI

enum EditorTarget: Identifiable {
    case new
    case edit(Station)

    var id: String {
        switch self {
        case .new: "new"
        case .edit(let station): station.id.uuidString
        }
    }

    var station: Station? {
        if case .edit(let station) = self { station } else { nil }
    }
}

struct StationsScreen: View {
    enum Mode { case all, favorites }
    let mode: Mode

    /// The system's side margin for the floating mini player on iPhone.
    private static let edgeInset: CGFloat = 21

    @Environment(StationStore.self) private var store
    @Environment(PlayerManager.self) private var player
    @State private var query = ""
    @State private var isSearchPresented = false
    @State private var isReordering = false
    @State private var draggedStationID: Station.ID?
    @State private var dragLocation: CGPoint = .zero
    @State private var dragGrabOffset: CGSize = .zero
    @State private var lastDropTargetID: Station.ID?
    @State private var stationFrames: [Station.ID: CGRect] = [:]
    @State private var editor: EditorTarget?

    private var title: String {
        switch mode {
        case .all: "Stations"
        case .favorites: "Favorites"
        }
    }

    private var visibleStations: [Station] {
        var list = mode == .favorites ? store.favorites : store.stations
        let text = query.trimmed
        if !text.isEmpty {
            list = list.filter { $0.name.localizedCaseInsensitiveContains(text) }
        }
        return list
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if visibleStations.isEmpty {
                        // Fill the visible scroll area (minus padding and the search field) so the
                        // message is vertically centered and there is nothing to scroll.
                        emptyState
                            .containerRelativeFrame(.vertical) { length, _ in
                                max(0, length - 32)
                            }
                    } else {
                        LazyVStack(spacing: 14) {
                            ForEach(visibleStations) { station in
                                StationCard(
                                    station: station,
                                    isPlaying: player.currentStationID == station.id && player.isPlaying,
                                    isSelected: player.currentStationID == station.id,
                                    isReordering: isReordering,
                                    isDragging: draggedStationID == station.id,
                                    onFrameChange: { stationFrames[station.id] = $0 },
                                    onDragChanged: updateReorderDrag,
                                    onDragEnded: finishReorderDrag,
                                    onEdit: { editor = .edit(station) },
                                    onDelete: {
                                        if player.currentStationID == station.id { player.stop() }
                                        store.delete(station)
                                    })
                            }
                        }
                        .coordinateSpace(name: "stationList")
                        .overlay {
                            // Keep the dragged card in a separate overlay. Its grid cell
                            // remains as an invisible placeholder while the other cells reflow.
                            if let draggedID = draggedStationID,
                               let draggedStation = visibleStations.first(where: { $0.id == draggedID }),
                               let frame = stationFrames[draggedID] {
                                StationCard(
                                    station: draggedStation,
                                    isPlaying: player.currentStationID == draggedStation.id && player.isPlaying,
                                    isSelected: player.currentStationID == draggedStation.id,
                                    isReordering: false,
                                    isDragging: true,
                                    onDragChanged: { _, _ in },
                                    onDragEnded: {},
                                    onEdit: {},
                                    onDelete: {},
                                    isDragPreview: true
                                )
                                .frame(width: frame.width, height: frame.height)
                                .transaction { transaction in
                                    // The floating card follows touch updates directly;
                                    // only the surrounding grid receives reorder animation.
                                    transaction.animation = nil
                                }
                                .position(
                                    x: dragLocation.x - dragGrabOffset.width,
                                    y: dragLocation.y - dragGrabOffset.height
                                )
                                .zIndex(10)
                                .allowsHitTesting(false)
                            }
                        }
                        // Keep rows from stretching too far on iPad and in landscape.
                        .frame(maxWidth: 640)
                        // Still fill the screen's width, or the scroll view and its
                        // background shrink to the list in landscape.
                        .frame(maxWidth: .infinity)
                    }
                }
                // Match the floating player accessory's horizontal inset.
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 16)
            }
            .background {
                let activeStation = player.currentStation
                AmbientBackground(
                    hue: activeStation?.hue ?? 0.62,
                    logoPalette: activeStation.map { store.logoPalette(for: $0) } ?? []
                )
            }
            .navigationTitle(title)
            .toolbarTitleDisplayMode(.inlineLarge)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        withAnimation(.snappy(duration: 0.22)) {
                            if !isReordering {
                                query = ""
                            }
                            isReordering.toggle()
                        }
                    } label: {
                        Image(systemName: isReordering ? "checkmark" : "arrow.up.arrow.down")
                    }
                    .accessibilityLabel(isReordering ? "Done reordering stations" : "Reorder stations")
                    .accessibilityHint(isReordering ? "Finish changing station order" : "Drag station handles to change their order")

                    Button {
                        editor = .new
                    } label: {
                        Image(systemName: "plus")
                    }
                    .disabled(isReordering)
                    .accessibilityLabel("Add station")
                }
            }
            .onChange(of: isReordering) { _, isActive in
                if !isActive { finishReorderDrag() }
            }
            .modifier(PullToRevealSearch(text: $query, isPresented: $isSearchPresented))
        }
        .sheet(item: $editor) { target in
            StationEditorView(station: target.station)
        }
    }

    @ViewBuilder private var emptyState: some View {
        Group {
            if !query.trimmed.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                switch mode {
                case .all:
                    ContentUnavailableView {
                        Label("No stations yet", systemImage: "antenna.radiowaves.left.and.right")
                    } description: {
                        Text("Add a station with a name, a logo and one or more stream URLs.")
                    } actions: {
                        Button("Add station") { editor = .new }
                            .buttonStyle(.glassProminent)
                    }
                case .favorites:
                    ContentUnavailableView(
                        "No favorites",
                        systemImage: "heart",
                        description: Text("Tap the heart in the player, or press and hold a station."))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func updateReorderDrag(stationID: Station.ID, location: CGPoint) {
        guard isReordering else { return }

        if draggedStationID != stationID {
            draggedStationID = stationID
            lastDropTargetID = nil
            if let frame = stationFrames[stationID] {
                dragGrabOffset = CGSize(
                    width: location.x - frame.midX,
                    height: location.y - frame.midY
                )
            } else {
                dragGrabOffset = .zero
            }
        }

        dragLocation = location

        // Trigger a reorder only after the finger crosses well into another row.
        // This avoids rapid back-and-forth moves when neighboring frames are animating.
        // Frames of filtered-out or deleted stations may linger, so only visible ones count.
        let visibleIDs = Set(visibleStations.map(\.id))
        guard let targetID = stationFrames.first(where: {
            guard $0.key != stationID, visibleIDs.contains($0.key) else { return false }
            let frame = $0.value.insetBy(dx: 0,
                                         dy: $0.value.height * 0.18)
            return frame.contains(location)
        })?.key else {
            lastDropTargetID = nil
            return
        }

        guard targetID != lastDropTargetID else { return }
        lastDropTargetID = targetID

        withAnimation(.smooth(duration: 0.24)) {
            switch mode {
            case .all: store.moveStation(stationID, relativeTo: targetID)
            case .favorites: store.moveFavorite(stationID, relativeTo: targetID)
            }
        }
    }

    private func finishReorderDrag() {
        withAnimation(.snappy(duration: 0.18)) {
            draggedStationID = nil
            lastDropTargetID = nil
        }
    }
}

/// A search field that exists during the first layout is shown expanded. Attaching it
/// just afterwards leaves it tucked away until the list is pulled down from the top.
private struct PullToRevealSearch: ViewModifier {
    @Binding var text: String
    @Binding var isPresented: Bool
    @State private var isAttached = false

    func body(content: Content) -> some View {
        Group {
            if isAttached {
                content.searchable(
                    text: $text,
                    isPresented: $isPresented,
                    placement: .navigationBarDrawer(displayMode: .automatic),
                    prompt: "Search stations"
                )
            } else {
                content
            }
        }
        .task {
            guard !isAttached else { return }
            try? await Task.sleep(for: .milliseconds(100))
            isAttached = true
        }
    }
}

struct StationCard: View {
    @Environment(StationStore.self) private var store
    @Environment(PlayerManager.self) private var player

    let station: Station
    let isPlaying: Bool
    let isSelected: Bool
    let isReordering: Bool
    let isDragging: Bool
    var onFrameChange: (CGRect) -> Void = { _ in }
    var onDragChanged: (Station.ID, CGPoint) -> Void
    var onDragEnded: () -> Void
    var onEdit: () -> Void
    var onDelete: () -> Void
    var isDragPreview = false
    @State private var isDeleteConfirmationPresented = false

    private let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)

    /// The tile is one and the same view in every mode. Swapping between separate views would
    /// rebuild the logo and title, which makes them blink.
    var body: some View {
        Button {
            guard !isReordering, !isDragPreview else { return }
            player.play(station)
        } label: {
            tileContent
        }
        .buttonStyle(.plain)
        .scaleEffect(isDragPreview ? 1.025 : 1)
        // While reordering, the original row stays put as a placeholder. The visible card is
        // rendered in the list overlay and never participates in re-layout.
        .opacity(isReordering && isDragging ? 0 : 1)
        .transaction { transaction in
            if isReordering && isDragging {
                transaction.animation = nil
            }
        }
        .contentShape(.contextMenuPreview, shape)
        // An empty menu doesn't open, so there is none while reordering.
        .contextMenu {
            if !isReordering && !isDragPreview {
                Button {
                    store.toggleFavorite(station.id)
                } label: {
                    Label(station.isFavorite ? "Remove from favorites" : "Add to favorites",
                          systemImage: station.isFavorite ? "heart.slash" : "heart")
                }
                Button(action: onEdit) { Label("Edit", systemImage: "pencil") }
                Button(role: .destructive) {
                    isDeleteConfirmationPresented = true
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
        }
        // The popup points at the view it is attached to. This one reaches a little
        // beyond the tile, which leaves a gap between the two.
        .background {
            Color.clear
                .confirmationDialog(
                    "Delete station?",
                    isPresented: $isDeleteConfirmationPresented,
                    titleVisibility: .visible,
                    presenting: station
                ) { station in
                    Button("Delete \(station.name)", role: .destructive, action: onDelete)
                } message: { _ in
                    Text("The station, its streams and its logo will be removed.")
                }
                .padding(-10)
        }
        .accessibilityLabel(station.name)
        .accessibilityHint(accessibilityHint)
        .onGeometryChange(for: CGRect.self) { geometry in
            geometry.frame(in: .named("stationList"))
        } action: { frame in
            onFrameChange(frame)
        }
    }

    private var accessibilityHint: String {
        if isReordering { return "Drag the handle to change this station's position" }
        return isPlaying ? "Pauses playback" : "Plays this station"
    }

    private var tileContent: some View {
        HStack(spacing: 14) {
            StationLogoView(station: station, size: 44)

            Text(station.name)
                .font(.headline)
                .lineLimit(1)

            Spacer(minLength: 0)

            if isReordering || isDragPreview {
                reorderHandle
            }
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, minHeight: 68)
        .glassEffect(
            isSelected
                ? .regular.tint(store.logoAccentColor(for: station).opacity(0.35))
                : .regular,
            in: shape
        )
        .animation(.smooth(duration: 0.3), value: isSelected)
        .contentShape(shape)
    }

    /// Only the handle starts a drag, so the rest of the row can still scroll the list.
    private var reorderHandle: some View {
        Image(systemName: "line.3.horizontal")
            .font(.title3)
            .foregroundStyle(.secondary)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            // The handle sits inside the tile's button, so the drag has to win over it.
            .highPriorityGesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .named("stationList"))
                    .onChanged { value in
                        onDragChanged(station.id, value.location)
                    }
                    .onEnded { _ in
                        onDragEnded()
                    }
            )
    }
}
