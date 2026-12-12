import MapKit
import SwiftUI
import ZenithCore

/// Pianifica: the day and its night at the chosen place.
struct PlanView: View {
    @ObservedObject private var model = AppModel.shared

    var body: some View {
        if let p = model.place, let plan = model.dayPlan() {
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    header(p, plan)
                    NightStrip(plan: plan)
                    DayTimeline(plan: plan)
                    HStack(alignment: .top, spacing: 36) {
                        EventsList(plan: plan).frame(width: 300)
                        PhotoWindows(plan: plan).frame(maxWidth: .infinity)
                        MoonBlock(plan: plan).frame(width: 270)
                    }
                    HStack(alignment: .top, spacing: 36) {
                        Block(title: "Direzioni sulla mappa") { DirectionsMap(place: p, plan: plan).frame(height: 300) }
                            .frame(maxWidth: .infinity)
                        Block(title: "Sole e Luna nel cielo") {
                            DomeCompass(
                                tracks: [
                                    DomeTrack(id: "sun", samples: dayTrack(plan.sun, plan), color: .sunLine, bright: brightSun(plan)),
                                    DomeTrack(id: "moon", samples: plan.moon, color: .moonLine, dashed: true),
                                ],
                                markers: domeMarkers(plan),
                                rays: domeRays(plan))
                            .frame(width: 300, height: 300)
                        }
                        .frame(width: 300)
                    }
                    TonightBest()
                }
                .padding(.horizontal, 32).padding(.vertical, 26)
            }
            .background(Color.page)
            .onAppear { model.refreshWeather() }
        }
    }

    private func header(_ p: Place, _ plan: DayPlan) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(p.name).font(.system(size: TypeScale.title, weight: .semibold)).foregroundStyle(Color.strong)
            Text(p.coordinateText + (p.elevation > 0 ? "  ·  \(Int(p.elevation)) m" : ""))
                .font(.system(size: TypeScale.small)).monospacedDigit().foregroundStyle(Color.quiet)
            if let b = p.sky {
                HStack(spacing: 5) {
                    ZoneSwatch(zone: b.zone).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                    Text("Cielo \(Fmt.sqm(b.sqm)) mag/″² · zona \(b.zoneName) · \(b.verdict.lowercased())")
                        .font(.system(size: TypeScale.small)).monospacedDigit().foregroundStyle(Color.soft)
                }
                .help("Luminosità del cielo allo zenit dovuta alla luce artificiale (Light Pollution Atlas 2025, D. Lorenz). Non è la scala di Bortle.")
            }
            Spacer()
            if let r = plan.first(.sunrise), let s = plan.first(.sunset) {
                let len = s.date.timeIntervalSince(r.date)
                Text("Luce del giorno \(Fmt.duration(len))").font(.system(size: TypeScale.small)).foregroundStyle(Color.soft).monospacedDigit()
            }
        }
    }

    /// The Sun's path of the day (morning included) for the dome.
    private func dayTrack(_ s: [Sample], _ plan: DayPlan) -> [Sample] {
        guard let p = model.place else { return s }
        return Planner.samples(.sun, observer: p.observer, from: Planner.startOfDay(model.date, tz: p.tz), to: Planner.startOfDay(model.date, tz: p.tz).addingTimeInterval(86400), step: 600)
    }

    private func brightSun(_ plan: DayPlan) -> [ClosedRange<Date>] {
        // Golden hours, drawn strong.
        var out: [ClosedRange<Date>] = []
        let starts = plan.events.filter { $0.kind == .goldenStart }
        for s in starts {
            if let e = plan.events.first(where: { ($0.kind == .goldenEnd || $0.kind == .blueStart) && $0.date > s.date }) {
                out.append(s.date...e.date)
            }
        }
        return out
    }

    private func domeMarkers(_ plan: DayPlan) -> [DomeMarker] {
        var m: [DomeMarker] = []
        let tz = model.tz
        var seen: Set<SkyEvent.Kind> = []
        for e in plan.events {
            guard let az = e.azimuth else { continue }
            // The plan runs into the next morning: one sunrise, one sunset and one core rise are enough on the map.
            if [.sunrise, .sunset, .coreRise].contains(e.kind) {
                if seen.contains(e.kind) { continue }
                seen.insert(e.kind)
            }
            switch e.kind {
            case .sunrise, .sunset: m.append(DomeMarker(az: az, alt: 0, label: Fmt.time(e.date, tz), color: .sunLine))
            case .moonrise, .moonset: m.append(DomeMarker(az: az, alt: 0, label: Fmt.time(e.date, tz), color: .moonLine, filled: false))
            default: break
            }
        }
        return m
    }

    private func domeRays(_ plan: DayPlan) -> [(Double, Color)] {
        plan.events.compactMap { e in
            switch e.kind {
            case .sunrise, .sunset: return e.azimuth.map { ($0, Color.sunLine) }
            case .moonrise, .moonset: return e.azimuth.map { ($0, Color.moonLine) }
            default: return nil
            }
        }
    }
}

// MARK: Seven nights

struct NightStrip: View {
    @ObservedObject private var model = AppModel.shared
    let plan: DayPlan

    var body: some View {
        Block(title: "Notti", trailing: AnyView(weatherNote)) {
            let nights = model.nights()
            let keys = nights.map { Fmt.day($0.date, model.tz, "yyyy-MM-dd") }
            let chosen = Fmt.day(model.date, model.tz, "yyyy-MM-dd")
            let today = Fmt.day(Date(), model.tz, "yyyy-MM-dd")
            GeometryReader { g in
                let visible = max(1, Int((g.size.width - 2 * Self.arrowWidth) / NightCell.width))
                HStack(spacing: 0) {
                    stripArrow("chevron.left", -(visible - 1), keys, enabled: (lead.flatMap { keys.firstIndex(of: $0) } ?? 0) > 0)
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 0) {
                            ForEach(Array(zip(nights, keys)), id: \.1) { n, key in
                                NightCell(night: n, selected: key == chosen, today: key == today, weather: nightWeather(n)) { model.date = n.date }
                                    .frame(width: NightCell.width, height: NightCell.height, alignment: .top)
                                    .overlay(alignment: .trailing) { Rectangle().fill(Color.line).frame(width: 1) }
                            }
                        }
                        .scrollTargetLayout()
                    }
                    // Scrolling stops on a night's edge: never half a night at the start.
                    .scrollTargetBehavior(.viewAligned)
                    .scrollPosition(id: $lead, anchor: .leading)
                    stripArrow("chevron.right", visible - 1, keys, enabled: true)
                }
                .onAppear { lead = keys.firstIndex(of: chosen).map { keys[$0 < visible ? 0 : $0 - 1] } }
                .onChange(of: chosen) { _, k in
                    // Follow the chosen night only when it is out of sight.
                    guard let c = keys.firstIndex(of: k) else { return }
                    let l = lead.flatMap { keys.firstIndex(of: $0) } ?? 0
                    if c < l || c >= l + visible { withAnimation(Motion.hover) { lead = keys[max(0, c - 1)] } }
                }
            }
            .frame(height: NightCell.height)
            .overlay(Rectangle().strokeBorder(Color.line, lineWidth: 1))
        }
    }

    @State private var lead: String?
    static let arrowWidth: CGFloat = 26

    /// Scrolls the strip by a screenful; the chosen day stays as it is.
    private func stripArrow(_ symbol: String, _ step: Int, _ keys: [String], enabled: Bool) -> some View {
        Button {
            let l = lead.flatMap { keys.firstIndex(of: $0) } ?? 0
            withAnimation(.easeInOut(duration: 0.25)) { lead = keys[min(max(0, l + step), keys.count - 1)] }
        } label: {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(enabled ? Color.soft : Color.quiet.opacity(0.5))
                .frame(width: Self.arrowWidth).frame(maxHeight: .infinity)
                .overlay(alignment: symbol == "chevron.left" ? .trailing : .leading) { Rectangle().fill(Color.line).frame(width: 1) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(step < 0 ? "Notti precedenti" : "Notti successive")
    }

    private var weatherNote: some View {
        HStack(spacing: 8) {
            switch model.place.flatMap({ model.weatherState[$0.id] }) {
            case .loading?: Spinner(); Text("ilMeteo…").foregroundStyle(Color.quiet)
            case .failed(let m)?: Text(m).foregroundStyle(Color.caution)
            case .noComune?: Text("Scegli il comune di ilMeteo in Luoghi").foregroundStyle(Color.quiet)
            default:
                if let f = model.forecast {
                    Text("Meteo ilMeteo · \(f.place) · \(Fmt.time(f.fetched, model.tz))").foregroundStyle(Color.quiet)
                }
            }
            if let url = model.ilmeteoDayURL {
                Link(destination: url) {
                    HStack(spacing: 3) { Text("Apri ilMeteo"); Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold)) }
                }
                .foregroundStyle(Color.soft)
            }
        }
        .font(.system(size: TypeScale.small))
    }

    /// ilMeteo's hours inside the night's darkness (or its twilight when there is none).
    private func nightWeather(_ n: NightOutlook) -> [ILMeteoHour] {
        guard let f = model.forecast else { return [] }
        let a = n.darkStart ?? n.date.addingTimeInterval(8 * 3600)
        let b = n.darkEnd ?? n.date.addingTimeInterval(16 * 3600)
        return f.hours.filter { $0.date.addingTimeInterval(3600) > a && $0.date < b }
    }
}

struct NightCell: View {
    static let width: CGFloat = 176
    static let height: CGFloat = 160
    @ObservedObject private var model = AppModel.shared
    let night: NightOutlook
    let selected: Bool
    /// Tonight: marked with a line on top and the word "Oggi", whatever is selected.
    var today = false
    let weather: [ILMeteoHour]
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 6) {
                    Text(Fmt.day(night.date, model.tz, "EEE d").capitalizedFirst)
                        .font(.system(size: TypeScale.body, weight: .semibold)).foregroundStyle(selected ? Color.strong : Color.soft)
                    if today {
                        Text("Oggi").font(.system(size: TypeScale.micro, weight: .semibold)).foregroundStyle(Color.black.opacity(0.85))
                            .padding(.horizontal, 5).frame(height: 15)
                            .background(Capsule().fill(Color.strong.opacity(0.85)))
                    }
                }
                .frame(height: 17)
                HStack(spacing: 8) {
                    MoonGlyph(fraction: night.moon.fraction, waxing: night.moon.waxing, size: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(Fmt.percent(night.moon.fraction)).font(.system(size: TypeScale.small, weight: .medium)).monospacedDigit().foregroundStyle(Color.strong)
                        Text(night.moon.phaseName).font(.system(size: TypeScale.micro)).foregroundStyle(Color.quiet).lineLimit(1)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(Fmt.duration(night.moonlessDark)).font(.system(size: 15, weight: .semibold)).monospacedDigit().foregroundStyle(Color.strong)
                    Text("buio senza Luna").font(.system(size: TypeScale.micro)).foregroundStyle(Color.quiet)
                }
                weatherRow
                ScoreBar(value: score)
            }
            .padding(12)
            // The highlight covers the whole cell, edge to edge.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color.white.opacity(selected ? 0.08 : hover ? 0.035 : 0))
            .overlay(alignment: .top) { if today { Rectangle().fill(Color.strong.opacity(0.85)).frame(height: 2) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(Motion.hover) { hover = h } }
        .help(help)
    }

    @ViewBuilder private var weatherRow: some View {
        if let w = worst {
            HStack(spacing: 5) {
                Image(systemName: w.sky.symbol(night: true)).font(.system(size: 12)).foregroundStyle(Color.soft).frame(width: 18, height: 15)
                Text(w.sky.italian).font(.system(size: TypeScale.small)).foregroundStyle(Color.soft).lineLimit(1)
            }
        } else {
            Text("meteo n.d.").font(.system(size: TypeScale.small)).foregroundStyle(Color.quiet)
        }
    }

    /// The most frequent sky of the night (ties go to the worse).
    private var worst: ILMeteoHour? {
        guard !weather.isEmpty else { return nil }
        var count: [ILMeteoHour.Sky: Int] = [:]
        for h in weather { count[h.sky, default: 0] += 1 }
        let top = count.max { $0.value != $1.value ? $0.value < $1.value : $0.key.badness < $1.key.badness }!.key
        return weather.first { $0.sky == top }
    }

    /// 0...1: moonless darkness, discounted by ilMeteo's sky.
    private var score: Double {
        let dark = min(night.moonlessDark / (8 * 3600), 1)
        guard !weather.isEmpty else { return dark }
        let bad = weather.map(\.sky.badness).reduce(0, +) / Double(weather.count)
        return dark * (1 - bad)
    }

    private var help: String {
        var s = "Buio astronomico \(Fmt.duration(night.astroDark)), di cui senza Luna \(Fmt.duration(night.moonlessDark))"
        if let a = night.darkStart, let b = night.darkEnd { s += "\nNotte astronomica \(Fmt.time(a, model.tz)) - \(Fmt.time(b, model.tz))" }
        if !weather.isEmpty { s += "\nIndice: buio senza Luna × cielo previsto da ilMeteo" } else { s += "\nIndice: solo buio senza Luna (meteo non disponibile)" }
        return s
    }
}

struct ScoreBar: View {
    let value: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.08))
                Capsule().fill(value > 0.6 ? Color.positive : value > 0.3 ? Color.caution : Color.danger.opacity(0.8))
                    .frame(width: max(3, g.size.width * value))
            }
        }
        .frame(height: 3)
    }
}

// MARK: The day hour by hour

struct DayTimeline: View {
    @ObservedObject private var model = AppModel.shared
    let plan: DayPlan
    @State private var hover: Date?

    var body: some View {
        Block(title: "Da mezzogiorno a mezzogiorno") {
            HStack(alignment: .top, spacing: 24) {
                VStack(spacing: 6) {
                    AltitudeChart(sun: plan.sun, moon: plan.moon, target: model.state.mode == .night ? plan.core : [],
                                  targetColor: .coreLine, tz: model.tz, hover: $hover)
                        .frame(height: 220)
                        .clipShape(Rectangle())
                    ILMeteoRow(plan: plan, hover: $hover).frame(height: 34)
                    if model.state.openMeteo && !model.cloudHours.isEmpty {
                        CloudRows(plan: plan, hover: $hover).frame(height: 30)
                    }
                    legend
                }
                Readout(plan: plan, time: hover ?? defaultTime).frame(width: 230)
            }
        }
    }

    private var defaultTime: Date {
        let now = Date()
        return now >= plan.start && now <= plan.end ? now : plan.first(.astroDusk)?.date ?? plan.start.addingTimeInterval(9 * 3600)
    }

    private var legend: some View {
        HStack(spacing: 14) {
            ForEach(LightPhase.allCases.reversed(), id: \.self) { p in
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2).fill(p.color).frame(width: 10, height: 10)
                    Text(p.short)
                }
            }
            Spacer()
            HStack(spacing: 5) { Capsule().fill(Color.sunLine).frame(width: 14, height: 2); Text("Sole") }
            HStack(spacing: 5) { Capsule().fill(Color.moonLine).frame(width: 14, height: 2); Text("Luna") }
            Button { model.state.mode = model.state.mode == .night ? .day : .night } label: {
                HStack(spacing: 5) {
                    Capsule().fill(Color.coreLine.opacity(model.state.mode == .night ? 1 : 0.3)).frame(width: 14, height: 2)
                    Text("Nucleo Via Lattea").foregroundStyle(model.state.mode == .night ? Color.soft : Color.quiet)
                }
            }
            .buttonStyle(.plain)
            .help("Mostra o nascondi il nucleo della Via Lattea")
        }
        .font(.system(size: TypeScale.micro))
        .foregroundStyle(Color.soft)
        .padding(.top, 2)
    }
}

/// ilMeteo's hours under the chart: symbol and temperature, aligned with the time axis.
struct ILMeteoRow: View {
    @ObservedObject private var model = AppModel.shared
    let plan: DayPlan
    @Binding var hover: Date?

    var body: some View {
        GeometryReader { g in
            let span = plan.end.timeIntervalSince(plan.start)
            let hours = model.forecast?.hours.filter { $0.date >= plan.start.addingTimeInterval(-3599) && $0.date < plan.end } ?? []
            ZStack(alignment: .topLeading) {
                Rectangle().fill(Color.white.opacity(0.025))
                if hours.isEmpty {
                    Text(model.forecast == nil ? "Previsioni ilMeteo non disponibili" : "ilMeteo non copre questo giorno (7 giorni)")
                        .font(.system(size: TypeScale.small)).foregroundStyle(Color.quiet)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                ForEach(hours, id: \.date) { h in
                    let x0 = CGFloat(max(0, h.date.timeIntervalSince(plan.start)) / span) * g.size.width
                    let x1 = CGFloat(min(span, h.date.addingTimeInterval(3600).timeIntervalSince(plan.start)) / span) * g.size.width
                    let every = g.size.width / 24 > 30 ? 1 : 2
                    let hr = Calendar.current.component(.hour, from: h.date)
                    if hr % every == 0 {
                        VStack(spacing: 2) {
                            Image(systemName: h.sky.symbol(night: h.isNight)).font(.system(size: 11)).foregroundStyle(Color.soft)
                                .frame(width: 18, height: 13)
                            Text(h.temperature.map { "\(Int($0.rounded()))°" } ?? "").font(.system(size: 9)).monospacedDigit().foregroundStyle(Color.quiet)
                        }
                        .frame(width: max(x1 - x0, 1) * CGFloat(every))
                        .position(x: x0 + (x1 - x0) * CGFloat(every) / 2, y: g.size.height / 2)
                        .help("\(Fmt.time(h.date, model.tz)) · \(h.sky.italian)")
                    }
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let p): hover = plan.start.addingTimeInterval(Double(p.x / g.size.width) * span)
                case .ended: hover = nil
                }
            }
        }
    }
}

/// Open-Meteo's cloud layers, hour by hour (a second source, labelled as such).
struct CloudRows: View {
    @ObservedObject private var model = AppModel.shared
    let plan: DayPlan
    @Binding var hover: Date?

    var body: some View {
        GeometryReader { g in
            let span = plan.end.timeIntervalSince(plan.start)
            let hours = model.cloudHours.filter { $0.date >= plan.start.addingTimeInterval(-3599) && $0.date < plan.end }
            Canvas { ctx, sz in
                let rowH = sz.height / 3
                for h in hours {
                    let x0 = CGFloat(max(0, h.date.timeIntervalSince(plan.start)) / span) * sz.width
                    let x1 = CGFloat(min(span, h.date.addingTimeInterval(3600).timeIntervalSince(plan.start)) / span) * sz.width
                    for (i, v) in [h.high, h.mid, h.low].enumerated() {
                        let r = CGRect(x: x0, y: CGFloat(i) * rowH, width: max(x1 - x0 - 1, 0.5), height: rowH - 1)
                        ctx.fill(Path(r), with: .color(Color.white.opacity(0.04 + 0.5 * Double(v) / 100)))
                    }
                    if h.dewRisk {
                        ctx.fill(Path(ellipseIn: CGRect(x: (x0 + x1) / 2 - 1.5, y: sz.height - 3, width: 3, height: 3)), with: .color(Color.caution))
                    }
                }
            }
            .overlay(alignment: .leading) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("alte").frame(height: g.size.height / 3)
                    Text("medie").frame(height: g.size.height / 3)
                    Text("basse").frame(height: g.size.height / 3)
                }
                .font(.system(size: 8)).foregroundStyle(Color.quiet).padding(.leading, 3)
                .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let p): hover = plan.start.addingTimeInterval(Double(p.x / g.size.width) * span)
                case .ended: hover = nil
                }
            }
            .help("Nuvolosità per strati da Open-Meteo (modello, non ilMeteo). Punto giallo: rischio rugiada.")
        }
    }
}

/// What is happening at one moment of the timeline.
struct Readout: View {
    @ObservedObject private var model = AppModel.shared
    let plan: DayPlan
    let time: Date

    var body: some View {
        let s = sample(plan.sun, at: time), m = sample(plan.moon, at: time)
        let phase = LightPhase(sunAltitude: s?.pos.alt ?? 0)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(Fmt.time(time, model.tz)).font(.system(size: 26, weight: .semibold)).monospacedDigit().foregroundStyle(Color.strong)
                Spacer()
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2).fill(phase.color).frame(width: 9, height: 9)
                    Text(phase.italian).font(.system(size: TypeScale.small)).foregroundStyle(Color.soft)
                }
            }
            VStack(spacing: 5) {
                if let s { FixedRow(label: "Sole") { PositionValue(alt: s.pos.alt, az: s.pos.az) } }
                if let m {
                    FixedRow(label: "Luna") {
                        if m.pos.alt > Planner.moonHorizon { PositionValue(alt: m.pos.alt, az: m.pos.az) } else { Text("sotto l'orizzonte") }
                    }
                }
                if model.state.mode == .night, let c = sample(plan.core, at: time) {
                    FixedRow(label: "Nucleo") {
                        if c.pos.alt > 0 { PositionValue(alt: c.pos.alt, az: c.pos.az, digits: 0) } else { Text("sotto l'orizzonte") }
                    }
                }
            }
            if let h = model.ilmeteoHour(at: time) {
                Hairline()
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Image(systemName: h.sky.symbol(night: h.isNight)).foregroundStyle(Color.soft)
                            .frame(width: 20, height: 16)
                        Text(h.sky.italian).foregroundStyle(Color.strong).lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(h.temperature.map { String(format: "%.0f°C", $0) } ?? "").monospacedDigit().foregroundStyle(Color.strong)
                            .frame(width: 52, alignment: .trailing)
                    }
                    .font(.system(size: TypeScale.body))
                    FixedRow(label: "Vento", noteWidth: 62, valueWidth: 100) {
                        Text(h.gustKmh.map { "raffiche \($0)" } ?? "")
                    } value: {
                        HStack(spacing: 0) {
                            Text(h.windDirection).frame(width: 40, alignment: .trailing)
                            Text(h.windKmh.map { "\($0) km/h" } ?? "").frame(width: 60, alignment: .trailing)
                        }
                    }
                    if !h.precipitation.isEmpty && h.precipitation != "assenti" { FixedRow(label: "Precipitazioni") { Text(h.precipitation) } }
                    if let u = h.humidity { FixedRow(label: "Umidità") { Text("\(u)%") } }
                    if !h.visibility.isEmpty { FixedRow(label: "Visibilità") { Text(h.visibility) } }
                    Text("ilMeteo").font(.system(size: TypeScale.micro)).foregroundStyle(Color.quiet)
                }
            }
            if model.state.openMeteo, let c = model.cloudHour(at: time) {
                Hairline()
                VStack(alignment: .leading, spacing: 5) {
                    FixedRow(label: "Nubi basse/medie/alte", valueWidth: 88) { Text("\(c.low)/\(c.mid)/\(c.high)%") }
                    if let t = c.temperature, let d = c.dewPoint {
                        FixedRow(label: "Punto di rugiada", noteWidth: 58, valueWidth: 40) {
                            HStack(spacing: 4) {
                                DewWarning(risk: c.dewRisk, temperature: t, dewPoint: d)
                                Text(String(format: "Δ %.0f°", t - d)).frame(width: 38, alignment: .trailing)
                            }
                        } value: {
                            Text(String(format: "%.0f°C", d))
                        }
                    }
                    Text("Open-Meteo").font(.system(size: TypeScale.micro)).foregroundStyle(Color.quiet)
                }
            }
        }
    }
}

// MARK: Events

struct EventsList: View {
    @ObservedObject private var model = AppModel.shared
    let plan: DayPlan

    var body: some View {
        Block(title: "Eventi") {
            VStack(spacing: 0) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { i, e in
                    if i > 0, Fmt.day(e.date, model.tz, "yyyyMMdd") != Fmt.day(shown[i - 1].date, model.tz, "yyyyMMdd") {
                        // The plan runs into the next morning: say where the day changes.
                        Text(Fmt.day(e.date, model.tz, "EEEE d").capitalizedFirst)
                            .font(.system(size: TypeScale.small, weight: .semibold))
                            .foregroundStyle(Color.soft)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 10).padding(.bottom, 4)
                    }
                    eventRow(e)
                }
            }
        }
    }

    private func eventRow(_ e: SkyEvent) -> some View {
        HStack(spacing: 10) {
            Text(Fmt.time(e.date, model.tz)).font(.system(size: TypeScale.body, weight: .medium)).monospacedDigit()
                .foregroundStyle(Color.strong).frame(width: 44, alignment: .leading)
            Image(systemName: e.symbol).font(.system(size: 11)).foregroundStyle(tint(e.kind)).frame(width: 16)
            Text(e.title).font(.system(size: TypeScale.body)).foregroundStyle(Color.soft).lineLimit(1)
            Spacer(minLength: 4)
            if let az = e.azimuth, e.kind != .solarNoon {
                AzNote(az: az)
            }
        }
        .frame(height: 25)
    }

    private var shown: [SkyEvent] {
        let night = model.state.mode == .night
        return plan.events.filter { e in
            switch e.kind {
            case .coreRise, .coreSet: night
            case .civilDawn, .civilDusk: false
            default: true
            }
        }
    }

    private func tint(_ k: SkyEvent.Kind) -> Color {
        switch k {
        case .sunrise, .sunset, .solarNoon: .sunLine
        case .goldenStart, .goldenEnd: LightPhase.golden.color
        case .blueStart, .blueEnd: Color(red: 0.45, green: 0.6, blue: 0.9)
        case .moonrise, .moonset: .moonLine
        case .coreRise, .coreSet: .coreLine
        default: .soft
        }
    }
}

// MARK: Windows for photography

struct PhotoWindows: View {
    @ObservedObject private var model = AppModel.shared
    let plan: DayPlan

    var body: some View {
        Block(title: "Finestre per fotografare") {
            VStack(alignment: .leading, spacing: 14) {
                windowRow("Ora d'oro del mattino", from: morningGolden?.0, to: morningGolden?.1, color: LightPhase.golden.color)
                windowRow("Ora blu del mattino", from: morningBlue?.0, to: morningBlue?.1, color: LightPhase.blue.color)
                windowRow("Ora d'oro della sera", from: eveningGolden?.0, to: eveningGolden?.1, color: LightPhase.golden.color)
                windowRow("Ora blu della sera", from: eveningBlue?.0, to: eveningBlue?.1, color: LightPhase.blue.color)
                Hairline()
                windowRow("Notte astronomica", from: ev(.astroDusk), to: ev(.astroDusk).flatMap { d in plan.events.first { $0.kind == .astroDawn && $0.date > d }?.date }, color: LightPhase.night.color.opacity(1), lift: true)
                darkWindows
                coreWindow
            }
        }
    }

    private func ev(_ k: SkyEvent.Kind) -> Date? { plan.first(k)?.date }

    private var morningGolden: (Date, Date)? {
        guard let s = plan.events.first(where: { $0.kind == .goldenStart && isMorning($0.date) }),
              let e = plan.events.first(where: { $0.kind == .goldenEnd && $0.date > s.date }) else { return nil }
        return (s.date, e.date)
    }
    private var morningBlue: (Date, Date)? {
        guard let s = plan.events.first(where: { $0.kind == .blueStart && isMorning($0.date) }),
              let e = plan.events.first(where: { $0.kind == .goldenStart && $0.date > s.date }) else { return nil }
        return (s.date, e.date)
    }
    private var eveningGolden: (Date, Date)? {
        guard let s = plan.events.first(where: { $0.kind == .goldenStart && !isMorning($0.date) }),
              let e = plan.events.first(where: { $0.kind == .blueStart && $0.date > s.date }) else { return nil }
        return (s.date, e.date)
    }
    private var eveningBlue: (Date, Date)? {
        guard let s = plan.events.first(where: { $0.kind == .blueStart && !isMorning($0.date) }),
              let e = plan.events.first(where: { $0.kind == .blueEnd && $0.date > s.date }) else { return nil }
        return (s.date, e.date)
    }
    private func isMorning(_ d: Date) -> Bool { d < plan.start }

    private func windowRow(_ title: String, from: Date?, to: Date?, color: Color, lift: Bool = false) -> some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 4, height: 18)
                .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Color.white.opacity(lift ? 0.25 : 0), lineWidth: 1))
            Text(title).font(.system(size: TypeScale.body)).foregroundStyle(Color.soft)
            Spacer()
            if let from, let to {
                Text("\(Fmt.time(from, model.tz)) - \(Fmt.time(to, model.tz))").font(.system(size: TypeScale.body, weight: .medium)).monospacedDigit().foregroundStyle(Color.strong)
                Text(Fmt.duration(to.timeIntervalSince(from))).font(.system(size: TypeScale.small)).monospacedDigit().foregroundStyle(Color.quiet).frame(width: 64, alignment: .trailing)
            } else {
                Text("non c'è").font(.system(size: TypeScale.body)).foregroundStyle(Color.quiet)
            }
        }
    }

    @ViewBuilder private var darkWindows: some View {
        let starts = plan.all(.darkStart), ends = plan.all(.darkEnd)
        let pairs: [(Date, Date)] = starts.compactMap { s in ends.first { $0.date > s.date }.map { (s.date, $0.date) } }
        if pairs.isEmpty {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 2).fill(Color.moonLine.opacity(0.5)).frame(width: 4, height: 18)
                Text("Buio senza Luna").font(.system(size: TypeScale.body)).foregroundStyle(Color.soft)
                Spacer()
                Text(plan.first(.astroDusk) == nil ? "nessun buio astronomico" : "la Luna resta in cielo").font(.system(size: TypeScale.body)).foregroundStyle(Color.caution)
            }
        } else {
            ForEach(Array(pairs.enumerated()), id: \.offset) { _, p in
                windowRow("Buio senza Luna", from: p.0, to: p.1, color: Color.positive)
            }
        }
    }

    @ViewBuilder private var coreWindow: some View {
        // Core above 10° while the Sun is below -18°.
        let pairs = coreDark
        if pairs.isEmpty {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 2).fill(Color.coreLine).frame(width: 4, height: 18)
                Text("Nucleo della Via Lattea").font(.system(size: TypeScale.body)).foregroundStyle(Color.soft)
                Spacer()
                Text("non visibile di notte").font(.system(size: TypeScale.body)).foregroundStyle(Color.quiet)
            }
        } else {
            ForEach(Array(pairs.enumerated()), id: \.offset) { _, p in
                windowRow("Nucleo della Via Lattea", from: p.0, to: p.1, color: .coreLine)
            }
        }
    }

    private var coreDark: [(Date, Date)] {
        var out: [(Date, Date)] = []
        var open: Date?
        for c in plan.core {
            guard let s = sample(plan.sun, at: c.date) else { continue }
            let ok = c.pos.alt > 10 && s.pos.alt < -18
            if ok, open == nil { open = c.date }
            if !ok, let o = open { out.append((o, c.date)); open = nil }
        }
        if let o = open, let l = plan.core.last { out.append((o, l.date)) }
        return out.filter { $0.1.timeIntervalSince($0.0) >= 600 }
    }
}

// MARK: Moon

struct MoonBlock: View {
    @ObservedObject private var model = AppModel.shared
    let plan: DayPlan

    var body: some View {
        let m = plan.moonInfo
        Block(title: "Luna stanotte") {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 16) {
                    MoonGlyph(fraction: m.fraction, waxing: m.waxing, size: 64)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(m.phaseName).font(.system(size: TypeScale.panel, weight: .semibold)).foregroundStyle(Color.strong)
                        Text("Illuminata al \(Fmt.percent(m.fraction))").font(.system(size: TypeScale.small)).foregroundStyle(Color.soft).monospacedDigit()
                        Text(String(format: "%.1f giorni dalla Luna nuova", m.age)).font(.system(size: TypeScale.small)).foregroundStyle(Color.quiet).monospacedDigit()
                    }
                }
                VStack(spacing: 5) {
                    ForEach(moonEvents) { e in moonRow(e) }
                    KV(label: "In cielo nel buio", value: moonInDark)
                }
                Hairline()
                VStack(spacing: 5) {
                    ForEach(plan.phases.filter { $0.date > plan.start.addingTimeInterval(-86400) }.prefix(4)) { p in
                        HStack(spacing: 8) {
                            MoonGlyph(fraction: p.kind == .new ? 0 : p.kind == .full ? 1 : 0.5, waxing: p.kind != .lastQuarter, size: 14)
                            Text(p.title).font(.system(size: TypeScale.body)).foregroundStyle(Color.soft)
                            Spacer()
                            Text(Fmt.day(p.date, model.tz, "EEE d MMM HH:mm")).font(.system(size: TypeScale.small)).monospacedDigit().foregroundStyle(Color.strong)
                        }
                    }
                }
            }
        }
    }

    private var moonEvents: [SkyEvent] { plan.events.filter { $0.kind == .moonrise || $0.kind == .moonset } }

    private func moonRow(_ e: SkyEvent) -> some View {
        let when = Fmt.day(e.date, model.tz, "EEE") + " " + Fmt.time(e.date, model.tz)
        return KV(label: e.kind == .moonrise ? "Sorge" : "Tramonta", value: when, noteAz: e.azimuth, valueWidth: 76)
    }

    /// Share of the astronomical night with the Moon up.
    private var moonInDark: String {
        var dark = 0, up = 0
        for (s, m) in zip(plan.sun, plan.moon) where s.pos.alt < -18 {
            dark += 1
            if m.pos.alt > Planner.moonHorizon { up += 1 }
        }
        guard dark > 0 else { return "nessun buio" }
        if up == 0 { return "mai" }
        if up == dark { return "tutta la notte" }
        return Fmt.duration(Double(up) * Planner.step)
    }
}

// MARK: Map with azimuths

struct DirectionsMap: View {
    @ObservedObject private var model = AppModel.shared
    let place: Place
    let plan: DayPlan
    @State private var camera: MapCameraPosition = .automatic

    var body: some View {
        Map(position: $camera) {
            Annotation("", coordinate: place.coordinate) {
                Circle().fill(Color.strong).frame(width: 8, height: 8).overlay(Circle().strokeBorder(Color.black.opacity(0.6), lineWidth: 1))
            }
            ForEach(lines, id: \.0) { id, az, color, _ in
                MapPolyline(coordinates: [place.coordinate, destination(az, km: 6)])
                    .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: id.hasPrefix("moon") ? [5, 4] : []))
            }
            // Directions close together share one label, one line each, so the labels never pile up.
            ForEach(labelGroups) { g in
                Annotation("", coordinate: destination(g.az, km: 6.4)) {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(g.items.enumerated()), id: \.offset) { _, item in
                            Text(item.label).font(.system(size: 10, weight: .semibold)).foregroundStyle(item.color)
                        }
                    }
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.black.opacity(0.55)))
                }
            }
        }
        .mapStyle(.hybrid(elevation: .realistic))
        .mapControls { MapCompass(); MapScaleView() }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.line, lineWidth: 1))
        .onAppear { recenter() }
        .onChange(of: place.id) { recenter() }
    }

    private func recenter() {
        camera = .region(MKCoordinateRegion(center: place.coordinate, latitudinalMeters: 15000, longitudinalMeters: 15000))
    }

    private var lines: [(String, Double, Color, String)] {
        var out: [(String, Double, Color, String)] = []
        var seen: Set<SkyEvent.Kind> = []
        for e in plan.events {
            guard let az = e.azimuth else { continue }
            // The plan runs into the next morning: one sunrise, one sunset and one core rise are enough on the map.
            if [.sunrise, .sunset, .coreRise].contains(e.kind) {
                if seen.contains(e.kind) { continue }
                seen.insert(e.kind)
            }
            switch e.kind {
            case .sunrise: out.append(("sunrise", az, .sunLine, "Alba \(Fmt.time(e.date, model.tz))"))
            case .sunset: out.append(("sunset", az, .sunLine, "Tramonto \(Fmt.time(e.date, model.tz))"))
            case .moonrise: out.append(("moonrise\(e.date)", az, .moonLine, "Luna ↑ \(Fmt.time(e.date, model.tz))"))
            case .moonset: out.append(("moonset\(e.date)", az, .moonLine, "Luna ↓ \(Fmt.time(e.date, model.tz))"))
            case .coreRise where model.state.mode == .night: out.append(("core", az, .coreLine, "Nucleo \(Fmt.time(e.date, model.tz))"))
            default: break
            }
        }
        return out
    }

    /// Labels of directions less than 12° apart, merged (in time order) and placed at their mean azimuth.
    struct LabelGroup: Identifiable {
        var id: String
        var az: Double
        var items: [(color: Color, label: String)]
        var azs: [Double]
    }

    private var labelGroups: [LabelGroup] {
        var groups: [LabelGroup] = []
        for (id, az, color, label) in lines {
            if let i = groups.firstIndex(where: { g in g.azs.contains { abs(Self.angle(az, $0)) < 12 } }) {
                groups[i].items.append((color, label))
                groups[i].azs.append(az)
                let x = groups[i].azs.reduce(0) { $0 + sin($1 * deg) }, y = groups[i].azs.reduce(0) { $0 + cos($1 * deg) }
                groups[i].az = (atan2(x, y) / deg + 360).truncatingRemainder(dividingBy: 360)
            } else {
                groups.append(LabelGroup(id: id, az: az, items: [(color, label)], azs: [az]))
            }
        }
        return groups
    }

    private static func angle(_ a: Double, _ b: Double) -> Double {
        var d = (a - b).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 } else if d < -180 { d += 360 }
        return d
    }

    /// The point `km` away along an azimuth (spherical Earth is plenty here).
    private func destination(_ az: Double, km: Double) -> CLLocationCoordinate2D {
        let d = km / 6371, b = az * deg
        let la1 = place.latitude * deg, lo1 = place.longitude * deg
        let la2 = asin(sin(la1) * cos(d) + cos(la1) * sin(d) * cos(b))
        let lo2 = lo1 + atan2(sin(b) * sin(d) * cos(la1), cos(d) - sin(la1) * sin(la2))
        return CLLocationCoordinate2D(latitude: la2 / deg, longitude: lo2 / deg)
    }
}

// MARK: Best of tonight

struct TonightBest: View {
    @ObservedObject private var model = AppModel.shared
    @State private var list: [Recommendation] = []
    @State private var key = ""

    var body: some View {
        Block(title: "Da fotografare stanotte") {
            if list.isEmpty {
                Text("Nessun oggetto ben alto nel buio di questa notte.").font(.system(size: TypeScale.body)).foregroundStyle(Color.quiet)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 0)], alignment: .leading, spacing: 0) {
                    ForEach(list.prefix(12)) { r in
                        HoverRow(action: { model.show(r.target, in: .objects) }) {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(r.target.name).font(.system(size: TypeScale.body, weight: .medium)).foregroundStyle(Color.strong).lineLimit(1)
                                    Text(r.target.detail).font(.system(size: TypeScale.small)).foregroundStyle(Color.quiet).lineLimit(1)
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text("\(Fmt.time(r.bestTime, model.tz)) · \(Fmt.deg(r.bestAltitude))").font(.system(size: TypeScale.small, weight: .medium)).monospacedDigit().foregroundStyle(Color.strong)
                                    Text(Compass.name(r.bestAzimuth)).font(.system(size: TypeScale.small)).foregroundStyle(Color.quiet)
                                }
                            }
                            .padding(.horizontal, 10).padding(.vertical, 7)
                        }
                    }
                }
            }
        }
        .task(id: taskKey) { await compute() }
    }

    private var taskKey: String {
        guard let p = model.place else { return "" }
        return "\(p.id)-\(Fmt.day(model.date, p.tz, "yyyy-MM-dd"))"
    }

    private func compute() async {
        guard let p = model.place else { return }
        let c = model.catalog, o = p.observer, d = model.date, tz = p.tz
        let r = await Task.detached(priority: .userInitiated) {
            Recommender.tonight(catalog: c, observer: o, night: d, tz: tz, minAltitude: 30, limit: 12)
        }.value
        list = r
    }
}
