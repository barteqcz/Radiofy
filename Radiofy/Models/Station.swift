import Foundation

/// One playable stream URL belonging to a station.
struct StreamSource: Identifiable, Codable, Hashable {
    var id = UUID()
    var urlString: String = ""

    /// A valid http(s) URL, or nil.
    var url: URL? {
        guard let url = URL(string: urlString.trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else { return nil }
        return url
    }
}

struct Station: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var streams: [StreamSource]
    var logoFileName: String?
    var isFavorite = false
    /// Position in the Favorites list, independent of the library order.
    /// Optional so that stations saved by earlier versions still decode.
    var favoriteOrder: Int?
    var createdAt = Date()

    var hue: Double { Station.hue(for: id) }
    var initials: String { Station.initials(from: name) }

    /// Deterministic hue (0...1) so every station keeps the same accent colour.
    static func hue(for id: UUID) -> Double {
        let u = id.uuid
        return Double((Int(u.0) << 8) | Int(u.1)) / 65535.0
    }

    static func initials(from name: String) -> String {
        let letters = name.split(separator: " ").prefix(2).compactMap { $0.first }
        let result = String(letters).uppercased()
        return result.isEmpty ? "FM" : result
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
