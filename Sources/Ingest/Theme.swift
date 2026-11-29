import SwiftUI
import AppKit

// Look: black and white, glass buttons (Liquid Glass on macOS 26).

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255,
                  blue: Double(hex & 0xff) / 255, opacity: 1)
    }

    static func dyn(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { a in
            let h = a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((h >> 16) & 0xff) / 255, green: CGFloat((h >> 8) & 0xff) / 255,
                           blue: CGFloat(h & 0xff) / 255, alpha: 1)
        })
    }
}

enum Theme {
    static var bg: Color { Color.dyn(0xF1F1F0, 0x0D0D0D) }
    static var plate: Color { Color.dyn(0xFFFFFF, 0x181818) }
    static var plateEdge: Color { Color.dyn(0xE3E3E1, 0x2A2A2A) }
    static var well: Color { Color.dyn(0xF4F4F3, 0x101010) }
    static var key: Color { Color.dyn(0xFFFFFF, 0x242424) }
    static var ink: Color { Color.dyn(0x111111, 0xF2F2F2) }
    static var muted: Color { Color.dyn(0x8A8A88, 0x7C7C7C) }
    static var accent: Color { Color.dyn(0x161616, 0xF2F2F2) }
    static var accentInk: Color { Color.dyn(0xFFFFFF, 0x111111) }
    static var ok: Color { ink }

    static let keyTop = Color.dyn(0xFFFFFF, 0x3D3D3D)
    static let keyBottom = Color.dyn(0xEFEFED, 0x262626)
    static let rimTop = Color.dyn(0xFFFFFF, 0x5C5C5C)
    static let rimBottom = Color.dyn(0xCFCFCC, 0x121212)
    static let accentTop = Color.dyn(0x3C3C3C, 0xFFFFFF)
    static let accentBottom = Color.dyn(0x090909, 0xD4D4D4)
    static let accentRimTop = Color.dyn(0x707070, 0xFFFFFF)
    static let accentRimBottom = Color.dyn(0x000000, 0x9E9E9E)

    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }

    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

enum KeyKind { case plain, accent }


/// Button with a 3D feel: domed gradient, glossy top edge, soft shadow instead of a hard border.
/// Springs in with a spring animation when pressed, lifts slightly on hover.
struct KeyButtonStyle: ButtonStyle {
    var kind: KeyKind = .plain
    var wide = false
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        KeyBody(configuration: configuration, kind: kind, wide: wide, compact: compact)
    }
}

private struct KeyBody: View {
    let configuration: ButtonStyle.Configuration
    let kind: KeyKind
    let wide: Bool
    let compact: Bool
    @Environment(\.isEnabled) private var enabled
    @State private var hover = false

    var body: some View {
        if #available(macOS 26, *) { glass } else { classic }
    }

    /// Real Liquid Glass (macOS 26) plus custom springiness: press in when pressed, lift on hover.
    @available(macOS 26, *)
    private var glass: some View {
        let down = configuration.isPressed
        let lifted = hover && !down
        let shape = RoundedRectangle(cornerRadius: compact ? 9 : 17, style: .continuous)
        return configuration.label
            .font(Theme.ui(13, .semibold))
            .foregroundStyle(kind == .accent ? Theme.accentInk : Theme.ink)
            .padding(.horizontal, compact ? 7 : (wide ? 22 : 15))
            .padding(.vertical, compact ? 6 : 9)
            .frame(minHeight: compact ? 28 : 34)
            .glassEffect(kind == .accent ? .regular.tint(Theme.accent).interactive() : .regular.interactive(), in: shape)
            // Briefly "pressed in" when pressed: gloss gone, surface darker
            .overlay(shape.fill(Color.black.opacity(down ? 0.08 : 0)).allowsHitTesting(false))
            .shadow(color: .black.opacity(down ? 0.04 : (lifted ? 0.14 : 0.07)), radius: down ? 2 : (lifted ? 12 : 6), y: down ? 1 : (lifted ? 6 : 3))
            .scaleEffect(down ? 0.96 : (lifted ? 1.02 : 1))
            .opacity(enabled ? 1 : 0.4)
            .animation(.spring(response: 0.24, dampingFraction: 0.78), value: down)
            .animation(.spring(response: 0.34, dampingFraction: 0.85), value: lifted)
            .onHover { hover = $0 && enabled }
            .contentShape(shape)
    }

    /// Older macOS versions: simulated dome with soft shadow.
    private var classic: some View {
        let down = configuration.isPressed
        let lifted = hover && !down
        let shape = RoundedRectangle(cornerRadius: compact ? 9 : 12, style: .continuous)
        return configuration.label
            .font(Theme.ui(13, .semibold))
            .foregroundStyle(kind == .accent ? Theme.accentInk : Theme.ink)
            .padding(.horizontal, compact ? 7 : (wide ? 22 : 14))
            .padding(.vertical, compact ? 6 : 9)
            .frame(minHeight: compact ? 28 : 34)
            .background { KeySurface(shape: shape, accent: kind == .accent, pressed: down) }
            .shadow(color: .black.opacity(down ? 0.08 : 0.12), radius: down ? 0.5 : 1.2, y: down ? 0.3 : 1)
            .shadow(color: .black.opacity(down ? 0.03 : (lifted ? 0.16 : 0.09)), radius: down ? 2 : (lifted ? 14 : 8), y: down ? 1 : (lifted ? 7 : 4))
            .scaleEffect(down ? 0.965 : (lifted ? 1.015 : 1))
            .opacity(enabled ? 1 : 0.4)
            .animation(.spring(response: 0.26, dampingFraction: 0.8), value: down)
            .animation(.spring(response: 0.38, dampingFraction: 0.88), value: lifted)
            .onHover { hover = $0 && enabled }
            .contentShape(shape)
    }
}

/// The domed surface – also used for icon tiles.
struct KeySurface<S: InsettableShape>: View {
    let shape: S
    var accent = false
    var pressed = false

    var body: some View {
        ZStack {
            shape.fill(LinearGradient(colors: accent ? [Theme.accentTop, Theme.accentBottom] : [Theme.keyTop, Theme.keyBottom],
                                      startPoint: .top, endPoint: .bottom))
            // Gloss in the upper half, almost gone when pressed (looks pressed in)
            shape.fill(LinearGradient(colors: [.white.opacity(accent ? 0.18 : 0.55), .white.opacity(0)],
                                      startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.55)))
                .opacity(pressed ? 0.25 : 1)
            shape.strokeBorder(LinearGradient(colors: accent ? [Theme.accentRimTop, Theme.accentRimBottom] : [Theme.rimTop, Theme.rimBottom],
                                              startPoint: .top, endPoint: .bottom), lineWidth: 1)
        }
    }
}

struct Plate: ViewModifier {
    var padding: CGFloat = 16
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.plate))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.plateEdge, lineWidth: 1))
    }
}

extension View {
    func plate(_ padding: CGFloat = 16) -> some View { modifier(Plate(padding: padding)) }
}

struct LED: View {
    var color: Color
    var body: some View {
        Circle().fill(color).frame(width: 8, height: 8)
    }
}

struct Chip: View {
    var text: String
    var accent = false
    var body: some View {
        Text(text)
            .font(Theme.ui(11, .semibold))
            .foregroundStyle(accent ? Theme.accentInk : Theme.ink)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(accent ? Theme.accent : Theme.key))
            .overlay(Capsule().strokeBorder(accent ? Theme.accent : Theme.plateEdge, lineWidth: 1))
    }
}

/// Progress as a row of keys that fills with the accent color.
struct KeyProgress: View {
    var value: Double
    var segments = 32

    var body: some View {
        GeometryReader { g in
            let gap: CGFloat = 4
            let w = max(1, (g.size.width - gap * CGFloat(segments - 1)) / CGFloat(segments))
            HStack(spacing: gap) {
                ForEach(0..<segments, id: \.self) { i in
                    let on = Double(i) < value * Double(segments)
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(on ? Theme.accent : Theme.key)
                        .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .strokeBorder(Theme.plateEdge, lineWidth: on ? 0 : 1))
                        .frame(width: w)
                }
            }
        }
        .frame(height: 12)
        .animation(.easeOut(duration: 0.25), value: value)
    }
}

struct InsetField: View {
    var label: String
    @Binding var text: String

    var body: some View {
        TextField(label, text: $text)
            .textFieldStyle(.plain)
            .font(Theme.ui(13))
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.well))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.plateEdge, lineWidth: 1))
    }
}

func fmtBytes(_ b: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
}
