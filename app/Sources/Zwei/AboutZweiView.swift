import CoreGraphics
import SwiftUI

struct AboutZweiView: View {
    @Environment(\.displayScale) private var displayScale
    @State private var artwork: CGImage?

    private var scale: Int { displayScale > 1 ? 2 : 1 }

    private var version: String? {
        let bundle = Bundle.main
        let release = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        if let release, !release.isEmpty {
            if let build, !build.isEmpty, build != release { return "Version \(release) (\(build))" }
            return "Version \(release)"
        }
        return build.flatMap { $0.isEmpty ? nil : "Build \($0)" }
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                if let artwork {
                    FractalGlass(artwork: artwork)
                }
            }
            .aspectRatio(Double(AboutZweiArtwork.width) / Double(AboutZweiArtwork.height), contentMode: .fit)
            .frame(maxWidth: CGFloat(AboutZweiArtwork.width))
            .accessibilityHidden(true)

            VStack(spacing: 7) {
                Text("Zwei")
                    .font(.system(size: 42, weight: .semibold, design: .rounded))
                    .accessibilityAddTraits(.isHeader)
                Text("Keyboard launcher for macOS")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                if let version {
                    Text(version)
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .padding(.top, 7)
                }
                if let copyright = Bundle.main.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String,
                   !copyright.isEmpty {
                    Text(copyright)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: scale) {
            let image = await AboutZweiArtwork.image(scale: scale)
            if !Task.isCancelled { artwork = image }
        }
    }
}

private struct FractalGlass: View {
    let artwork: CGImage
    @State private var pointer: UnitPoint?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var silhouette: Image { Image(decorative: artwork, scale: 1).resizable().interpolation(.high) }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                silhouette
                Color.clear.glassEffect(.clear.interactive(), in: Rectangle())
                    .opacity(pointer == nil ? 0.14 : 0.4)
                    .mask(silhouette)
                if let pointer {
                    RadialGradient(colors: [.white.opacity(0.85), .cyan.opacity(0.35), .purple.opacity(0.16), .clear],
                                   center: pointer, startRadius: 0, endRadius: geometry.size.width * 0.32)
                        .blendMode(.plusLighter)
                        .mask(silhouette)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(.rect)
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    guard geometry.size.width > 0, geometry.size.height > 0 else { return }
                    pointer = reduceMotion ? .center : UnitPoint(x: point.x / geometry.size.width, y: point.y / geometry.size.height)
                case .ended: pointer = nil
                }
            }
        }
    }
}

private enum AboutZweiArtwork {
    static let width = 460
    static let height = 324

    private static let standard = Task.detached(priority: .userInitiated) { render(scale: 1) }
    private static let retina = Task.detached(priority: .userInitiated) { render(scale: 2) }

    static func image(scale: Int) async -> CGImage? {
        await (scale > 1 ? retina : standard).value
    }

    private typealias RGB = SIMD3<Double>

    private static let spectrum: [RGB] = [
        RGB(0.18, 0.16, 0.73), RGB(0.27, 0.39, 1), RGB(0.13, 0.86, 0.99),
        RGB(0.37, 0.98, 0.71), RGB(1, 0.79, 0.35), RGB(1, 0.35, 0.53),
        RGB(0.83, 0.29, 0.95), RGB(0.42, 0.24, 0.97),
    ]

    private static func contains(_ x: Double, _ y: Double) -> Bool {
        let y2 = y * y
        let a = x - 0.25
        let q = a * a + y2
        if q * (q + a) <= 0.25 * y2 || (x + 1) * (x + 1) + y2 <= 0.0625 { return true }

        var u = 0.0, v = 0.0, u2 = 0.0, v2 = 0.0
        for _ in 0..<150 {
            v = 2 * u * v + y
            u = u2 - v2 + x
            u2 = u * u
            v2 = v * v
            if u2 + v2 > 4 { return false }
        }
        return true
    }

    private static func coverage(w: Int, h: Int, scale: Int) -> [UInt8] {
        let angle = 0.43
        let step = 1 / (142 * Double(scale))
        let dx = cos(angle) * step
        let dy = sin(angle) * step
        var mask = [UInt8](repeating: 0, count: w * h)
        for row in 0..<h {
            let y = Double(row) + 0.5 - Double(h) / 2
            for col in 0..<w {
                let x = Double(col) + 0.5 - Double(w) / 2
                let re = -0.51 + x * dx + y * dy
                let im = x * dy - y * dx
                var samples: UInt8 = 0
                for i in [-0.25, 0.25] {
                    for j in [-0.25, 0.25] where contains(re + i * dx + j * dy, im + i * dy - j * dx) {
                        samples += 1
                    }
                }
                mask[row * w + col] = samples
            }
        }
        return mask
    }

    // A distance field gives the edge a consistent bevel, even around the smaller bulbs.
    private static func depths(_ mask: [UInt8], w: Int, h: Int) -> [Float] {
        let diagonal: Float = 1.41421356
        var d = mask.map { $0 == 4 ? Float(1e4) : Float($0) / 4 }
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let i = y * w + x
                d[i] = min(d[i], d[i - 1] + 1, d[i - w] + 1, d[i - w - 1] + diagonal, d[i - w + 1] + diagonal)
            }
        }
        for y in stride(from: h - 2, through: 1, by: -1) {
            for x in stride(from: w - 2, through: 1, by: -1) {
                let i = y * w + x
                d[i] = min(d[i], d[i + 1] + 1, d[i + w] + 1, d[i + w - 1] + diagonal, d[i + w + 1] + diagonal)
            }
        }
        return d
    }

    private static func prism(_ t: Double) -> RGB {
        let v = (t - floor(t)) * Double(spectrum.count)
        let i = Int(v)
        let f = v - Double(i)
        let blend = f * f * (3 - 2 * f)
        return spectrum[i] + (spectrum[(i + 1) % spectrum.count] - spectrum[i]) * blend
    }

    private static func shade(x: Double, y: Double, depth: Double, nx: Double, ny: Double) -> RGB {
        let bevel = exp(-depth / 9)
        let light = max(0, 0.40 * nx + 0.89 * ny)
        let warp = sin(3.6 * x + 2.1 * y) + 0.42 * sin(7.2 * x - 3 * y)
        let flow = y - 0.30 * warp + 0.18 * x
        let band = 0.5 + 0.5 * cos(17 * flow + 2.2 * bevel)
        let refraction = 0.39 + 0.39 * flow + 0.19 * x + 0.12 * band
        let body = prism(refraction) * (0.66 + 0.34 * band)
        let rim = prism(refraction - 0.21 + 0.11 * ny) * (0.43 + 0.39 * light)
        let edge = RGB(0.15, 0.17, 0.32) * exp(-depth / 0.85)
        let arc = flow + 0.32 + 0.23 * (x - 0.38) * (x - 0.38)
        let gloss = exp(-920 * arc * arc) * exp(-3.2 * (x - 0.19) * (x - 0.19))
        let glint = bevel * pow(light, 4) * 0.85 + gloss * (1 - bevel) * 0.57
        let base = body * (1 - 0.63 * bevel) + rim * bevel + edge
        return base + (RGB(0.93, 0.98, 1) - base) * min(1, glint)
    }

    private static func render(scale: Int) -> CGImage? {
        let w = width * scale, h = height * scale
        let mask = coverage(w: w, h: h, scale: scale)
        let field = depths(mask, w: w, h: h)
        let delta = 3 * scale
        let normalizer = Double(2 * delta)
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        for row in 0..<h {
            for col in 0..<w {
                let i = row * w + col
                guard mask[i] > 0 else { continue }
                let alpha = Double(mask[i]) / 4
                let nx = Double(field[row * w + min(w - 1, col + delta)] - field[row * w + max(0, col - delta)]) / normalizer
                let ny = Double(field[min(h - 1, row + delta) * w + col] - field[max(0, row - delta) * w + col]) / normalizer
                let rgb = shade(x: (2 * Double(col) / Double(w) - 1) * 1.25, y: 2 * Double(row) / Double(h) - 1,
                                depth: Double(field[i]) / Double(scale), nx: nx, ny: ny)
                for channel in 0..<3 {
                    rgba[i * 4 + channel] = UInt8((min(1, max(0, rgb[channel])) * alpha * 255).rounded())
                }
                rgba[i * 4 + 3] = UInt8((alpha * 255).rounded())
            }
        }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: colorSpace,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
