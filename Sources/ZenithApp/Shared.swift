import ZenithCore
import AppKit
import SwiftUI

// Shared pieces, copied from Darkroom.

/// Micro label over a group: 10 pt, spaced capitals, `quiet`.
/// A title, written as given (sentence case), in the interface's own font: no capitals, no letter spacing.
/// `.section` heads a block of the page or of the settings; `.sidebar` heads a group in a side list, as in Finder.
struct GroupLabel: View {
    enum Style { case section, sidebar }
    let text: String
    var style: Style = .section
    var body: some View {
        switch style {
        case .section:
            Text(text).font(.system(size: TypeScale.panel, weight: .semibold)).foregroundStyle(Color.strong)
        case .sidebar:
            Text(text).font(.system(size: TypeScale.small, weight: .semibold)).foregroundStyle(Color.quiet)
        }
    }
}

/// A number and what it is: the value large and monospaced, the label small under it.
struct Fact: View {
    let value: String
    let label: String
    var size: CGFloat = 17

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value)
                .font(.system(size: size, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Color.strong)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.system(size: TypeScale.small))
                .foregroundStyle(Color.quiet)
                .lineLimit(1)
        }
    }
}

/// Flat row with the 4 % hover fill (Studio Matte §2).
struct HoverRow<Content: View>: View {
    var selected = false
    let action: () -> Void
    @ViewBuilder var content: Content
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.white.opacity(selected ? 0.12 : hover ? 0.04 : 0))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(Motion.hover) { hover = h } }
    }
}

/// A technical value that copies itself with a click (Studio Matte §6).
struct CopyValue: View {
    let text: String
    var size: CGFloat = TypeScale.body
    @State private var copied = false
    @State private var hover = false

    var body: some View {
        Text(copied ? "Copiato" : text)
            .font(.system(size: size))
            .monospacedDigit()
            .foregroundStyle(copied ? Color.soft : Color.strong)
            .textSelection(.enabled)
            .padding(.horizontal, 4)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(hover ? 0.06 : 0)))
            .onTapGesture {
                copyToPasteboard(text)
                copied = true
                Task { try? await Task.sleep(for: .seconds(0.9)); copied = false }
            }
            .onHover { hover = $0 }
            .help("Clic per copiare")
    }
}

/// Empty state: an SF symbol or only text, `quiet`.
struct EmptyNote: View {
    var symbol: String?
    let text: String
    var body: some View {
        VStack(spacing: 10) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 22, weight: .light)).foregroundStyle(Color.quiet)
            }
            Text(text).font(.system(size: TypeScale.body)).foregroundStyle(Color.quiet).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Small capsule tag: `raised`, 1 pt edge.
struct Chip: View {
    let text: String
    var active = false
    var body: some View {
        Text(text)
            .font(.system(size: TypeScale.small, weight: .medium))
            .foregroundStyle(active ? Color.strong : Color.soft)
            .padding(.horizontal, 8)
            .frame(height: 20)
            .background(Capsule().fill(active ? Color.white.opacity(0.12) : Color.raised))
            .overlay(Capsule().strokeBorder(Color.line, lineWidth: 1))
    }
}


// MARK: Fixed columns

/// Widths of the readout's columns: values never move the text around them.
/// An azimuth in two fixed columns: the degrees aligned on the right, the compass point on the left,
/// so a list of them reads as a table ("105° ESE" over "132° SE").
struct AzNote: View {
    let az: Double
    var body: some View {
        HStack(spacing: 4) {
            Text("\(Int(az.rounded()) % 360)°").monospacedDigit().frame(width: 30, alignment: .trailing)
            Text(Compass.name(az)).frame(width: 26, alignment: .leading)
        }
        .font(.system(size: TypeScale.small)).foregroundStyle(Color.quiet)
    }
}

enum Col {
    static let value: CGFloat = 122
    static let alt: CGFloat = 52
    static let azNumber: CGFloat = 38
    static let compass: CGFloat = 32
}

/// A row with fixed columns: label (one line, cut if needed), note, value. Each row has its own widths, sized for
/// its longest value, so changing values never shift anything.
struct FixedRow<Note: View, Value: View>: View {
    let label: String
    var noteWidth: CGFloat = 0
    var valueWidth: CGFloat = Col.value
    @ViewBuilder var note: () -> Note
    @ViewBuilder var value: () -> Value

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label).foregroundStyle(Color.soft).lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            if noteWidth > 0 {
                note().font(.system(size: TypeScale.small)).foregroundStyle(Color.quiet).lineLimit(1)
                    .frame(width: noteWidth, alignment: .trailing)
            }
            value().foregroundStyle(Color.strong).monospacedDigit().lineLimit(1)
                .frame(width: valueWidth, alignment: .trailing)
        }
        .font(.system(size: TypeScale.body))
    }
}

extension FixedRow where Note == EmptyView {
    init(label: String, valueWidth: CGFloat = Col.value, @ViewBuilder value: @escaping () -> Value) {
        self.label = label; self.valueWidth = valueWidth; self.note = { EmptyView() }; self.value = value
    }
}

/// Altitude, azimuth and compass point in their own columns: "-62.7°  319° NO".
struct PositionValue: View {
    let alt: Double
    let az: Double
    var digits = 1
    var body: some View {
        HStack(spacing: 0) {
            Text(Fmt.deg(alt, digits: digits)).frame(width: Col.alt, alignment: .trailing)
            Text("\(Int(az.rounded()) % 360)°").frame(width: Col.azNumber, alignment: .trailing)
            Text(Compass.name(az)).frame(width: Col.compass, alignment: .trailing)
        }
    }
}

/// The dew warning: a fixed slot that holds a triangle only when condensation is likely; click for why.
struct DewWarning: View {
    let risk: Bool
    let temperature: Double
    let dewPoint: Double
    @State private var open = false
    var body: some View {
        Button { open = true } label: {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(Color.caution)
                .frame(width: 16, height: 14).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(risk ? 1 : 0)
        .allowsHitTesting(risk)
        .help("Condensa probabile")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Condensa probabile").font(.system(size: TypeScale.body, weight: .semibold)).foregroundStyle(Color.strong)
                Text(String(format: "L'aria è a %.0f° dal punto di rugiada (%.0f°C): sotto i 2° di scarto l'umidità si deposita sulle superfici fredde, e la lente si appanna.", temperature - dewPoint, dewPoint))
                    .foregroundStyle(Color.soft)
                Text("Monta una fascia anticondensa o un paraluce, e lascia l'obiettivo all'aperto prima di scattare.")
                    .foregroundStyle(Color.soft)
            }
            .font(.system(size: TypeScale.small))
            .frame(width: 260, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(14)
        }
    }
}
