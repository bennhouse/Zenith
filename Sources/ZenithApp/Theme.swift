// Copied from Pick (Studio Matte reference implementation).
// "Studio Matte" (linee_guida_estetica_studio_matte.md): one dark, opaque theme of neutral greys
// (R = G = B), white text, no system blue. Colour only where it is data (the photo, the histogram,
// labels) or a minimal state.
import AppKit
import SwiftUI

// MARK: Palette

extension Color {
    /// Viewer default, wells, empty tracks.
    static let well = Color(white: 0.06)
    /// Top bar, frame, side panels.
    static let window = Color(white: 0.09)
    /// Main work area: filmstrip, gallery, lists, modal panels.
    static let page = Color(white: 0.12)
    /// Odd rows (2 % white over `page`).
    static let stripe = Color.white.opacity(0.02)
    /// Selected row or item: flat, square, edge to edge.
    static let selection = Color.white.opacity(0.12)
    /// Text fields, chosen segments, secondary buttons, handles.
    static let raised = Color(white: 0.165)
    static let raisedHover = Color(white: 0.20)
    /// The one colour of every 1 pt line.
    static let line = Color.white.opacity(0.09)
    /// Focused field, active selection frame, floating panel edges.
    static let lineStrong = Color.white.opacity(0.18)
    static let shadow = Color.black.opacity(0.5)
    /// Titles, main items, active values, selected icons.
    static let strong = Color(white: 0.94)
    /// Secondary text, symbols of buttons at rest, labels.
    static let soft = Color(white: 0.68)
    /// Secondary metadata, placeholders, counters, units.
    static let quiet = Color(white: 0.44)

    // Functional states, desaturated (used only where strictly needed).
    static let positive = Color(hex: 0x6BA38A)
    static let caution = Color(hex: 0xC9A45C)
    static let danger = Color(hex: 0xC96A63)

    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: 1)
    }
}

extension NSColor {
    static let matteWell = NSColor(white: 0.06, alpha: 1)
    static let matteWindow = NSColor(white: 0.09, alpha: 1)
    static let mattePage = NSColor(white: 0.12, alpha: 1)
    static let matteStrong = NSColor(white: 0.94, alpha: 1)
    static let matteDanger = NSColor(srgbRed: 0xC9 / 255.0, green: 0x6A / 255.0, blue: 0x63 / 255.0, alpha: 1)
}

/// Type scale (pt).
enum TypeScale {
    static let title: CGFloat = 18
    static let panel: CGFloat = 14
    static let body: CGFloat = 13
    static let small: CGFloat = 11
    static let micro: CGFloat = 10
}

// MARK: Motion

enum Motion {
    static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// Standard: (0.3, 0, 0.2, 1), 0.22 s. With Reduce Motion every animation is a 0.15 s fade.
    static var standard: Animation { reduceMotion ? .easeInOut(duration: 0.15) : .timingCurve(0.3, 0, 0.2, 1, duration: 0.22) }
    /// Pointer over a control.
    static var hover: Animation { reduceMotion ? .easeInOut(duration: 0.15) : .easeOut(duration: 0.12) }
}

// MARK: Surfaces

struct Hairline: View {
    var vertical = false
    var color: Color = .line
    var body: some View {
        Rectangle().fill(color).frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}

/// Dark blurred material, forced dark, for floating panels and the stats popover.
struct DarkBlur: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = .withinWindow
        v.state = .active
        v.appearance = NSAppearance(named: .darkAqua)
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) { v.material = material }
}

extension View {
    /// Floating panel over the viewer: dark blur under a very dark veil, so white text reads on a
    /// white photo too; corners 12, 1 pt edge, soft deep shadow.
    func floatingPanel(cornerRadius: CGFloat = 12) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return background(
            ZStack {
                DarkBlur()
                Color(white: 0.08).opacity(0.68)
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.white.opacity(0.15), lineWidth: 1))
            .shadow(color: .black.opacity(0.5), radius: 20, y: 8)
        )
    }

    /// Capsule of the controls laid over the viewer (counter, zoom, tags): readable on black and on white.
    func viewerCapsule() -> some View {
        background(
            Capsule().fill(Color(white: 0.09).opacity(0.9))
                .overlay(Capsule().strokeBorder(Color.lineStrong, lineWidth: 1))
        )
    }

    /// Modal panel over the page (sheets): `page` fill.
    func modalPanel() -> some View {
        background(Color.page)
    }
}

// MARK: Buttons

/// Round symbol button (top bar 30 pt / 14 pt symbol; inline 26 pt).
struct IconButton: View {
    let symbol: String
    var size: CGFloat = 30
    var symbolSize: CGFloat = 14
    var active = false
    let label: String
    let action: () -> Void
    @State private var hover = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            IconFace(symbol: symbol, size: size, symbolSize: symbolSize, active: active, hover: hover, enabled: isEnabled)
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .onHover { h in withAnimation(Motion.hover) { hover = h } }
    }
}

/// The look of a round symbol button, shared with the menus in the top bar.
struct IconFace: View {
    let symbol: String
    var size: CGFloat = 30
    var symbolSize: CGFloat = 14
    var active = false
    var hover = false
    var enabled = true

    var body: some View {
        // On: light fill and dark symbol, like a primary button. Hover: only a faint veil. The two never look alike.
        let on = enabled && active
        let fill: Double = on ? (hover ? 0.96 : 0.86) : (enabled && hover ? 0.10 : 0)
        Image(systemName: symbol)
            .font(.system(size: symbolSize, weight: .medium))
            .foregroundStyle(!enabled ? Color.white.opacity(0.22) : on ? Color.black.opacity(0.88) : (hover ? Color.strong : Color.soft))
            .frame(width: size, height: size)
            .background(Circle().fill(Color.white.opacity(fill)))
            .contentShape(Circle())
    }
}

/// Round symbol button that opens a menu (filter, memory cards).
struct IconMenu<Content: View>: View {
    let symbol: String
    var active = false
    let label: String
    @ViewBuilder var content: Content
    @State private var hover = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Menu { content } label: {
            IconFace(symbol: symbol, active: active, hover: hover, enabled: isEnabled)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(label)
        .accessibilityLabel(label)
        .onHover { h in withAnimation(Motion.hover) { hover = h } }
    }
}

enum MatteButtonKind { case primary, secondary, text }

/// Primary (light fill, dark text), secondary (raised, 1 pt edge) and text buttons. All `.plain`,
/// hover animated in 0.12 s; never system blue.
struct MatteButtonStyle: ButtonStyle {
    var kind: MatteButtonKind = .secondary

    func makeBody(configuration: Configuration) -> some View { Face(kind: kind, configuration: configuration) }

    private struct Face: View {
        let kind: MatteButtonKind
        let configuration: Configuration
        @State private var hover = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: kind == .text ? 6 : 7, style: .continuous)
            let pressed = configuration.isPressed
            Group {
                switch kind {
                case .primary:
                    configuration.label
                        .foregroundStyle(Color(hex: 0x121212).opacity(isEnabled ? 1 : 0.6))
                        .padding(.horizontal, 14).frame(height: 28)
                        .background(shape.fill(isEnabled ? (hover || pressed ? Color.white : Color.strong) : Color.strong.opacity(0.35)))
                case .secondary:
                    configuration.label
                        .foregroundStyle(isEnabled ? Color.strong : Color.quiet)
                        .padding(.horizontal, 12).frame(height: 28)
                        .background(shape.fill(isEnabled && (hover || pressed) ? Color.raisedHover : Color.raised))
                        .overlay(shape.strokeBorder(Color.line, lineWidth: 1))
                case .text:
                    configuration.label
                        .foregroundStyle(!isEnabled ? Color.quiet : hover ? Color.strong : Color.soft)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(shape.fill(Color.white.opacity(isEnabled && hover ? 0.07 : 0)))
                }
            }
            .font(.system(size: TypeScale.body, weight: .medium))
            .contentShape(shape)
            .onHover { h in withAnimation(Motion.hover) { hover = h } }
        }
    }
}

extension ButtonStyle where Self == MatteButtonStyle {
    static var primary: MatteButtonStyle { MatteButtonStyle(kind: .primary) }
    static var secondary: MatteButtonStyle { MatteButtonStyle(kind: .secondary) }
    static var textual: MatteButtonStyle { MatteButtonStyle(kind: .text) }
}

// MARK: Controls

/// Neutral switch: white and greys, never the accent colour.
struct MatteSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        let on = configuration.isOn
        Button {
            withAnimation(Motion.hover) { configuration.isOn.toggle() }
        } label: {
            ZStack(alignment: on ? .trailing : .leading) {
                Capsule()
                    .fill(on ? Color.white.opacity(0.62) : Color.well)
                    .overlay(Capsule().strokeBorder(Color.line, lineWidth: 1))
                Circle()
                    .fill(on ? Color(white: 0.10) : Color.soft)
                    .accessibilityHidden(true)
                    .frame(width: 12, height: 12)
                    .padding(3)
            }
            .frame(width: 30, height: 18)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityValue(on ? "On" : "Off")
        .accessibilityAddTraits(.isButton)
    }
}

/// Segmented control: `well` track with a 1 pt edge, the chosen segment `raised`.
struct MatteSegmented<T: Hashable>: View {
    @Binding var selection: T
    let options: [(T, String)]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { value, title in
                let on = value == selection
                Button { selection = value } label: {
                    Text(title)
                        .font(.system(size: TypeScale.body, weight: on ? .medium : .regular))
                        .foregroundStyle(on ? Color.strong : Color.soft)
                        .frame(maxWidth: .infinity).frame(height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(on ? Color.raised : .clear)
                                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(on ? Color.line : .clear, lineWidth: 1))
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.well))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.line, lineWidth: 1))
    }
}

/// Text field: `well` fill, corners 7, 1 pt edge that turns `lineStrong` with focus. Esc gives the
/// focus back; Return confirms.
struct MatteField: View {
    let placeholder: String
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(Color.quiet))
            .textFieldStyle(.plain)
            .font(.system(size: TypeScale.body))
            .foregroundStyle(Color.strong)
            .focused($focused)
            .padding(.horizontal, 8).frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.well))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(focused ? Color.lineStrong : Color.line, lineWidth: 1))
            .onExitCommand { focused = false }
            .onSubmit { focused = false }
    }
}

/// Pop-up choice in the matte style: the current value as a secondary-looking field, a native menu.
struct MattePopup<T: Hashable>: View {
    @Binding var selection: T
    let options: [(T, String)]
    @State private var hover = false

    var body: some View {
        Menu {
            ForEach(options, id: \.0) { value, title in
                Button { selection = value } label: {
                    if value == selection { Label(title, systemImage: "checkmark") } else { Text(title) }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(options.first { $0.0 == selection }?.1 ?? "")
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Color.soft)
            }
            .font(.system(size: TypeScale.body))
            .foregroundStyle(Color.strong)
            .padding(.horizontal, 10).frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hover ? Color.raisedHover : Color.raised))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.line, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { h in withAnimation(Motion.hover) { hover = h } }
    }
}

/// Batch progress: 3 pt, 10 % white track, `strong` fill.
struct MatteProgress: View {
    let value: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.10))
                Capsule().fill(Color.strong).frame(width: g.size.width * min(1, max(0, value)))
            }
        }
        .frame(height: 3)
    }
}

/// One spinner per zone: 12 pt, stroke 1.6, `soft`, one turn in 0.9 s (never the system one).
struct Spinner: View {
    var size: CGFloat = 12
    @State private var turning = false

    var body: some View {
        Circle()
            .trim(from: 0.15, to: 0.85)
            .stroke(Color.soft, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            .frame(width: size, height: size)
            .rotationEffect(.degrees(turning ? 360 : 0))
            .onAppear {
                guard !Motion.reduceMotion else { return }
                withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) { turning = true }
            }
    }
}
