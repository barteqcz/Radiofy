import Foundation

/// Many radio sites publish .pls / .m3u playlists instead of the raw stream.
/// AVPlayer can't play those directly, so we pull out the first stream URL.
enum PlaylistResolver {
    static func resolve(_ url: URL) async -> URL {
        let ext = url.pathExtension.lowercased()
        guard ext == "pls" || ext == "m3u" else { return url }
        do {
            var request = URLRequest(url: url, timeoutInterval: 8)
            request.setValue("Radiofy/1.0", forHTTPHeaderField: "User-Agent")
            let (data, _) = try await URLSession.shared.data(for: request)
            let chunk = data.prefix(64_000)
            guard let text = String(data: chunk, encoding: .utf8) ?? String(data: chunk, encoding: .isoLatin1) else {
                return url
            }
            for raw in text.split(whereSeparator: \.isNewline) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                let lower = line.lowercased()
                if lower.hasPrefix("file"), let eq = line.firstIndex(of: "=") {
                    let value = String(line[line.index(after: eq)...]).trimmed
                    if let found = URL(string: value), found.scheme?.hasPrefix("http") == true { return found }
                } else if lower.hasPrefix("http"), let found = URL(string: line) {
                    return found
                }
            }
        } catch {}
        return url
    }
}
