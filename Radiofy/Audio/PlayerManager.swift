import AVFoundation
import NowPlaying
import Observation
import CoreMedia

/// Converts common ICY payloads (including iHeart's title/text and artist fields) into
/// a clean "Artist - Title" string instead of displaying transport/debug attributes.
private enum StreamMetadataParser {
    static func displayTitle(from raw: String) -> String? {
        let source = raw.trimmed
        guard !source.isEmpty else { return nil }

        let lowered = source.lowercased()
        if lowered.hasPrefix("priv:") ||
            lowered.contains("com.apple.streamingtransportstreamtimestamp") {
            return nil
        }

        if let titleEntry = findTitle(in: source) {
            // Trim separators and whitespace together. Trimming punctuation after whitespace
            // can expose a new trailing space (for example, "Artist - "), which then creates
            // a doubled gap before the " - " separator in the displayed title.
            let edgeCharacters = CharacterSet.whitespacesAndNewlines
                .union(CharacterSet(charactersIn: "-–—|,:;"))
            let inferredArtist = String(source[..<titleEntry.start])
                .trimmingCharacters(in: edgeCharacters)
            let artist = findArtist(in: source)?.value ?? inferredArtist
            return artist.isEmpty ? titleEntry.value : "\(artist) - \(titleEntry.value)"
        }

        // An explicitly present but empty ICY title is "no metadata", not a
        // literal title such as "StreamTitle='';".
        if containsTitleField(in: source) { return nil }

        // Ignore the URL/debug fields sometimes appended to otherwise plain ICY titles.
        let plainTitle = source.components(separatedBy: "StreamUrl=").first?.trimmed ?? source
        return plainTitle.isEmpty ? nil : plainTitle
    }

    static func containsTitleField(in source: String) -> Bool {
        source.contains(#/(?i)(?:^|[,;\s])(?:title|text|streamtitle)\s*=/#)
    }

    // The value ends only at a matching quote that is followed by a separator, the next
    // attribute or the end of the string, so apostrophes ("can't") stay part of the title.
    private static func findTitle(in source: String) -> Attribute? {
        attribute(source.firstMatch(
            of: #/(?i)(?:^|[,;\s])(?:title|text|streamtitle)\s*=\s*(["'])(.*?)\1(?=\s*(?:[,;]|$)|\s+[\w-]+=)/#))
    }

    private static func findArtist(in source: String) -> Attribute? {
        attribute(source.firstMatch(
            of: #/(?i)(?:^|[,;\s])(?:artist)\s*=\s*(["'])(.*?)\1(?=\s*(?:[,;]|$)|\s+[\w-]+=)/#))
    }

    private typealias Attribute = (value: String, start: String.Index)

    private static func attribute(_ match: Regex<(Substring, Substring, Substring)>.Match?) -> Attribute? {
        guard let match else { return nil }
        let value = String(match.output.2).trimmed
        return value.isEmpty ? nil : (value, match.range.lowerBound)
    }
}

/// AVFoundation metadata items are immutable references whose value is loaded through
/// AVFoundation's asynchronous API. This wrapper permits transferring those references to
/// the task that performs the asynchronous load.
private struct SendableMetadataItem: @unchecked Sendable {
    let value: AVMetadataItem
}

/// Receives ICY / ID3 "now playing" titles from the live stream.
final class MetadataBridge: NSObject, AVPlayerItemMetadataOutputPushDelegate, @unchecked Sendable {
    var onTitle: (@Sendable (String) -> Void)?

    private static let titleIdentifiers: Set<AVMetadataIdentifier> = [
        .icyMetadataStreamTitle, .commonIdentifierTitle, .id3MetadataTitleDescription
    ]

    func metadataOutput(_ output: AVPlayerItemMetadataOutput,
                        didOutputTimedMetadataGroups groups: [AVTimedMetadataGroup],
                        from track: AVPlayerItemTrack?) {
        let items = groups.flatMap { $0.items }.map(SendableMetadataItem.init(value:))
        let callback = onTitle
        Task {
            for reference in items {
                let item = reference.value
                guard let id = item.identifier, Self.titleIdentifiers.contains(id) else { continue }
                if let value = try? await item.load(.stringValue) {
                    if let title = StreamMetadataParser.displayTitle(from: value) {
                        callback?(title)
                        break
                    }

                    // Empty ICY title fields explicitly clear the previous track title.
                    // Otherwise the last real song title could remain visible indefinitely.
                    if value.trimmed.isEmpty || StreamMetadataParser.containsTitleField(in: value) {
                        callback?("")
                        break
                    }
                }
            }
        }
    }
}

/// Short requests, separate from playback, that describe a stream.
private enum StreamProbe {
    private static let maximumBytes = 65_536

    /// Reads stream response headers without downloading a live stream body.
    @concurrent
    static func response(for url: URL) async -> HTTPURLResponse? {
        var request = request(for: url, timeout: 8)
        request.setValue("1", forHTTPHeaderField: "Icy-MetaData")
        let session = session(requestTimeout: 8, resourceTimeout: 10)
        // Cancels the endless body as soon as the headers have arrived.
        defer { session.invalidateAndCancel() }
        let result = try? await session.bytes(for: request)
        return result?.1 as? HTTPURLResponse
    }

    /// Estimates a missing AAC bitrate from a short prefix of the actual ADTS stream.
    /// Disables ICY metadata interleaving, and stops as soon as enough consecutive frames
    /// have arrived (or after a strict 64 KB limit).
    @concurrent
    static func aacBitrate(for url: URL) async -> Int? {
        var request = request(for: url, timeout: 4)
        request.setValue("0", forHTTPHeaderField: "Icy-MetaData")
        request.setValue("bytes=0-65535", forHTTPHeaderField: "Range")
        let session = session(requestTimeout: 4, resourceTimeout: 5)
        defer { session.invalidateAndCancel() }

        var received = Data()
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else { return nil }
            for try await byte in bytes {
                received.append(byte)
                if received.count.isMultiple(of: 1_024), let bitrate = estimatedAACBitrate(in: received) {
                    return bitrate
                }
                if received.count >= maximumBytes { break }
            }
        } catch {
            // A slow stream times out; whatever arrived may still be enough.
        }
        return estimatedAACBitrate(in: received)
    }

    private static func request(for url: URL, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("Radiofy/1.0", forHTTPHeaderField: "User-Agent")
        return request
    }

    private static func session(requestTimeout: TimeInterval, resourceTimeout: TimeInterval) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = resourceTimeout
        return URLSession(configuration: configuration)
    }

    private static func estimatedAACBitrate(in data: Data) -> Int? {
        let bytes = Array(data)
        let sampleRates = [
            96_000, 88_200, 64_000, 48_000, 44_100, 32_000, 24_000,
            22_050, 16_000, 12_000, 11_025, 8_000, 7_350
        ]
        guard bytes.count >= 7 else { return nil }

        // Find an ADTS sync word, then follow frame lengths to avoid counting false syncs
        // that happen to occur inside compressed audio payloads.
        for start in 0...(bytes.count - 7) {
            guard isADTSHeader(bytes, at: start) else { continue }

            var offset = start
            var frameCount = 0
            var totalBits = 0.0
            var totalDuration = 0.0

            while offset + 7 <= bytes.count, isADTSHeader(bytes, at: offset) {
                let frequencyIndex = Int((bytes[offset + 2] >> 2) & 0x0f)
                guard frequencyIndex < sampleRates.count else { break }

                let frameLength =
                    (Int(bytes[offset + 3] & 0x03) << 11) |
                    (Int(bytes[offset + 4]) << 3) |
                    (Int(bytes[offset + 5] & 0xe0) >> 5)
                let headerLength = (bytes[offset + 1] & 0x01) == 1 ? 7 : 9
                guard frameLength >= headerLength, offset + frameLength <= bytes.count else { break }

                let rawDataBlocks = Int(bytes[offset + 6] & 0x03) + 1
                totalBits += Double(frameLength * 8)
                totalDuration += Double(1_024 * rawDataBlocks) / Double(sampleRates[frequencyIndex])
                frameCount += 1
                offset += frameLength
            }

            if frameCount >= 5, totalDuration > 0 {
                let kbps = totalBits / totalDuration / 1_000
                if (8...1_000).contains(kbps) {
                    return Int(kbps.rounded())
                }
            }
        }

        return nil
    }

    private static func isADTSHeader(_ bytes: [UInt8], at offset: Int) -> Bool {
        guard offset + 1 < bytes.count else { return false }
        return bytes[offset] == 0xff && (bytes[offset + 1] & 0xf6) == 0xf0
    }
}

@MainActor @Observable
final class PlayerManager {
    enum PlaybackState: Equatable {
        case idle, loading, playing, paused, failed(String)
    }

    // MARK: Observable state

    private(set) var currentStationID: Station.ID?
    private(set) var currentStreamIndex = 0
    private(set) var state: PlaybackState = .idle
    private(set) var nowPlayingTitle: String?
    private(set) var currentStreamFormat: String?
    private(set) var currentStreamBitrate: Int?

    var currentStation: Station? {
        guard let id = currentStationID else { return nil }
        return store?.station(id)
    }
    var isPlaying: Bool { state == .playing }
    var isLoading: Bool { state == .loading }

    var streamSelectionTitle: String {
        if let currentStreamDetails { return currentStreamDetails }
        if let currentStreamFormat { return currentStreamFormat }
        return isLoading ? "Detecting…" : "Stream details unavailable"
    }

    func streamMenuTitle(for stream: StreamSource, at index: Int) -> String {
        if index == currentStreamIndex { return streamSelectionTitle }
        if let format = stream.url.flatMap({ Self.codecName(for: $0) }) { return format }
        return "Alternative stream \(index + 1)"
    }

    /// Detected media information for the active stream, when AVFoundation exposes it.
    var currentStreamDetails: String? {
        var details: [String] = []
        if let currentStreamFormat { details.append(currentStreamFormat) }
        if let currentStreamBitrate { details.append("\(currentStreamBitrate) kbps") }
        return details.isEmpty ? nil : details.joined(separator: " · ")
    }

    /// The current stream title, or `nil` when it is missing or only repeats the station name.
    func distinctTitle(for station: Station) -> String? {
        guard let title = nowPlayingTitle?.trimmed else { return nil }
        let identity = Self.normalizedIdentity(title)
        guard !identity.isEmpty, identity != Self.normalizedIdentity(station.name) else { return nil }
        return title
    }

    /// Compare the visible identity rather than raw stream bytes. ICY metadata can
    /// contain non-breaking/zero-width characters or punctuation around the station name.
    private static func normalizedIdentity(_ value: String) -> String {
        let folded = value.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
        return String(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    // MARK: Internals

    @ObservationIgnored private weak var store: StationStore?
    /// Publishes this object to the Lock Screen, Control Center and accessories.
    @ObservationIgnored private var session: MediaSession<PlayerManager>?
    @ObservationIgnored private var sessionObservations: [NotificationCenter.ObservationToken] = []
    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private var item: AVPlayerItem?
    @ObservationIgnored private var metadataOutput: AVPlayerItemMetadataOutput?
    @ObservationIgnored private var itemObservation: NSKeyValueObservation?
    @ObservationIgnored private var controlObservation: NSKeyValueObservation?
    @ObservationIgnored private var resolveTask: Task<Void, Never>?
    @ObservationIgnored private var timeoutTask: Task<Void, Never>?
    @ObservationIgnored private var streamInfoTask: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private let metadataBridge = MetadataBridge()
    /// Streams tried since the last successful playback; drives failover.
    @ObservationIgnored private var attempts = 0
    @ObservationIgnored private var wasInterrupted = false
    /// What the listener asked for. Unlike `state`, a pause made by the system doesn't change it.
    @ObservationIgnored private var wantsPlayback = false
    /// Whether this playback session has produced audio, so that drops are worth retrying.
    @ObservationIgnored private var hasPlayed = false
    @ObservationIgnored private var retryRound = 0
    private static let retryDelays = [2, 4, 8, 16, 30]

    func configure(store: StationStore) {
        guard self.store == nil else { return }
        self.store = store
        player.automaticallyWaitsToMinimizeStalling = true

        controlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let status = player.timeControlStatus
            Task { @MainActor in self?.timeControlChanged(status) }
        }
        metadataBridge.onTitle = { [weak self] title in
            Task { @MainActor in self?.setTitle(title) }
        }
        setupNotifications()
    }

    // MARK: Public controls

    func play(_ station: Station, streamIndex: Int = 0) {
        guard !station.streams.isEmpty else { return }
        if station.id == currentStationID {
            togglePlayback()
            return
        }
        currentStationID = station.id
        startFresh(at: min(streamIndex, station.streams.count - 1))
    }

    /// Starts a saved station selected by an App Intent without toggling active playback.
    @discardableResult
    func play(stationID: Station.ID) -> Bool {
        guard let station = store?.station(stationID), !station.streams.isEmpty else { return false }

        if station.id == currentStationID {
            if !isPlaying && !isLoading {
                startFresh(at: currentStreamIndex)
            }
        } else {
            currentStationID = station.id
            startFresh(at: 0)
        }

        return true
    }

    func selectStream(_ index: Int) {
        guard currentStation?.streams.indices.contains(index) == true else { return }
        startFresh(at: index)
    }

    func togglePlayback() {
        switch state {
        case .playing, .loading:
            pause()
        case .paused, .failed, .idle:
            if currentStationID != nil { startFresh(at: currentStreamIndex) }
        }
    }

    func pause() {
        wantsPlayback = false
        wasInterrupted = false
        timeoutTask?.cancel()
        resolveTask?.cancel()
        player.pause()
        nowPlayingTitle = nil
        set(.paused)
    }

    func stop() {
        wantsPlayback = false
        timeoutTask?.cancel()
        resolveTask?.cancel()
        player.pause()
        player.replaceCurrentItem(with: nil)
        tearDownItem()
        currentStationID = nil
        nowPlayingTitle = nil
        state = .idle
        session = nil
    }

    /// Set while the Favorites tab is open, so next and previous stay within favorites.
    var stepsThroughFavorites = false

    func next() { step(1) }
    func previous() { step(-1) }

    private func step(_ delta: Int) {
        guard let store, !store.stations.isEmpty else { return }
        let favorites = stepsThroughFavorites ? store.favorites : []
        // With no favorites there is nothing to narrow down to, so use every station.
        let list = favorites.isEmpty ? store.stations : favorites
        let current = list.firstIndex { $0.id == currentStationID } ?? (delta > 0 ? -1 : 0)
        let target = list[((current + delta) % list.count + list.count) % list.count]
        guard !target.streams.isEmpty else { return }
        currentStationID = target.id
        startFresh(at: 0)
    }

    // MARK: Streaming

    private func startFresh(at index: Int) {
        activateSession()
        publishSession()
        wantsPlayback = true
        wasInterrupted = false
        hasPlayed = false
        retryRound = 0
        attempts = 1
        // The station may have been edited since this index was chosen.
        let count = currentStation?.streams.count ?? 0
        beginStream(at: index < count ? index : 0)
    }

    private func beginStream(at index: Int) {
        guard let station = currentStation, station.streams.indices.contains(index) else {
            fail("This station has no streams.")
            return
        }
        // Stop listening to the previous item, so it can't affect the new stream.
        tearDownItem()
        currentStreamIndex = index
        currentStreamFormat = nil
        currentStreamBitrate = nil
        nowPlayingTitle = nil
        set(.loading)
        resolveTask?.cancel()

        guard let url = station.streams[index].url else {
            advanceAfterFailure()
            return
        }
        armTimeout()
        resolveTask = Task { [weak self] in
            let resolved = await PlaylistResolver.resolve(url)
            guard !Task.isCancelled else { return }
            self?.begin(url: resolved)
        }
    }

    private func begin(url: URL) {
        tearDownItem()
        let newItem = AVPlayerItem(url: url)
        let output = AVPlayerItemMetadataOutput(identifiers: nil)
        output.setDelegate(metadataBridge, queue: .main)
        newItem.add(output)
        metadataOutput = output

        itemObservation = newItem.observe(\.status, options: [.new]) { [weak self] observed, _ in
            let status = observed.status
            Task { @MainActor in
                guard let self, self.item === observed, status == .failed else { return }
                self.advanceAfterFailure()
            }
        }
        item = newItem
        player.replaceCurrentItem(with: newItem)
        player.play()
        monitorStreamInfo(for: newItem, fallbackURL: url)
    }

    /// Fail over to the next stream; wraps around; gives up after every stream was tried.
    private func advanceAfterFailure() {
        guard let station = currentStation, !station.streams.isEmpty else {
            fail("This station has no streams.")
            return
        }
        guard attempts < station.streams.count else {
            if hasPlayed, retryRound < Self.retryDelays.count {
                retryAfterDelay()
            } else {
                fail("None of this station's streams could be played.")
            }
            return
        }
        attempts += 1
        beginStream(at: (currentStreamIndex + 1) % station.streams.count)
    }

    /// Every stream failed although audio was playing earlier, which usually means the network
    /// dropped. Wait, then go through the streams again.
    private func retryAfterDelay() {
        let delay = Self.retryDelays[retryRound]
        retryRound += 1
        timeoutTask?.cancel()
        resolveTask?.cancel()
        player.replaceCurrentItem(with: nil)
        tearDownItem()
        set(.loading)
        resolveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, let station = self.currentStation,
                  !station.streams.isEmpty else { return }
            self.attempts = 1
            self.beginStream(at: (self.currentStreamIndex + 1) % station.streams.count)
        }
    }

    private func fail(_ message: String) {
        wantsPlayback = false
        timeoutTask?.cancel()
        resolveTask?.cancel()
        player.pause()
        player.replaceCurrentItem(with: nil)
        tearDownItem()
        set(.failed(message))
    }

    private func armTimeout() {
        timeoutTask?.cancel()
        timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            self?.advanceAfterFailure()
        }
    }

    private func tearDownItem() {
        streamInfoTask?.cancel()
        streamInfoTask = nil
        itemObservation?.invalidate()
        itemObservation = nil
        metadataOutput?.setDelegate(nil, queue: nil)
        metadataOutput = nil
        item = nil
    }

    private func monitorStreamInfo(for streamItem: AVPlayerItem, fallbackURL: URL) {
        streamInfoTask?.cancel()
        streamInfoTask = Task { [weak self, weak streamItem] in
            guard let self, let streamItem, !Task.isCancelled else { return }
            await self.detectStreamFormat(for: streamItem, fallbackURL: fallbackURL)
        }
    }

    private func detectStreamFormat(for streamItem: AVPlayerItem, fallbackURL: URL) async {
        guard item === streamItem else { return }
        currentStreamFormat = Self.codecName(for: fallbackURL)

        // Many radio servers expose the codec and nominal bitrate in their HTTP/ICY headers.
        // Probe only until response headers arrive; never wait for or download the live audio body.
        let response = await StreamProbe.response(for: fallbackURL)
        guard item === streamItem else { return }

        if let headerFormat = Self.codecName(for: response?.mimeType) {
            currentStreamFormat = headerFormat
        }
        if let headerBitrate = Self.bitrate(from: response) {
            currentStreamBitrate = headerBitrate
        }

        do {
            let tracks = try await streamItem.asset.loadTracks(withMediaType: .audio)
            for track in tracks {
                let descriptions = try await track.load(.formatDescriptions)
                guard item === streamItem else { return }
                if let codec = descriptions.lazy.compactMap({ Self.codecName(for: $0) }).first {
                    currentStreamFormat = codec
                    break
                }
            }
        } catch {
            // Live streams do not always expose format descriptions; keep URL/header detection.
        }

        // AAC stations often omit icy-br and AVPlayer may not publish an access-log estimate.
        // Estimate their nominal bitrate from consecutive ADTS frames as a final fallback.
        if currentStreamBitrate == nil, currentStreamFormat == "AAC" {
            let frameBitrate = await StreamProbe.aacBitrate(for: fallbackURL)
            guard item === streamItem else { return }
            if currentStreamBitrate == nil {
                currentStreamBitrate = frameBitrate
            }
        }
    }

    private static func bitrate(from response: HTTPURLResponse?) -> Int? {
        guard let response else { return nil }

        let headerNames = [
            "icy-br", "icy-bitrate", "ice-bitrate",
            "x-audiocast-bitrate", "x-stream-bitrate", "bitrate"
        ]
        for name in headerNames {
            guard let rawValue = response.value(forHTTPHeaderField: name),
                  let numericPart = rawValue.split(whereSeparator: { !$0.isNumber && $0 != "." }).first,
                  let parsed = Double(numericPart),
                  parsed.isFinite else { continue }

            // ICY bitrate headers are normally kbps; tolerate servers reporting bits per second.
            let kbps = parsed > 10_000 ? parsed / 1_000 : parsed
            if (8...10_000).contains(kbps) {
                return Int(kbps.rounded())
            }
        }
        return nil
    }

    private static func codecName(for mimeType: String?) -> String? {
        guard let mimeType else { return nil }
        let normalized = mimeType.lowercased()
        if normalized.contains("opus") { return "Opus" }
        let baseType = normalized.split(separator: ";").first.map { String($0).trimmed } ?? normalized

        return switch baseType {
        case "audio/mpeg", "audio/mp3", "audio/x-mpeg", "audio/mpeg3", "audio/x-mp3": "MP3"
        case "audio/aac", "audio/aacp", "audio/x-aac", "audio/mp4", "audio/x-m4a": "AAC"
        case "audio/ogg", "application/ogg": "Ogg"
        case "audio/opus": "Opus"
        case "audio/flac", "audio/x-flac": "FLAC"
        case "audio/wav", "audio/wave", "audio/x-wav": "WAV"
        case "audio/3gpp": "AMR"
        default: nil
        }
    }

    private static func codecName(for description: CMFormatDescription) -> String? {
        let subtype = CMFormatDescriptionGetMediaSubType(description)
        guard let code = String(bytes: [
            UInt8((subtype >> 24) & 0xff),
            UInt8((subtype >> 16) & 0xff),
            UInt8((subtype >> 8) & 0xff),
            UInt8(subtype & 0xff)
        ], encoding: .ascii) else { return nil }

        return switch code {
        case "aac ", "aach", "aacp", "aacl", "aace", "mp4a": "AAC"
        case ".mp3", "mp3 ": "MP3"
        case "opus", "Opus": "Opus"
        case "flac", "fLaC": "FLAC"
        case "alac": "ALAC"
        case "lpcm": "PCM"
        default: nil
        }
    }

    private static func codecName(for url: URL) -> String? {
        return switch url.pathExtension.lowercased() {
        case "aac", "aacp", "m4a": "AAC"
        case "mp3", "mpga", "mpeg": "MP3"
        case "opus": "Opus"
        case "ogg": "Ogg"
        case "flac": "FLAC"
        case "wav": "WAV"
        default: nil
        }
    }

    private func timeControlChanged(_ status: AVPlayer.TimeControlStatus) {
        switch status {
        case .playing:
            // Ignore a late callback that arrives after pause or stop.
            guard wantsPlayback else { return }
            timeoutTask?.cancel()
            attempts = 0
            retryRound = 0
            hasPlayed = true
            if state != .playing { set(.playing) }
        case .waitingToPlayAtSpecifiedRate:
            if state == .playing {
                set(.loading)
                armTimeout()
            }
        case .paused:
            if state == .playing {
                nowPlayingTitle = nil
                set(.paused)
            } // paused by the system
        @unknown default:
            break
        }
    }

    private func setTitle(_ title: String) {
        // Ignore any metadata callback that arrives after playback has been paused or stopped.
        guard state == .loading || state == .playing else { return }

        let cleanedTitle = title.trimmed
        let resolvedTitle = cleanedTitle.isEmpty ? nil : cleanedTitle
        guard resolvedTitle != nowPlayingTitle else { return }

        nowPlayingTitle = resolvedTitle
    }

    private func set(_ newState: PlaybackState) {
        state = newState
    }

    // MARK: Audio session & system integration

    private func activateSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)
    }

    private func publishSession() {
        let session = self.session ?? MediaSession(self)
        self.session = session
        Task {
            // The first works in the background too (Siri, Shortcuts). The second puts the
            // session on the Lock Screen and only has an effect in the foreground.
            try? await session.requestToBecomeApplicationPrimary()
            try? await session.requestToBecomeSystemPrimary()
        }
    }

    private func setupNotifications() {
        let center = NotificationCenter.default

        observers.append(center.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil, queue: .main
        ) { [weak self] note in
            let failed = note.object as? AVPlayerItem
            Task { @MainActor in
                guard let self, let failed, failed === self.item else { return }
                self.advanceAfterFailure()
            }
        })

        // A live stream has no end: reaching one means the server dropped the connection.
        observers.append(center.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main
        ) { [weak self] note in
            let ended = note.object as? AVPlayerItem
            Task { @MainActor in
                guard let self, let ended, ended === self.item, self.wantsPlayback else { return }
                self.advanceAfterFailure()
            }
        })

        let audioSession = AVAudioSession.sharedInstance()
        sessionObservations = [
            center.addObserver(of: audioSession, for: .didBecomeInactive) { [weak self] message in
                // Only interruptions matter; the app's own deactivations are ignored.
                guard case .systemInterruption = message.deactivationResult else { return }
                self?.interruptionBegan()
            },
            center.addObserver(of: audioSession, for: .resumptionRecommendation) { [weak self] message in
                self?.resume(following: message.recommendation)
            }
        ]

        observers.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
                .flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            Task { @MainActor in
                // Headphones unplugged: stop like the system does.
                guard let self, reason == .oldDeviceUnavailable, self.wantsPlayback else { return }
                self.pause()
            }
        })
    }

    private func interruptionBegan() {
        // The system may already have paused the player, so `state` can't be used here.
        guard wantsPlayback else { return }
        pause()
        wasInterrupted = true
    }

    private func resume(following recommendation: AVAudioSession.ResumptionRecommendation) {
        if wasInterrupted, recommendation == .shouldResume, currentStationID != nil {
            startFresh(at: currentStreamIndex)
        }
        wasInterrupted = false
    }

    // MARK: Now Playing support

    fileprivate func artwork(for station: Station) -> Artwork? {
        guard let name = station.logoFileName, let url = store?.logoURL(for: station) else { return nil }
        return Artwork(id: name) { _ in
            try ArtworkRepresentation(data: Data(contentsOf: url))
        }
    }
}

// MARK: - Now Playing

/// The framework observes this model, so the system follows every change without being told.
extension PlayerManager: MediaSessionRepresentable {
    nonisolated var id: String { "radiofy-player" }

    var content: (any MediaContentRepresentable)? {
        guard let station = currentStation else { return nil }
        let track = distinctTitle(for: station)

        // The station name moves to the second line only when there is a track title to show.
        return GenericContent(
            id: "\(station.id.uuidString)|\(track ?? "")",
            title: track ?? station.name,
            subtitle: track == nil ? nil : station.name,
            type: .audio,
            duration: .live,
            artwork: artwork(for: station)
        )
    }

    var playbackSnapshot: MediaPlaybackSnapshot? {
        let playbackState: MediaPlaybackSnapshot.PlaybackState = switch state {
        case .playing: .playing()
        case .loading: .buffering
        case .paused, .failed: .paused
        case .idle: .stopped
        }
        return MediaPlaybackSnapshot(state: playbackState)
    }

    var commands: [MediaCommand] {
        [
            .play { [weak self] in
                guard let self, !self.isPlaying, !self.isLoading else { return }
                self.togglePlayback()
            },
            .pause { [weak self] in
                guard let self, self.isPlaying || self.isLoading else { return }
                self.pause()
            },
            .togglePlayPause { [weak self] in self?.togglePlayback() },
            .next { [weak self] in self?.next() },
            .previous { [weak self] in self?.previous() }
        ]
    }
}
