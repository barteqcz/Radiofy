import SwiftUI
import AVKit
import MediaPlayer
import UIKit

struct NowPlayingView: View {
    @Environment(PlayerManager.self) private var player
    @Environment(StationStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Height shared by the stream, AirPlay and favorite buttons.
    private let controlHeight: CGFloat = 38
    @State private var isAdjustingVolume = false

    var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height

            ZStack {
                AmbientBackground(
                    hue: player.currentStation?.hue ?? 0.62,
                    logoPalette: player.currentStation.map { store.logoPalette(for: $0) } ?? []
                )
                if let station = player.currentStation {
                    if isLandscape {
                        landscapeContent(for: station, size: geo.size)
                    } else {
                        content(for: station, artSize: min(geo.size.width * 0.78, geo.size.height * 0.36, 320))
                    }
                } else {
                    ContentUnavailableView("Nothing playing",
                                           systemImage: "dot.radiowaves.left.and.right")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .top) {
                // Visual cue only; the system sheet owns the swipe-down gesture.
                // Landscape has no status bar to clear, so the handle sits much higher.
                Capsule()
                    .fill(.secondary.opacity(0.55))
                    .frame(width: 38, height: 5)
                    .padding(.top, isLandscape ? 18 : 72)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .ignoresSafeArea()
        .accessibilityAction(.escape) { dismiss() }
    }

    private func content(for station: Station, artSize: CGFloat) -> some View {
        VStack(spacing: 22) {
            StationLogoView(station: station, size: artSize)
                .shadow(color: .black.opacity(0.28), radius: 30, y: 16)
                .scaleEffect(player.isPlaying ? 1 : 0.88)
                .animation(.spring(duration: 0.5, bounce: 0.3), value: player.isPlaying)

            stationMetadata(for: station)

            transportControls
                .padding(.top, 42)
                .offset(y: -10)

            volumeSlider
                .padding(.top, 14)

            Spacer(minLength: 8)

            secondaryControls(for: station)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 132)
        .padding(.bottom, 32)
    }

    private func landscapeContent(for station: Station, size: CGSize) -> some View {
        let horizontalInset: CGFloat = 28
        let columnSpacing: CGFloat = 28
        // Use the full screen height: only a thin strip at the top for the handle and a
        // small bottom margin remain.
        let topInset: CGFloat = 28
        let bottomInset: CGFloat = 20

        let availableWidth = max(0, size.width - horizontalInset * 2 - columnSpacing)
        let leftColumnWidth = availableWidth * 0.42
        let availableHeight = max(0, size.height - topInset - bottomInset)
        let logoSize = max(0, min(availableHeight, leftColumnWidth * 0.9, 320))

        return HStack(spacing: columnSpacing) {
            // Left column: just the artwork, centred in the left 42% of the content width.
            StationLogoView(station: station, size: logoSize)
                .shadow(color: .black.opacity(0.28), radius: 30, y: 16)
                .scaleEffect(player.isPlaying ? 1 : 0.88)
                .animation(.spring(duration: 0.5, bounce: 0.3), value: player.isPlaying)
                .frame(width: leftColumnWidth)
                // Leave extra room on the Dynamic Island side in landscape.
                .offset(x: 24)
                .frame(maxHeight: .infinity)

            // Centre the main playback controls while keeping the secondary buttons
            // anchored at the bottom, as in the original landscape layout.
            VStack(spacing: 12) {
                Spacer(minLength: 0)

                stationMetadata(for: station)

                transportControls
                    .offset(y: 32)

                volumeSlider
                    .padding(.top, 2)
                    .offset(y: 32)

                Spacer(minLength: 4)

                secondaryControls(for: station)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, horizontalInset)
        .padding(.top, topInset)
        .padding(.bottom, bottomInset)
    }

    private func stationMetadata(for station: Station) -> some View {
        let metadataTitle = player.distinctTitle(for: station)

        let secondaryText: String?
        switch player.state {
        case .failed(let message):
            secondaryText = message
        default:
            secondaryText = metadataTitle == nil ? nil : station.name
        }

        let primaryText = metadataTitle ?? station.name

        // Both rows always exist, so adding or removing the second line never changes the
        // layout. A lone title is moved to the vertical centre with an offset instead.
        return VStack(spacing: 4) {
            rollingRow(primaryText, font: .title2.bold(), color: .primary, height: 28)
                .offset(y: secondaryText == nil ? 12 : 0)
            rollingRow(secondaryText, font: .subheadline, color: .secondary, height: 20)
        }
        .frame(height: 52)
        // Linear here; each letter is eased on its own.
        .animation(.linear(duration: 0.75), value: [primaryText, secondaryText ?? ""])
        .padding(.horizontal, 24)
        .offset(y: 8)
    }

    /// One line of metadata. A new string rolls up into view letter by letter while the old
    /// one rolls away over the top; with Reduce Motion they only cross-fade.
    private func rollingRow(_ text: String?, font: Font, color: Color, height: CGFloat) -> some View {
        ZStack {
            if let text {
                MarqueeText(text: text, font: font, color: color, rowHeight: height)
                    // Move the line as one piece instead of animating its internal layout.
                    .geometryGroup()
                    .id(text)
                    .transition(reduceMotion ? .opacity : AnyTransition(LetterRollTransition()))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .clipped()
    }

    /// The bar thickens and widens while a finger is on it, and the speaker icons make room.
    private var volumeSlider: some View {
        HStack(spacing: 12) {
            volumeIcon("speaker.fill")
                .offset(x: isAdjustingVolume ? -5 : 0)

            SystemVolumeSlider(isTouched: $isAdjustingVolume)
                // The slider is drawn tall and squashed to size, so that the squashed bar
                // still has a 32 pt touch area.
                .frame(height: 80)
                .scaleEffect(x: isAdjustingVolume ? 1.04 : 1, y: isAdjustingVolume ? 1 : 0.4)
                .frame(maxWidth: .infinity)
                .frame(height: 32)
                .accessibilityLabel("System volume")

            volumeIcon("speaker.wave.3.fill")
                .offset(x: isAdjustingVolume ? 5 : 0)
        }
        .frame(height: 32)
        .padding(.horizontal, 28)
        .animation(.spring(duration: 0.3, bounce: 0.25), value: isAdjustingVolume)
    }

    private func volumeIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(.white.opacity(isAdjustingVolume ? 1 : 0.72))
            .frame(width: 24, height: 32)
    }

    private var transportControls: some View {
        GlassEffectContainer(spacing: 28) {
            HStack(spacing: 28) {
                Button { player.previous() } label: {
                    Image(systemName: "backward.fill").font(.title2).frame(width: 52, height: 52)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .accessibilityLabel("Previous station")

                Button { player.togglePlayback() } label: {
                    Group {
                        if player.isLoading {
                            ProgressView().controlSize(.large)
                        } else {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.largeTitle)
                                .contentTransition(.symbolEffect(.replace))
                        }
                    }
                    .frame(width: 76, height: 76)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

                Button { player.next() } label: {
                    Image(systemName: "forward.fill").font(.title2).frame(width: 52, height: 52)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .accessibilityLabel("Next station")
            }
        }
    }

    /// Stream, AirPlay and favorite share one fixed height. They use plain buttons with an explicit
    /// glass shape because `.glass` adds its own padding, which made the heights differ.
    private func secondaryControls(for station: Station) -> some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                Menu {
                    Picker("Stream", selection: Binding(
                        get: { player.currentStreamIndex },
                        set: { player.selectStream($0) }
                    )) {
                        ForEach(Array(station.streams.enumerated()), id: \.element.id) { index, stream in
                            Text(player.streamMenuTitle(for: stream, at: index))
                                .tag(index)
                        }
                    }
                } label: {
                    Label(player.currentStreamDetails ?? player.streamSelectionTitle, systemImage: "waveform")
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.horizontal, 14)
                        .frame(maxWidth: 180)
                        .frame(height: controlHeight)
                        .glassEffect(.regular.interactive(), in: .capsule)
                        .contentShape(.capsule)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .accessibilityLabel("Stream: \(player.currentStreamDetails ?? player.streamSelectionTitle)")

                AirPlayButton()
                    .frame(width: controlHeight, height: controlHeight)
                    .glassEffect(.regular.interactive(), in: .circle)

                Button { store.toggleFavorite(station.id) } label: {
                    Image(systemName: station.isFavorite ? "heart.fill" : "heart")
                        .font(.subheadline)
                        .frame(width: controlHeight, height: controlHeight)
                        .glassEffect(.regular.interactive(), in: .circle)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(station.isFavorite ? "Remove from favorites" : "Add to favorites")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal)
    }
}


/// The system's AirPlay and output route picker.
private struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .label
        view.activeTintColor = .tintColor
        view.prioritizesVideoDevices = false
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}

private struct MarqueeText: View {
    let text: String
    let font: Font
    let color: Color
    let rowHeight: CGFloat

    private let spacing: CGFloat = 42
    @State private var textWidth: CGFloat = 0
    @State private var offset: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let availableWidth = geometry.size.width
            let overflows = textWidth > availableWidth + 1
            let distance = textWidth + spacing

            Group {
                if overflows && !reduceMotion {
                    HStack(spacing: spacing) {
                        label
                        label
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .offset(x: offset)
                    .frame(width: availableWidth, alignment: .leading)
                } else {
                    label
                        .frame(width: availableWidth, alignment: .center)
                }
            }
            .frame(width: availableWidth, height: geometry.size.height)
            .clipped()
            .background {
                Text(text)
                    .font(font)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .onGeometryChange(for: CGFloat.self) { textGeometry in
                        textGeometry.size.width
                    } action: { width in
                        guard abs(textWidth - width) > 0.5 else { return }
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) {
                            textWidth = width
                            offset = 0
                        }
                    }
                    .hidden()
            }
            .task(id: "\(text)|\(availableWidth)|\(textWidth)|\(reduceMotion)") {
                resetOffsetWithoutAnimation()
                guard overflows, !reduceMotion else { return }

                // Scroll repeatedly, resting at the start so the beginning can be read.
                // The task is cancelled when the text or layout changes.
                let duration = max(2.5, Double(distance / 28))
                var pause = 1.5
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(pause))
                    guard !Task.isCancelled else { return }

                    withAnimation(.linear(duration: duration)) {
                        offset = -distance
                    }

                    // Once the pass ends, hand off from the duplicate label to the original
                    // at the identical visual position.
                    try? await Task.sleep(for: .seconds(duration + 0.08))
                    guard !Task.isCancelled else { return }
                    resetOffsetWithoutAnimation()
                    pause = 3
                }
            }
        }
        .frame(height: rowHeight)
    }

    private func resetOffsetWithoutAnimation() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            offset = 0
        }
    }

    private var label: some View {
        Text(text)
            .font(font)
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }
}


/// MPVolumeView doesn't centre its slider vertically, so give the slider the full height.
private final class CenteredVolumeView: MPVolumeView {
    override func volumeSliderRect(forBounds bounds: CGRect) -> CGRect {
        var rect = super.volumeSliderRect(forBounds: bounds)
        // The left speaker glyph is narrower, so shift left to even out the visible gaps.
        rect.origin.x -= 4
        rect.origin.y = bounds.minY
        rect.size.height = bounds.height
        return rect
    }
}

/// Native iOS system-volume control. MPVolumeView also supplies the system route picker
/// when another audio output is available.
private struct SystemVolumeSlider: UIViewRepresentable {
    @Binding var isTouched: Bool

    func makeCoordinator() -> Coordinator { Coordinator(isTouched: $isTouched) }

    func makeUIView(context: Context) -> MPVolumeView {
        let view = CenteredVolumeView()
        view.setMinimumVolumeSliderImage(Self.trackImage(.white.withAlphaComponent(0.82)), for: .normal)
        view.setMaximumVolumeSliderImage(Self.trackImage(.white.withAlphaComponent(0.22)), for: .normal)
        view.setVolumeThumbImage(UIImage(), for: .normal)

        // Only watches the finger; the slider inside still receives every touch.
        let touch = UILongPressGestureRecognizer(target: context.coordinator,
                                                 action: #selector(Coordinator.touchChanged))
        touch.minimumPressDuration = 0
        touch.cancelsTouchesInView = false
        touch.delaysTouchesEnded = false
        touch.delegate = context.coordinator
        view.addGestureRecognizer(touch)
        return view
    }

    func updateUIView(_ view: MPVolumeView, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: MPVolumeView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    /// A 10 pt bar that stretches horizontally and keeps its rounded ends. The corners are
    /// taller than wide, so they still look round when the bar is squashed to 4 pt.
    private static func trackImage(_ color: UIColor) -> UIImage {
        let size = CGSize(width: 7, height: 10)
        return UIGraphicsImageRenderer(size: size).image { context in
            color.setFill()
            context.cgContext.addPath(CGPath(roundedRect: CGRect(origin: .zero, size: size),
                                             cornerWidth: 3, cornerHeight: 5, transform: nil))
            context.cgContext.fillPath()
        }
        .resizableImage(withCapInsets: UIEdgeInsets(top: 0, left: 3, bottom: 0, right: 3),
                        resizingMode: .stretch)
    }

    /// Reports when a finger is on the volume bar.
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private var isTouched: Binding<Bool>

        init(isTouched: Binding<Bool>) {
            self.isTouched = isTouched
        }

        @objc func touchChanged(_ recognizer: UILongPressGestureRecognizer) {
            switch recognizer.state {
            case .began: isTouched.wrappedValue = true
            case .ended, .cancelled, .failed: isTouched.wrappedValue = false
            default: break
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }
    }
}
