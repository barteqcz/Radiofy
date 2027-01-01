import SwiftUI
import UIKit

/// Logo tile: the picked image, or a coloured monogram when there is none.
struct LogoView: View {
    var image: UIImage?
    var name: String
    var hue: Double
    var size: CGFloat

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(hue: hue, saturation: 0.55, brightness: 0.92),
                    Color(hue: (hue + 0.09).truncatingRemainder(dividingBy: 1), saturation: 0.75, brightness: 0.6)
                ],
                startPoint: .topLeading, endPoint: .bottomTrailing)
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else if name.trimmed.isEmpty {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: size * 0.32, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
            } else {
                Text(Station.initials(from: name))
                    .font(.system(size: size * 0.36, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .minimumScaleFactor(0.5)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: size * 0.24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .strokeBorder(.white.opacity(0.25), lineWidth: 1)
        }
    }
}

struct StationLogoView: View {
    @Environment(StationStore.self) private var store
    let station: Station
    var size: CGFloat

    var body: some View {
        LogoView(image: store.logo(for: station), name: station.name, hue: station.hue, size: size)
    }
}

/// Slowly drifting mesh gradient sampled from the active station's logo when available.
struct LogoColorSample: Equatable {
    let hue: Double
    let saturation: Double
    let brightness: Double
}

extension UIImage {
    func sampledAmbientColors() -> [LogoColorSample] {
        guard let source = cgImage else { return [] }

        let width = 24
        let height = 24
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.union(
            CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        )
        let didRender = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: bitmapInfo.rawValue
            ) else { return false }
            context.interpolationQuality = .high
            context.draw(source, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
            return true
        }
        guard didRender else { return [] }

        struct Bucket {
            var count = 0
            var saturationTotal = 0.0
            var brightnessTotal = 0.0
        }
        var buckets = Array(repeating: Bucket(), count: 12)

        for pixelIndex in 0..<(width * height) {
            let offset = pixelIndex * 4
            let alpha = CGFloat(pixels[offset + 3]) / 255
            guard alpha > 0.25 else { continue }

            let red = CGFloat(pixels[offset]) / 255
            let green = CGFloat(pixels[offset + 1]) / 255
            let blue = CGFloat(pixels[offset + 2]) / 255
            var sampleHue: CGFloat = 0
            var saturation: CGFloat = 0
            var brightness: CGFloat = 0
            var sampleAlpha: CGFloat = 0
            let didGetHue = UIColor(red: red, green: green, blue: blue, alpha: alpha)
                .getHue(&sampleHue, saturation: &saturation, brightness: &brightness, alpha: &sampleAlpha)

            // Ignore transparent, nearly grey, and near-white pixels so a white logo
            // canvas does not overpower the actual artwork.
            guard didGetHue, saturation >= 0.22, brightness >= 0.12, brightness <= 0.98 else { continue }
            let bucketIndex = min(11, Int(Double(sampleHue) * 12))
            buckets[bucketIndex].count += 1
            buckets[bucketIndex].saturationTotal += Double(saturation)
            buckets[bucketIndex].brightnessTotal += Double(brightness)
        }

        let ranked = buckets.enumerated()
            .filter { $0.element.count > 0 }
            .sorted {
                let leftScore = Double($0.element.count) * ($0.element.saturationTotal / Double($0.element.count))
                let rightScore = Double($1.element.count) * ($1.element.saturationTotal / Double($1.element.count))
                return leftScore > rightScore
            }
        guard let largestBucket = ranked.first?.element.count else { return [] }

        return ranked
            .filter { Double($0.element.count) >= Double(largestBucket) * 0.06 }
            .prefix(4)
            .map { index, bucket in
                let count = Double(bucket.count)
                return LogoColorSample(
                    hue: (Double(index) + 0.5) / 12,
                    saturation: bucket.saturationTotal / count,
                    brightness: bucket.brightnessTotal / count
                )
            }
    }
}

struct AmbientBackground: View {
    var hue: Double = 0.62
    var logoPalette: [LogoColorSample] = []

    @State private var drift = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var palette: [LogoColorSample] {
        let fallback = LogoColorSample(hue: hue, saturation: 0.7, brightness: 0.82)
        var colors = logoPalette.isEmpty ? [fallback] : logoPalette
        while colors.count < 3 {
            let previous = colors[colors.count - 1]
            let shift = colors.count == 1 ? 0.085 : -0.085
            colors.append(LogoColorSample(
                hue: (previous.hue + shift + 1).truncatingRemainder(dividingBy: 1),
                saturation: max(0.5, previous.saturation * 0.9),
                brightness: previous.brightness
            ))
        }
        return colors
    }

    private func tone(_ sample: LogoColorSample, saturation: Double, brightness: Double) -> Color {
        Color(
            hue: sample.hue,
            saturation: min(0.9, max(0.4, sample.saturation * saturation)),
            brightness: min(0.95, max(0.28, sample.brightness * brightness))
        )
    }

    var body: some View {
        let cx: Float = drift ? 0.66 : 0.34
        let cy: Float = drift ? 0.38 : 0.62
        let primary = palette[0]
        let secondary = palette[1]
        let tertiary = palette[2]

        MeshGradient(
            width: 3, height: 3,
            points: [
                [0, 0], [0.5, 0], [1, 0],
                [0, 0.5], [cx, cy], [1, 0.5],
                [0, 1], [0.5, 1], [1, 1]
            ],
            colors: [
                tone(primary, saturation: 0.95, brightness: 0.92),
                tone(secondary, saturation: 0.82, brightness: 0.82),
                tone(tertiary, saturation: 0.9, brightness: 0.88),
                tone(secondary, saturation: 0.9, brightness: 0.76),
                tone(primary, saturation: 1.0, brightness: 1.0),
                tone(tertiary, saturation: 0.82, brightness: 0.72),
                tone(tertiary, saturation: 0.95, brightness: 0.68),
                tone(secondary, saturation: 0.9, brightness: 0.78),
                tone(primary, saturation: 0.88, brightness: 0.72)
            ])
        .opacity(0.5)
        .background(Color(.systemBackground))
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 1.2), value: logoPalette)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 8).repeatForever(autoreverses: true)) { drift = true }
        }
    }
}

/// Rolls text upwards letter by letter, starting from the left.
struct LetterRollTransition: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content.textRenderer(LetterRollRenderer(phase: phase.value))
    }
}

/// Draws each letter at its own point of the roll. Using a renderer keeps the normal letter
/// spacing, which splitting the string into separate views would not.
private struct LetterRollRenderer: TextRenderer {
    /// -1 before appearing (below), 0 at rest, 1 after disappearing (above).
    var phase: Double

    var animatableData: Double {
        get { phase }
        set { phase = newValue }
    }

    /// Share of the animation spent on the delay between the first and the last letter.
    private let stagger = 0.45

    var displayPadding: EdgeInsets {
        EdgeInsets(top: 24, leading: 0, bottom: 24, trailing: 0)
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        let letters = layout.flatMap { $0 }.flatMap { $0 }
        let leaving = phase > 0
        let elapsed = leaving ? abs(phase) : 1 - abs(phase)

        for (index, letter) in letters.enumerated() {
            let delay = stagger * Double(index) / Double(max(1, letters.count - 1))
            let linear = min(1, max(0, (elapsed - delay) / (1 - stagger)))
            let progress = linear * linear * (3 - 2 * linear)
            let height = letter.typographicBounds.rect.height

            var copy = context
            copy.translateBy(x: 0, y: leaving ? -height * progress : height * (1 - progress))
            copy.opacity = leaving ? 1 - progress : progress
            copy.draw(letter)
        }
    }
}
