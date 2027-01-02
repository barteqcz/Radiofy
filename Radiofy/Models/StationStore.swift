import SwiftUI
import UIKit
import Observation
import AppIntents

/// Shared locations for the station library and its artwork.
enum StationPersistence {
    static let directoryURL = URL.applicationSupportDirectory
        .appending(path: "Radiofy", directoryHint: .isDirectory)
    static let stationsURL = directoryURL.appending(path: "stations.json")
    static let logosDirectoryURL = directoryURL.appending(path: "Logos", directoryHint: .isDirectory)
}

/// Persists stations as JSON and logos as PNG files in Application Support.
@MainActor @Observable
final class StationStore {
    private(set) var stations: [Station] = []

    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private let logosDirectory: URL
    @ObservationIgnored private let logoCache = NSCache<NSString, UIImage>()
    @ObservationIgnored private var logoPaletteCache: [String: [LogoColorSample]] = [:]

    init() {
        fileURL = StationPersistence.stationsURL
        logosDirectory = StationPersistence.logosDirectoryURL
        try? FileManager.default.createDirectory(at: logosDirectory, withIntermediateDirectories: true)
        load()
    }

    // MARK: Stations

    func station(_ id: Station.ID) -> Station? {
        stations.first { $0.id == id }
    }

    /// Favorites in their own order. Stations without a position yet keep the library order.
    var favorites: [Station] {
        stations.enumerated()
            .filter { $0.element.isFavorite }
            .sorted {
                ($0.element.favoriteOrder ?? .max, $0.offset) < ($1.element.favoriteOrder ?? .max, $1.offset)
            }
            .map(\.element)
    }

    func add(_ station: Station) {
        stations.append(station)
        save()
    }

    func update(_ station: Station) {
        guard let index = stations.firstIndex(where: { $0.id == station.id }) else { return }
        stations[index] = station
        save()
    }

    func delete(_ station: Station) {
        removeLogoFile(station.logoFileName)
        stations.removeAll { $0.id == station.id }
        save()
    }

    /// Moves a station to the position occupied by another station and persists the new order.
    func moveStation(_ stationID: Station.ID, relativeTo targetID: Station.ID) {
        guard stationID != targetID,
              let sourceIndex = stations.firstIndex(where: { $0.id == stationID }),
              let targetIndex = stations.firstIndex(where: { $0.id == targetID }) else { return }

        // Reorder a copy and assign it once. Editing `stations` in place would publish a list
        // without the moving station, and if that is the one playing, the screen would briefly
        // fall back to the default colours.
        var reordered = stations
        let movingStation = reordered.remove(at: sourceIndex)
        reordered.insert(movingStation, at: min(targetIndex, reordered.count))
        // Pin the current Favorites order first, so that this move can't change it.
        Self.applyFavoriteOrder(favorites.map(\.id), to: &reordered)
        stations = reordered
        save()
    }

    /// Moves a favorite to the position of another one without changing the library order.
    func moveFavorite(_ stationID: Station.ID, relativeTo targetID: Station.ID) {
        var ids = favorites.map(\.id)
        guard stationID != targetID,
              let sourceIndex = ids.firstIndex(of: stationID),
              let targetIndex = ids.firstIndex(of: targetID) else { return }

        ids.remove(at: sourceIndex)
        ids.insert(stationID, at: min(targetIndex, ids.count))

        var updated = stations
        Self.applyFavoriteOrder(ids, to: &updated)
        stations = updated
        save()
    }

    /// A newly added favorite goes to the end of the Favorites list.
    func toggleFavorite(_ id: Station.ID) {
        guard let index = stations.firstIndex(where: { $0.id == id }) else { return }
        var ids = favorites.map(\.id)
        var updated = stations
        updated[index].isFavorite.toggle()

        if updated[index].isFavorite {
            ids.append(id)
        } else {
            updated[index].favoriteOrder = nil
            ids.removeAll { $0 == id }
        }

        Self.applyFavoriteOrder(ids, to: &updated)
        stations = updated
        save()
    }

    private static func applyFavoriteOrder(_ ids: [Station.ID], to stations: inout [Station]) {
        for (position, id) in ids.enumerated() {
            guard let index = stations.firstIndex(where: { $0.id == id }) else { continue }
            stations[index].favoriteOrder = position
        }
    }

    // MARK: Logos

    /// Downscales the picked image, stores it as PNG and returns the file name.
    func storeLogo(from data: Data) -> String? {
        guard let image = UIImage(data: data),
              let png = image.scaledDown(toMaxDimension: 512).pngData() else { return nil }
        let name = UUID().uuidString + ".png"
        do {
            try png.write(to: logosDirectory.appending(path: name), options: .atomic)
            return name
        } catch {
            return nil
        }
    }

    func removeLogoFile(_ name: String?) {
        guard let name else { return }
        try? FileManager.default.removeItem(at: logosDirectory.appending(path: name))
        logoCache.removeObject(forKey: name as NSString)
        logoPaletteCache.removeValue(forKey: name)
    }

    /// Returns cached dominant colors sampled from a station's logo.
    /// An empty palette means that the background should use the station's stable fallback hue.
    func logoPalette(for station: Station) -> [LogoColorSample] {
        guard let name = station.logoFileName else { return [] }
        if let cached = logoPaletteCache[name] { return cached }

        let palette = logo(for: station)?.sampledAmbientColors() ?? []
        logoPaletteCache[name] = palette
        return palette
    }

    /// The same primary logo color used by the ambient background, with a stable fallback.
    func logoAccentColor(for station: Station) -> Color {
        guard let primary = logoPalette(for: station).first else {
            return Color(hue: station.hue, saturation: 0.7, brightness: 0.9)
        }
        return Color(
            hue: primary.hue,
            saturation: primary.saturation,
            brightness: primary.brightness
        )
    }

    func logoURL(for station: Station) -> URL? {
        station.logoFileName.map { logosDirectory.appending(path: $0) }
    }

    func logo(for station: Station) -> UIImage? {
        guard let name = station.logoFileName else { return nil }
        if let cached = logoCache.object(forKey: name as NSString) { return cached }
        guard let image = UIImage(contentsOfFile: logosDirectory.appending(path: name).path) else { return nil }
        logoCache.setObject(image, forKey: name as NSString)
        return image
    }

    // MARK: Persistence

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        do {
            stations = try JSONDecoder().decode([Station].self, from: data)
        } catch {
            // Keep a copy, because the next save would overwrite the unreadable list.
            let backup = fileURL.deletingLastPathComponent()
                .appending(path: "stations-unreadable-\(UUID().uuidString).json")
            try? FileManager.default.copyItem(at: fileURL, to: backup)
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(stations) else { return }
        do {
            try data.write(to: fileURL, options: .atomic)
            RadiofyShortcuts.updateAppShortcutParameters()
        } catch {
            // Keep the in-memory changes; a later save can retry persistence.
        }
    }
}

extension UIImage {
    func scaledDown(toMaxDimension maxSide: CGFloat) -> UIImage {
        let longest = max(size.width, size.height)
        guard longest > maxSide else { return self }
        let ratio = maxSide / longest
        let newSize = CGSize(width: size.width * ratio, height: size.height * ratio)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: newSize, format: format).image { _ in
            self.draw(in: CGRect(origin: .zero, size: newSize))
        }
    }
}
