import AppKit
import SwiftUI
import ZenithCore

struct RootView: View {
    @ObservedObject private var model = AppModel.shared

    var body: some View {
        VStack(spacing: 0) {
            TopBar()
            Hairline()
            ZStack {
                if model.place == nil && model.section != .places {
                    EmptyNote(symbol: "mappin.and.ellipse", text: "Aggiungi un luogo per iniziare.")
                } else {
                    switch model.section {
                    case .plan: PlanView()
                    case .sky: SkyView()
                    case .objects: ObjectsView()
                    case .places: PlacesView()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.window)
        .ignoresSafeArea()
        .frame(minWidth: 1100, minHeight: 720)
        .background(WindowHook { WindowChrome.configure($0) })
    }
}

/// 40 pt bar: traffic lights, the four sections, the place and the day being planned.
struct TopBar: View {
    @ObservedObject private var model = AppModel.shared
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        ZStack {
            DragArea()
            HStack(spacing: 0) {
                Color.clear.frame(width: WindowChrome.lightsWidth, height: 1)
                HStack(spacing: 2) {
                    ForEach(Section.allCases) { s in
                        SectionTab(section: s, selected: model.section == s) {
                            withAnimation(Motion.standard) { model.section = s }
                        }
                    }
                }
                Spacer(minLength: 20)
                if model.place != nil {
                    placeMenu
                    dayControl.padding(.leading, 12)
                }
                IconButton(symbol: "gearshape", label: "Impostazioni") {
                    NSApp.activate()
                    openSettings()
                }
                .onReceive(NotificationCenter.default.publisher(for: .zenithOpenSettings)) { _ in NSApp.activate(); openSettings() }
                .padding(.leading, 6)
                .padding(.trailing, 10)
            }
        }
        .frame(height: WindowChrome.barHeight)
        .background(Color.window)
    }

    private var placeMenu: some View {
        Menu {
            ForEach(model.places) { p in
                Button { model.select(p) } label: {
                    if p.id == model.place?.id { Label(p.name, systemImage: "checkmark") } else { Text(p.name) }
                }
            }
            Divider()
            Button("Gestisci luoghi…") { model.section = .places }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "mappin").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.soft)
                Text(model.place?.name ?? "").lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Color.quiet)
            }
            .font(.system(size: TypeScale.body, weight: .medium))
            .foregroundStyle(Color.strong)
            .padding(.horizontal, 10).frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.raised))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.line, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("Luogo")
    }

    private var dayControl: some View {
        HStack(spacing: 2) {
            IconButton(symbol: "chevron.left", size: 26, symbolSize: 11, label: "Giorno precedente (⌘[)") { model.shiftDay(-1) }
            DayPicker()
            IconButton(symbol: "chevron.right", size: 26, symbolSize: 11, label: "Giorno successivo (⌘])") { model.shiftDay(1) }
            Button("Oggi") { model.today() }
                .buttonStyle(.textual)
                .disabled(model.isToday)
                .padding(.leading, 2)
        }
    }
}

/// The day, opening a calendar.
struct DayPicker: View {
    @ObservedObject private var model = AppModel.shared
    @State private var open = false
    @State private var hover = false

    var body: some View {
        Button { open.toggle() } label: {
            Text(Fmt.day(model.date, model.tz, "EEEE d MMMM").capitalizedFirst)
                .font(.system(size: TypeScale.body, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(Color.strong)
                .frame(minWidth: 150)
                .frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(hover ? 0.07 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .popover(isPresented: $open, arrowEdge: .bottom) {
            DatePicker("", selection: Binding(get: { model.date }, set: { model.date = $0 }), displayedComponents: .date)
                .datePickerStyle(.graphical)
                .labelsHidden()
                .environment(\.timeZone, model.tz)
                .padding(12)
                .preferredColorScheme(.dark)
        }
    }
}

struct SectionTab: View {
    let section: Section
    let selected: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Text(section.title)
                .font(.system(size: TypeScale.body, weight: .medium))
                .foregroundStyle(selected || hover ? Color.strong : Color.soft)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.white.opacity(selected ? 0.12 : hover ? 0.07 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(section.title) (⌘\(String(section.key.character)))")
        .onHover { h in withAnimation(Motion.hover) { hover = h } }
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// A titled block on the page: micro label, then content. No card.
struct Block<Content: View>: View {
    let title: String
    var trailing: AnyView? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                GroupLabel(text: title)
                Spacer()
                if let trailing { trailing }
            }
            content
        }
    }
}

/// A key/value line: label `quiet` on the left, value `strong` and monospaced on the right.
struct KV: View {
    let label: String
    let value: String
    var note: String? = nil
    /// An azimuth as the note, in columns (degrees, then the compass point) so rows line up.
    var noteAz: Double? = nil
    /// A fixed width for the value, so the notes of rows with shorter values line up.
    var valueWidth: CGFloat? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(Color.soft)
            Spacer(minLength: 8)
            if let note { Text(note).foregroundStyle(Color.quiet).font(.system(size: TypeScale.small)) }
            if let noteAz { AzNote(az: noteAz) }
            Text(value).foregroundStyle(Color.strong).monospacedDigit()
                .frame(width: valueWidth, alignment: .trailing)
        }
        .font(.system(size: TypeScale.body))
    }
}
