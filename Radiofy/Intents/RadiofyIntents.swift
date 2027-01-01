import AppIntents
import Foundation

/// A lightweight Siri-facing representation of a saved Radiofy station.
struct RadiofyStationEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Radio Station")
    static let defaultQuery = RadiofyStationQuery()

    let id: UUID

    @Property(title: "Station Name")
    var name: String

    init(id: UUID, name: String) {
        self.id = id
        self.name = name
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }
}

/// Looks up stations from the same persisted library used by the app.
struct RadiofyStationQuery: EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [RadiofyStationEntity] {
        let requestedIDs = Set(identifiers)
        return loadStations()
            .filter { requestedIDs.contains($0.id) }
            .map { RadiofyStationEntity(id: $0.id, name: $0.name) }
    }

    func suggestedEntities() async throws -> [RadiofyStationEntity] {
        loadStations().map { RadiofyStationEntity(id: $0.id, name: $0.name) }
    }

    func entities(matching string: String) async throws -> [RadiofyStationEntity] {
        let query = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let stations = loadStations()

        guard !query.isEmpty else {
            return stations.map { RadiofyStationEntity(id: $0.id, name: $0.name) }
        }

        return stations
            .filter { $0.name.localizedCaseInsensitiveContains(query) }
            .map { RadiofyStationEntity(id: $0.id, name: $0.name) }
    }

    private func loadStations() -> [Station] {
        guard let data = try? Data(contentsOf: StationPersistence.stationsURL) else { return [] }
        return (try? JSONDecoder().decode([Station].self, from: data)) ?? []
    }
}

/// Starts playback using the same PlayerManager instance as the SwiftUI interface.
struct PlayRadioStationIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play Radio Station"
    static let description = IntentDescription("Plays a saved radio station in Radiofy.")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Station", description: "A radio station saved in Radiofy.")
    var station: RadiofyStationEntity

    @Dependency
    private var player: PlayerManager

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard player.play(stationID: station.id) else {
            return .result(dialog: IntentDialog("That station is no longer available in Radiofy."))
        }

        return .result(dialog: IntentDialog("Playing \(station.name) in Radiofy."))
    }
}

/// These phrases make station playback available directly from Siri and Shortcuts.
struct RadiofyShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PlayRadioStationIntent(),
            phrases: [
                "Play \(\.$station) in \(.applicationName)",
                "Play \(\.$station) on \(.applicationName)",
                "Start playing \(\.$station) in \(.applicationName)"
            ],
            shortTitle: "Play Station",
            systemImageName: "dot.radiowaves.left.and.right"
        )
    }
}
