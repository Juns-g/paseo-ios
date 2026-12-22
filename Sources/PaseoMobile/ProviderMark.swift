// Adapted from monocode/mobile/src/features/sessions/ProviderLogo.tsx and
// monocode/mobile/src/features/sessions/providerSvgs.ts (MIT, Copyright (c) 2026 Nick).
import PaseoCore
import SwiftUI
import UIKit

/// A provider's mark, drawn from its SVG path data so it is crisp at any size and takes the
/// surrounding foreground style when it is a single-colour mark. Providers without art get a
/// monogram in a brand colour.
struct ProviderMark: View {
    let provider: String
    var size: CGFloat = 20

    var body: some View {
        Group {
            if let art = ProviderArt.art(for: provider) {
                ZStack {
                    ForEach(art.layers.indices, id: \.self) { index in
                        ProviderLayerView(layer: art.layers[index], viewBox: art.viewBox)
                    }
                }
            } else {
                ProviderMonogram(provider: provider)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Native menus consume a Label's Image, so rasterize the same local vector for their icon slot.
@MainActor
enum ProviderMenuIcon {
    private static let images = NSCache<NSString, UIImage>()

    static func image(for mark: String) -> Image {
        let key = mark as NSString
        if let image = images.object(forKey: key) { return Image(uiImage: image).renderingMode(.template) }
        let renderer = ImageRenderer(content: ProviderMark(provider: mark, size: 18).foregroundStyle(.black))
        renderer.scale = 3
        guard let image = renderer.uiImage else { return Image(systemName: "cpu") }
        images.countLimit = 128
        images.setObject(image, forKey: key)
        return Image(uiImage: image).renderingMode(.template)
    }
}

extension AgentSummary {
    @MainActor func providerMark(in store: AppStore) -> String {
        ModelReference.mark(provider: provider, baseProvider: store.session(for: self)?.providerBases[provider], model: model)
    }
}

private struct ProviderLayerView: View {
    let layer: ProviderArt.Layer
    let viewBox: CGRect

    var body: some View {
        let shape = ProviderShape(path: layer.path, viewBox: viewBox)
        let style = FillStyle(eoFill: layer.evenOdd)
        switch layer.paint {
        case .tint:
            shape.fill(.foreground, style: style)
        case .color(let color):
            shape.fill(color, style: style)
        case .gradient(let gradient, let start, let end):
            shape.fill(LinearGradient(gradient: gradient, startPoint: start, endPoint: end), style: style)
        }
    }
}

/// Fits an SVG path, given in `viewBox` units, into the square a view is laid out in.
private struct ProviderShape: Shape {
    let path: Path
    let viewBox: CGRect

    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / max(viewBox.width, viewBox.height)
        let origin = CGPoint(x: rect.midX - viewBox.width * scale / 2, y: rect.midY - viewBox.height * scale / 2)
        return path.applying(CGAffineTransform(translationX: origin.x, y: origin.y)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -viewBox.minX, y: -viewBox.minY))
    }
}

/// A rounded tile with the provider's initial, for providers whose mark isn't ported.
private struct ProviderMonogram: View {
    let provider: String

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            RoundedRectangle(cornerRadius: side * 0.28, style: .continuous)
                .fill(ProviderArt.brandColor(for: provider))
                .overlay {
                    Text(provider.first.map { String($0).uppercased() } ?? "?")
                        .font(.system(size: side * 0.6, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .minimumScaleFactor(0.5)
                }
        }
    }
}

/// The ported marks, keyed by Paseo provider id.
struct ProviderArt: Sendable {
    enum Paint: Sendable {
        /// The surrounding foreground style, as Monocode's single-colour marks take `color`.
        case tint
        case color(Color)
        case gradient(Gradient, start: UnitPoint, end: UnitPoint)
    }

    struct Layer: Sendable {
        var path: Path
        var paint: Paint
        var evenOdd = false
    }

    var viewBox: CGRect
    var layers: [Layer]

    static func art(for provider: String) -> ProviderArt? {
        all[canonical(provider)]
    }

    /// The provider's name as its menu entry reads; Monocode's HARNESS_NAMES, plus Paseo's own ids.
    static func displayName(for provider: String) -> String {
        let names = ["claude": "Claude", "codex": "Codex", "cursor": "Cursor", "grok": "Grok", "opencode": "OpenCode", "pi": "Pi",
                     "omp": "OMP", "fx": "FX", "hermes": "Hermes", "antigravity": "Antigravity", "devin": "Devin",
                     "gemini": "Gemini", "deepseek": "DeepSeek", "trae": "TRAE", "copilot": "Copilot", "kiro": "Kiro", "minimax": "MiniMax"]
        let id = canonical(ModelReference.mark(provider: provider))
        return names[id] ?? (provider.isEmpty ? provider : provider.prefix(1).uppercased() + provider.dropFirst())
    }

    /// Paseo ids that are another id's mark.
    private static func canonical(_ provider: String) -> String {
        let id = provider.lowercased()
        switch id {
        case "claude-code", "claude_code", "anthropic": return "claude"
        case "open-code": return "opencode"
        case "cursor-agent": return "cursor"
        default: return id
        }
    }

    /// Brand colours of marks that are not ported; any other id gets a stable colour from the
    /// project palette.
    static func brandColor(for provider: String) -> Color {
        switch canonical(provider) {
        case "gemini": return Color(hex: 0x3186FF)
        case "copilot": return Color(hex: 0x8534F3)
        case "kiro": return Color(hex: 0x9046FF)
        case "minimax", "minimax-code": return Color(hex: 0xF23F5D)
        default:
            let hsl = ProjectColor.palette[ProjectColor.index(for: provider)]
            // HSL to HSB.
            let value = hsl.lightness + hsl.saturation * min(hsl.lightness, 1 - hsl.lightness)
            let saturation = value == 0 ? 0 : 2 * (1 - hsl.lightness / value)
            return Color(hue: hsl.hue / 360, saturation: saturation, brightness: value)
        }
    }

    private static let square = CGRect(x: -4, y: -4, width: 37, height: 37)
    private static func vertical(_ stops: [Gradient.Stop], from: CGFloat, to: CGFloat) -> Paint {
        .gradient(Gradient(stops: stops), start: UnitPoint(x: 0.5, y: from), end: UnitPoint(x: 0.5, y: to))
    }

    private static let all: [String: ProviderArt] = {
        func layer(_ d: String, _ paint: Paint = .tint, evenOdd: Bool = false) -> Layer {
            Layer(path: SVGPath.parse(d), paint: paint, evenOdd: evenOdd)
        }
        let standard = CGRect(x: 0, y: 0, width: 24, height: 24)
        return [
            "gemini": ProviderArt(viewBox: standard, layers: [
                layer(ProviderPathData.gemini, .gradient(Gradient(colors: [Color(hex: 0x3D70E9), Color(hex: 0x80ADFF)]),
                                                         start: .bottomLeading, end: .topTrailing)),
            ]),
            "trae": ProviderArt(viewBox: standard, layers: [layer(ProviderPathData.trae, evenOdd: true)]),
            "deepseek": ProviderArt(viewBox: standard, layers: [
                layer(ProviderPathData.deepseek, .color(Color(hex: 0x4D6BFE)), evenOdd: true),
            ]),
            "claude": ProviderArt(viewBox: square, layers: [layer(ProviderPathData.claude, .color(Color(hex: 0xD97757)))]),
            "codex": ProviderArt(viewBox: square, layers: [
                Layer(path: Path(ellipseIn: CGRect(x: 5, y: 6, width: 18, height: 18)), paint: .color(.white)),
                // The gradient runs from y=1 to y=28 of the 37-unit box that starts at -4.
                layer(ProviderPathData.codex, vertical([.init(color: Color(hex: 0xB1A7FF), location: 0),
                                                        .init(color: Color(hex: 0x7A9DFF), location: 0.5),
                                                        .init(color: Color(hex: 0x3941FF), location: 1)], from: 5 / 37, to: 32 / 37)),
            ]),
            "cursor": ProviderArt(viewBox: square, layers: [layer(ProviderPathData.cursor, evenOdd: true)]),
            "grok": ProviderArt(viewBox: CGRect(x: 0, y: 0, width: 35, height: 33),
                                layers: [layer(ProviderPathData.grok1), layer(ProviderPathData.grok2)]),
            "opencode": ProviderArt(viewBox: square, layers: [layer(ProviderPathData.opencode, evenOdd: true)]),
            "pi": ProviderArt(viewBox: square, layers: [layer(ProviderPathData.pi1, evenOdd: true), layer(ProviderPathData.pi2)]),
            "omp": ProviderArt(viewBox: CGRect(x: 0, y: 0, width: 64, height: 64), layers: [
                // Monocode's oklch pink, violet and cyan, as sRGB.
                layer(ProviderPathData.omp, .gradient(Gradient(colors: [Color(hex: 0xF05FB5), Color(hex: 0x8C6AE8), Color(hex: 0x3ECFDA)]),
                                                      start: .topLeading, end: .bottomTrailing)),
            ]),
            "fx": ProviderArt(viewBox: square, layers: [layer(ProviderPathData.fx)]),
            "hermes": ProviderArt(viewBox: CGRect(x: 0, y: 0, width: 512, height: 512), layers: [layer(ProviderPathData.hermes, evenOdd: true)]),
            // Monocode blurs ten ellipses inside this shape; its colours are approximated as a gradient.
            "antigravity": ProviderArt(viewBox: CGRect(x: 0, y: 0, width: 113, height: 113), layers: [
                layer(ProviderPathData.antigravity, vertical([.init(color: Color(hex: 0xFC413D), location: 0.15),
                                                              .init(color: Color(hex: 0xFBBC04), location: 0.4),
                                                              .init(color: Color(hex: 0x3186FF), location: 0.75)], from: 0, to: 1)),
            ]),
            "devin": ProviderArt(viewBox: CGRect(x: 48, y: 47, width: 331, height: 331), layers: [layer(ProviderPathData.devin)]),
        ]
    }()
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// Parses SVG path data (`d`) into a SwiftUI `Path`. Covers the commands the provider marks use:
/// M L H V C S Q T Z in both cases. Arcs are not supported; parsing stops at one.
enum SVGPath {
    static func parse(_ d: String) -> Path {
        var scanner = PathScanner(Array(d.utf8))
        var path = Path()
        var current = CGPoint.zero
        var subpathStart = CGPoint.zero
        // The previous curve's last control point, reflected by S and T.
        var lastCubic: CGPoint?
        var lastQuad: CGPoint?
        var command: UInt8 = 0

        while true {
            scanner.skipSeparators()
            guard let next = scanner.peek else { break }
            if next.isLetter {
                command = next
                scanner.advance()
            } else if command == 0 || command == UInt8(ascii: "Z") || command == UInt8(ascii: "z") {
                break
            }
            let relative = command.isLowercase
            let base = relative ? current : .zero
            func point() -> CGPoint? {
                guard let x = scanner.number(), let y = scanner.number() else { return nil }
                return CGPoint(x: base.x + x, y: base.y + y)
            }

            var cubic: CGPoint?
            var quad: CGPoint?
            switch command.uppercased {
            case UInt8(ascii: "M"):
                guard let p = point() else { return path }
                path.move(to: p)
                current = p
                subpathStart = p
                // Further pairs after a moveto are implicit linetos.
                command = relative ? UInt8(ascii: "l") : UInt8(ascii: "L")
            case UInt8(ascii: "L"):
                guard let p = point() else { return path }
                path.addLine(to: p)
                current = p
            case UInt8(ascii: "H"):
                guard let x = scanner.number() else { return path }
                current.x = relative ? current.x + x : x
                path.addLine(to: current)
            case UInt8(ascii: "V"):
                guard let y = scanner.number() else { return path }
                current.y = relative ? current.y + y : y
                path.addLine(to: current)
            case UInt8(ascii: "C"):
                guard let c1 = point(), let c2 = point(), let p = point() else { return path }
                path.addCurve(to: p, control1: c1, control2: c2)
                cubic = c2
                current = p
            case UInt8(ascii: "S"):
                let c1 = lastCubic.map { CGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) } ?? current
                guard let c2 = point(), let p = point() else { return path }
                path.addCurve(to: p, control1: c1, control2: c2)
                cubic = c2
                current = p
            case UInt8(ascii: "Q"):
                guard let c = point(), let p = point() else { return path }
                path.addQuadCurve(to: p, control: c)
                quad = c
                current = p
            case UInt8(ascii: "T"):
                let c = lastQuad.map { CGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) } ?? current
                guard let p = point() else { return path }
                path.addQuadCurve(to: p, control: c)
                quad = c
                current = p
            case UInt8(ascii: "Z"):
                path.closeSubpath()
                current = subpathStart
            default:
                return path
            }
            lastCubic = cubic
            lastQuad = quad
        }
        return path
    }

    private struct PathScanner {
        let bytes: [UInt8]
        var index = 0

        init(_ bytes: [UInt8]) { self.bytes = bytes }

        var peek: UInt8? { index < bytes.count ? bytes[index] : nil }
        mutating func advance() { index += 1 }

        mutating func skipSeparators() {
            while let byte = peek, byte == 0x20 || byte == 0x2C || byte == 0x0A || byte == 0x0D || byte == 0x09 { index += 1 }
        }

        /// The next number, which may run straight into the following one: "1.5.5" and "1-2".
        mutating func number() -> CGFloat? {
            skipSeparators()
            let start = index
            if let sign = peek, sign == UInt8(ascii: "-") || sign == UInt8(ascii: "+") { index += 1 }
            var digits = 0
            while let byte = peek, byte.isDigit { index += 1; digits += 1 }
            if peek == UInt8(ascii: ".") {
                index += 1
                while let byte = peek, byte.isDigit { index += 1; digits += 1 }
            }
            guard digits > 0 else { index = start; return nil }
            if let e = peek, e == UInt8(ascii: "e") || e == UInt8(ascii: "E") {
                var probe = index + 1
                if probe < bytes.count, bytes[probe] == UInt8(ascii: "-") || bytes[probe] == UInt8(ascii: "+") { probe += 1 }
                if probe < bytes.count, bytes[probe].isDigit {
                    index = probe
                    while let byte = peek, byte.isDigit { index += 1 }
                }
            }
            return Double(String(decoding: bytes[start..<index], as: UTF8.self)).map { CGFloat($0) }
        }
    }
}

private extension UInt8 {
    var isDigit: Bool { self >= 0x30 && self <= 0x39 }
    var isLetter: Bool { (self >= 0x41 && self <= 0x5A) || (self >= 0x61 && self <= 0x7A) }
    var isLowercase: Bool { self >= 0x61 && self <= 0x7A }
    var uppercased: UInt8 { isLowercase ? self - 0x20 : self }
}
