import SwiftUI

enum PlayerTransition {
    static let sourceID = "nowPlaying"
}

/// Compact floating player shared by the main screen and other player surfaces.
struct MiniPlayerView: View {
    @Environment(PlayerManager.self) private var player
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var swipeDirection: CGFloat = -1

    var namespace: Namespace.ID
    var landscapeMode = false
    var onOpen: () -> Void

    var body: some View {
        Group {
            if let station = player.currentStation {
                stationContent(for: station)
            } else {
                Label("Choose a station", systemImage: "dot.radiowaves.left.and.right")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func stationContent(for station: Station) -> some View {
        HStack(spacing: 12) {
            // Keep this flexible identity slot stable so the transport buttons never
            // participate in the station-change transition or shift horizontally.
            ZStack(alignment: .leading) {
                stationIdentity(for: station)
                    .id(station.id)
                    .transition(
                        .asymmetric(
                            insertion: .move(edge: swipeDirection > 0 ? .leading : .trailing)
                                .combined(with: .opacity),
                            removal: .move(edge: swipeDirection > 0 ? .trailing : .leading)
                                .combined(with: .opacity)
                        )
                    )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(.snappy(duration: 0.32), value: player.currentStationID)

            Button { player.togglePlayback() } label: {
                Group {
                    if player.isLoading {
                        ProgressView()
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

            if (landscapeMode || placement != .inline) {
                Button { player.next() } label: {
                    Image(systemName: "forward.fill").frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Next station")
            }
        }
        .padding(.horizontal, 16)
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
        .matchedTransitionSource(id: PlayerTransition.sourceID, in: namespace)
        .simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onEnded { value in
                    let horizontal = value.translation.width
                    let vertical = value.translation.height
                    guard abs(horizontal) >= 55,
                          abs(horizontal) > abs(vertical) * 1.2 else { return }

                    // Match Apple Music: swipe right for the previous item, left for the next.
                    swipeDirection = horizontal > 0 ? 1 : -1
                    withAnimation(.snappy(duration: 0.32)) {
                        if horizontal > 0 {
                            player.previous()
                        } else {
                            player.next()
                        }
                    }
                }
        )
    }

    /// Only the artwork and station text are replaced when changing stations.
    /// The playback buttons remain siblings in the fixed outer row.
    private func stationIdentity(for station: Station) -> some View {
        let track = player.distinctTitle(for: station)
        // The inline accessory has room for one line only, so the track takes the name's place.
        let showsTwoLines = landscapeMode || placement != .inline

        return HStack(spacing: 12) {
            StationLogoView(station: station, size: 34)

            VStack(alignment: .leading, spacing: 0) {
                // Same order as the now playing screen: the track on top, the station below.
                // A lone station name takes the top line, centred when there are two rows.
                ZStack(alignment: .leading) {
                    TickerText(text: track ?? station.name,
                               font: .subheadline.weight(.semibold),
                               color: .primary,
                               textStyle: .subheadline)
                        .geometryGroup()
                        .id(track ?? station.name)
                        .transition(metadataTransition)
                }
                .clipped()
                .offset(y: showsTwoLines && track == nil ? 8 : 0)

                if showsTwoLines {
                    // The row is always there, so an outgoing name has room to roll away.
                    ZStack(alignment: .leading) {
                        if track != nil {
                            TickerText(text: station.name, font: .caption, color: .secondary, textStyle: .caption)
                                .geometryGroup()
                                .transition(metadataTransition)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 16, alignment: .leading)
                    .clipped()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Linear here; each letter is eased on its own.
            .animation(.linear(duration: 0.75), value: track)
        }
    }

    private var metadataTransition: AnyTransition {
        reduceMotion ? .opacity : AnyTransition(LetterRollTransition())
    }
}

/// A single line that loops horizontally when it is too long, resting briefly at the start.
private struct TickerText: View {
    let text: String
    let font: Font
    let color: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric private var lineHeight: CGFloat
    @State private var contentWidth: CGFloat = 0
    @State private var startDate = Date()

    private let spacing: CGFloat = 28
    private let scrollSpeed: CGFloat = 26
    private let pauseAtStart: TimeInterval = 1.1

    init(text: String, font: Font, color: Color, textStyle: Font.TextStyle) {
        self.text = text
        self.font = font
        self.color = color
        _lineHeight = ScaledMetric(wrappedValue: textStyle == .caption ? 16 : 20,
                                   relativeTo: textStyle)
    }

    private var measuredText: some View {
        Text(text)
            .font(font)
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .onGeometryChange(for: CGFloat.self) { geometry in
                geometry.size.width
            } action: { width in
                contentWidth = width
            }
    }

    var body: some View {
        GeometryReader { geometry in
            let distance = contentWidth + spacing
            let shouldScroll = !reduceMotion && contentWidth > geometry.size.width + 1
            let travelDuration = max(1, Double(distance / scrollSpeed))
            let cycleDuration = pauseAtStart + travelDuration

            TimelineView(.animation(paused: !shouldScroll)) { timeline in
                let elapsed = max(0, timeline.date.timeIntervalSince(startDate))
                let phase = shouldScroll ? elapsed.truncatingRemainder(dividingBy: cycleDuration) : 0
                let progress = max(0, min(1, (phase - pauseAtStart) / travelDuration))

                HStack(spacing: spacing) {
                    measuredText
                    if shouldScroll {
                        measuredText.accessibilityHidden(true)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
                .offset(x: shouldScroll ? -distance * CGFloat(progress) : 0)
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .leading)
                .clipped()
            }
        }
        .frame(height: lineHeight)
    }
}
