import SwiftUI
import ZenithCore

@MainActor
final class ObjectsModel: ObservableObject {
    static let shared = ObjectsModel()
    @Published var query = ""
    @Published var focusSearch = false
    @Published var tonight: [Recommendation] = []
    var tonightKey = ""
}

/// Oggetti: find anything in the sky and see where and when it will be.
struct ObjectsView: View {
    @ObservedObject private var model = AppModel.shared
    @ObservedObject private var om = ObjectsModel.shared
    @FocusState private var searching: Bool

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                searchField.padding(12)
                Hairline()
                ScrollView { list.padding(.vertical, 6) }
            }
            .frame(width: 300)
            .background(Color.window)
            Rectangle().fill(Color.line).frame(width: 1)
            Group {
                if let t = model.target, let p = model.place {
                    ObjectDetail(target: t, place: p, key: detailKey)
                } else {
                    EmptyNote(symbol: "sparkle.magnifyingglass", text: "Cerca un oggetto: Andromeda, M42, Giove, Vega, Orione…")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.page)
        }
        .onChange(of: om.focusSearch) { if om.focusSearch { searching = true; om.focusSearch = false } }
        .onAppear { if om.focusSearch { searching = true; om.focusSearch = false } }
        .task(id: tonightKey) { await loadTonight() }
    }

    private var detailKey: String {
        guard let t = model.target, let p = model.place else { return "" }
        return "\(t.id)-\(p.id)-\(Fmt.day(model.date, p.tz, "yyyyMMdd"))-\(model.state.minAltitude)"
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.quiet)
            TextField("", text: $om.query, prompt: Text("Cerca nel cielo").foregroundStyle(Color.quiet))
                .textFieldStyle(.plain).font(.system(size: TypeScale.body)).foregroundStyle(Color.strong)
                .focused($searching)
                .onSubmit { if let t = results.first { model.target = t } }
                .onExitCommand { om.query = ""; searching = false }
            if !om.query.isEmpty {
                Button { om.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Color.quiet) }.buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 9).frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.well))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(searching ? Color.lineStrong : Color.line, lineWidth: 1))
    }

    private var results: [Target] { model.catalog.search(om.query, limit: 60) }

    @ViewBuilder private var list: some View {
        if om.query.trimmingCharacters(in: .whitespaces).isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                GroupLabel(text: "Sistema solare", style: .sidebar).padding(.horizontal, 14).padding(.vertical, 8)
                ForEach(solarSystem) { row($0, trailing: nil) }
                GroupLabel(text: "Migliori stanotte", style: .sidebar).padding(.horizontal, 14).padding(.top, 16).padding(.bottom, 8)
                if om.tonight.isEmpty {
                    HStack { Spinner(); Text("Calcolo…").font(.system(size: TypeScale.small)).foregroundStyle(Color.quiet) }.padding(.horizontal, 14)
                }
                ForEach(om.tonight) { r in
                    row(r.target, trailing: "\(Fmt.time(r.bestTime, model.tz)) · \(Fmt.deg(r.bestAltitude))")
                }
            }
        } else if results.isEmpty {
            Text("Nessun risultato").font(.system(size: TypeScale.body)).foregroundStyle(Color.quiet).padding(14)
        } else {
            VStack(spacing: 0) { ForEach(results) { row($0, trailing: $0.mag.map { String(format: "%.1f", $0) }) } }
        }
    }

    private var solarSystem: [Target] {
        (["moon"] + Planet.allCases.map(\.rawValue) + ["gc"]).compactMap { model.catalog.target(id: $0) }
    }

    private func row(_ t: Target, trailing: String?) -> some View {
        HoverRow(selected: model.target == t, action: { model.target = t }) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(t.name).font(.system(size: TypeScale.body, weight: .medium)).foregroundStyle(Color.strong).lineLimit(1)
                    if !t.detail.isEmpty { Text(t.detail).font(.system(size: TypeScale.small)).foregroundStyle(Color.quiet).lineLimit(1) }
                }
                Spacer(minLength: 4)
                if let trailing { Text(trailing).font(.system(size: TypeScale.small)).monospacedDigit().foregroundStyle(Color.soft) }
            }
            .padding(.horizontal, 14).padding(.vertical, 6)
        }
    }

    private var tonightKey: String {
        guard let p = model.place else { return "" }
        return "\(p.id)-\(Fmt.day(model.date, p.tz, "yyyyMMdd"))"
    }

    private func loadTonight() async {
        guard let p = model.place, om.tonightKey != tonightKey else { return }
        om.tonight = []
        let c = model.catalog, o = p.observer, d = model.date, tz = p.tz
        let r = await Task.detached(priority: .userInitiated) {
            Recommender.tonight(catalog: c, observer: o, night: d, tz: tz, minAltitude: 30, limit: 30)
        }.value
        om.tonight = r
        om.tonightKey = tonightKey
    }
}

// MARK: One object

/// The page of one object. The next object is computed while the current one stays on screen; then the
/// page fades out, swaps and fades back in, so nothing on it moves or resizes during the change.
struct ObjectDetail: View {
    @ObservedObject private var model = AppModel.shared
    let target: Target
    let place: Place
    let key: String

    private struct Shown { let target: Target; let place: Place; let vis: NightVisibility; let key: String }
    @State private var shown: Shown?
    @State private var year: [YearNight] = []
    @State private var opaque = true
    @State private var slow = false

    var body: some View {
        ZStack {
            if let s = shown {
                ScrollView {
                    ObjectPage(target: s.target, place: s.place, v: s.vis, year: year)
                }
                .id(s.key)
                .opacity(opaque ? 1 : 0)
            } else if slow {
                HStack { Spinner(); Text("Calcolo…").foregroundStyle(Color.quiet) }.padding(40)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .task(id: key) { await load() }
    }

    private func load() async {
        let t = target, p = place, k = key, o = place.observer, d = model.date, tz = place.tz, minAlt = model.state.minAltitude
        slow = false
        let spinner = Task { @MainActor in
            // Most objects are ready in a moment: no spinner flashing in between.
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled, shown == nil { slow = true }
        }
        let v = await Task.detached(priority: .userInitiated) { NightVisibility(target: t, observer: o, night: d, tz: tz, minAltitude: minAlt) }.value
        spinner.cancel()
        guard !Task.isCancelled else { return }
        if shown != nil {
            withAnimation(.easeIn(duration: 0.09)) { opaque = false }
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled else { return }
        }
        var tr = Transaction(); tr.disablesAnimations = true
        withTransaction(tr) {
            shown = Shown(target: t, place: p, vis: v, key: k)
            year = []
        }
        withAnimation(.easeOut(duration: 0.2)) { opaque = true }
        if !t.isSolarSystem || t.kind == .galacticCenter {
            let start = Planner.startOfDay(d, tz: tz)
            let y = await Task.detached(priority: .utility) { YearPlanner.nights(t, observer: o, from: start, days: 365, tz: tz, minAltitude: minAlt) }.value
            guard !Task.isCancelled else { return }
            withTransaction(tr) { year = y }
        }
    }
}

private struct ObjectPage: View {
    @ObservedObject private var model = AppModel.shared
    let target: Target
    let place: Place
    let v: NightVisibility
    let year: [YearNight]
    @State private var hover: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            header(v)
            HStack(alignment: .top, spacing: 32) {
                Block(title: "Dove guardare") {
                    DomeCompass(tracks: [DomeTrack(id: "t", samples: v.samples, color: .targetLine, bright: v.visible)],
                                markers: markers(v), minAltitude: v.minAltitude,
                                cursor: hover.flatMap { sample(v.samples, at: $0) }.map { ($0.pos.az, $0.pos.alt, Color.targetLine) })
                        .frame(width: 320, height: 320)
                }
                .frame(width: 320)
                VStack(alignment: .leading, spacing: 22) {
                    timesBlock(v)
                    moonBlock(v)
                }
                .frame(maxWidth: .infinity)
            }
            Block(title: "Altezza nella notte") {
                VStack(alignment: .leading, spacing: 6) {
                    AltitudeChart(sun: v.sun, moon: v.moon, target: v.samples, minAltitude: v.minAltitude, tz: place.tz, hover: $hover, lowest: -20, callout: true)
                        .frame(height: 190)
                    HStack(spacing: 14) {
                        HStack(spacing: 5) { Capsule().fill(Color.targetLine).frame(width: 14, height: 2); Text(target.name) }
                        HStack(spacing: 5) { Capsule().fill(Color.moonLine).frame(width: 14, height: 2); Text("Luna") }
                        HStack(spacing: 5) { Capsule().fill(Color.sunLine).frame(width: 14, height: 2); Text("Sole") }
                        Text("tratteggio: altezza minima \(Int(v.minAltitude))°").foregroundStyle(Color.quiet)
                        Spacer()
                    }
                    .font(.system(size: TypeScale.small)).foregroundStyle(Color.soft)
                }
            }
            HStack(alignment: .top, spacing: 32) {
                ExposureBlock(target: target, v: v).frame(maxWidth: .infinity)
                WeatherAtBest(v: v).frame(maxWidth: .infinity)
            }
            if !target.isSolarSystem || target.kind == .galacticCenter {
                YearBlock(nights: year, target: target, tz: place.tz)
            }
        }
        .padding(.horizontal, 32).padding(.vertical, 26)
    }

    private func header(_ v: NightVisibility) -> some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(target.name).font(.system(size: 22, weight: .semibold)).foregroundStyle(Color.strong)
                Text([target.detail, target.mag.map { String(format: "magnitudine %.1f", $0) } ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: TypeScale.body)).foregroundStyle(Color.soft)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 6) {
                HStack(spacing: 6) {
                    Circle().fill(verdictColor(v.verdict)).frame(width: 8, height: 8)
                    Text(v.verdict.italian).font(.system(size: TypeScale.panel, weight: .semibold)).foregroundStyle(Color.strong)
                }
                Text("Notte di \(Fmt.day(model.date, place.tz, "EEEE d MMMM")) · \(place.name)").font(.system(size: TypeScale.small)).foregroundStyle(Color.quiet)
                HStack(spacing: 8) {
                    Button("Mostra nel cielo") { model.showInSky(target) }.buttonStyle(.secondary)
                }
            }
        }
    }

    private func verdictColor(_ v: NightVisibility.Verdict) -> Color {
        switch v {
        case .excellent: .positive
        case .good: .positive.opacity(0.7)
        case .low, .onlyTwilight: .caution
        case .neverDark, .belowHorizon: .danger
        }
    }

    private func markers(_ v: NightVisibility) -> [DomeMarker] {
        var m: [DomeMarker] = []
        let tz = place.tz
        if let r = v.rise { m.append(DomeMarker(az: r.1, alt: 0, label: "↑ \(Fmt.time(r.0, tz, planned: AppModel.shared.date))", color: .targetLine, filled: false)) }
        if let s = v.set { m.append(DomeMarker(az: s.1, alt: 0, label: "↓ \(Fmt.time(s.0, tz, planned: AppModel.shared.date))", color: .targetLine, filled: false)) }
        if let b = v.best { m.append(DomeMarker(az: b.pos.az, alt: b.pos.alt, label: Fmt.time(b.date, tz), color: .strong)) }
        for p in v.visible {
            if let a = sample(v.samples, at: p.lowerBound) { m.append(DomeMarker(az: a.pos.az, alt: a.pos.alt, label: Fmt.time(p.lowerBound, tz), color: .targetLine)) }
            if let b = sample(v.samples, at: p.upperBound) { m.append(DomeMarker(az: b.pos.az, alt: b.pos.alt, label: Fmt.time(p.upperBound, tz), color: .targetLine)) }
        }
        return m
    }

    private func timesBlock(_ v: NightVisibility) -> some View {
        let tz = place.tz
        return Block(title: "Quando") {
            VStack(spacing: 6) {
                if let r = v.rise { KV(label: "Sorge", value: Fmt.time(r.0, tz, planned: AppModel.shared.date), noteAz: r.1, valueWidth: 76) }
                if let c = v.culmination { KV(label: "Culmina", value: Fmt.time(c.date, tz, planned: AppModel.shared.date), note: Fmt.deg(c.pos.alt), noteAz: c.pos.az, valueWidth: 76) }
                if let s = v.set { KV(label: "Tramonta", value: Fmt.time(s.0, tz, planned: AppModel.shared.date), noteAz: s.1, valueWidth: 76) }
                if v.rise == nil && v.set == nil {
                    KV(label: "Orizzonte", value: (v.culmination?.pos.alt ?? 0) > 0 ? "sempre sopra (circumpolare)" : "sempre sotto")
                }
                Hairline().padding(.vertical, 4)
                if let b = v.best { KV(label: "Momento migliore", value: Fmt.time(b.date, tz), note: Fmt.deg(b.pos.alt), noteAz: b.pos.az, valueWidth: 76) }
                if v.visible.isEmpty {
                    KV(label: "Visibile nel buio", value: "no", note: "sopra \(Int(v.minAltitude))° con il Sole sotto \(Int(v.darkThreshold))°")
                } else {
                    ForEach(Array(v.visible.enumerated()), id: \.offset) { _, p in
                        KV(label: "Visibile nel buio", value: "\(Fmt.time(p.lowerBound, tz)) - \(Fmt.time(p.upperBound, tz))", note: Fmt.duration(p.upperBound.timeIntervalSince(p.lowerBound)))
                    }
                    KV(label: "di cui senza Luna", value: Fmt.duration(v.visibleWithoutMoon))
                }
            }
        }
    }

    private func moonBlock(_ v: NightVisibility) -> some View {
        Block(title: "La Luna") {
            HStack(alignment: .top, spacing: 14) {
                if let m = v.moonAtBest {
                    MoonGlyph(fraction: m.fraction, waxing: m.waxing, size: 40)
                    VStack(spacing: 6) {
                        KV(label: m.phaseName, value: Fmt.percent(m.fraction))
                        if let sep = v.moonSeparation, let b = v.best {
                            let up = (sample(v.moon, at: b.date)?.pos.alt ?? -90) > Planner.moonHorizon
                            KV(label: "Distanza dall'oggetto", value: Fmt.deg(sep), note: up ? "Luna alta al momento migliore" : "Luna sotto l'orizzonte")
                            Text(moonAdvice(sep: sep, up: up, fraction: m.fraction))
                                .font(.system(size: TypeScale.small)).foregroundStyle(Color.quiet).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                } else {
                    Text("Non si vede di notte.").font(.system(size: TypeScale.body)).foregroundStyle(Color.quiet)
                }
            }
        }
    }

    private func moonAdvice(sep: Double, up: Bool, fraction: Double) -> String {
        if case .moon = target.kind { return "" }
        if !up || fraction < 0.1 { return "La Luna non disturba." }
        if sep < 25 && fraction > 0.4 { return "Luna luminosa e vicina: cielo chiaro intorno all'oggetto." }
        if fraction > 0.7 { return "Luna molto luminosa: meglio aspettare che tramonti o scegliere un'altra notte." }
        return "Luna presente ma lontana: disturbo moderato."
    }
}

// MARK: Exposure

struct ExposureBlock: View {
    @ObservedObject private var model = AppModel.shared
    let target: Target
    let v: NightVisibility

    var body: some View {
        let cam = model.camera
        let focal = model.focal, ap = model.aperture
        let dec = declination
        let npf = Exposure.npf(focal: focal, aperture: ap, pitch: cam.pixelPitch, declination: dec)
        let r500 = Exposure.rule500(focal: focal, crop: cam.crop)
        let fovW = Exposure.fov(cam.width, focal: focal), fovH = Exposure.fov(cam.height, focal: focal)
        Block(title: "Scatto") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    MattePopup(selection: Binding(get: { cam.name }, set: { model.state.cameraName = $0 }),
                               options: model.cameras.map { ($0.name, $0.name) })
                    if !model.lenses.isEmpty {
                        MattePopup(selection: Binding(get: { model.lens?.name ?? "" }, set: { model.state.lensName = $0; model.state.focal = nil; model.state.aperture = nil }),
                                   options: model.lenses.map { ($0.name, $0.name) })
                    }
                }
                if let l = model.lens, l.maxFocal > l.minFocal {
                    HStack {
                        Text("Focale").foregroundStyle(Color.soft)
                        Slider(value: Binding(get: { focal }, set: { model.state.focal = $0.rounded() }), in: l.minFocal...l.maxFocal)
                            .controlSize(.small)
                        Text("\(Int(focal)) mm").monospacedDigit().foregroundStyle(Color.strong).frame(width: 52, alignment: .trailing)
                    }
                    .font(.system(size: TypeScale.body))
                }
                VStack(spacing: 6) {
                    KV(label: "Regola NPF", value: Fmt.seconds(npf), note: "f/\(String(format: "%.1f", ap)) · dec \(Fmt.deg(dec))")
                    KV(label: "Regola del 500", value: Fmt.seconds(r500), note: "più permissiva")
                    KV(label: "Campo inquadrato", value: String(format: "%.1f° × %.1f°", fovW, fovH))
                    if let size = angularSize {
                        KV(label: "Dimensione dell'oggetto", value: size < 1 ? String(format: "%.0f′", size * 60) : String(format: "%.1f°", size),
                           note: String(format: "%.0f%% del lato corto", size / fovH * 100))
                    }
                }
                Text(model.lenses.isEmpty ? "Attrezzatura generica: aggiungi corpi e obiettivi in Darkroom per usare i tuoi." : "Corpi e obiettivi da Darkroom. Esposizione massima senza strisciate, su treppiede fisso.")
                    .font(.system(size: TypeScale.small)).foregroundStyle(Color.quiet)
            }
        }
    }

    private var declination: Double {
        let d = target.direction(jd: AstroTime.jd(v.best?.date ?? Date()))
        return asin(max(-1, min(1, d.z))) / deg
    }

    private var angularSize: Double? {
        switch target.kind {
        case .dso(let id): return model.catalog.dsos.first { $0.id == id }?.major.map { $0 / 60 }
        case .moon, .sun: return 0.52
        case .constellation(let abbr):
            guard let c = model.catalog.constellations.first(where: { $0.abbr == abbr }) else { return nil }
            var m = 0.0
            for (a, _) in c.segments { m = max(m, acos(max(-1, min(1, a.dot(c.center)))) / deg * 2) }
            return m
        case .galacticCenter: return 30
        default: return nil
        }
    }
}

/// ilMeteo at the best moment, if the forecast covers it.
struct WeatherAtBest: View {
    @ObservedObject private var model = AppModel.shared
    let v: NightVisibility

    var body: some View {
        Block(title: "Meteo al momento migliore") {
            if let b = v.best, let h = model.ilmeteoHour(at: b.date) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: h.sky.symbol(night: h.isNight)).font(.system(size: 18)).foregroundStyle(Color.soft)
                            .frame(width: 26, height: 22)
                        Text(h.sky.italian).font(.system(size: TypeScale.panel, weight: .semibold)).foregroundStyle(Color.strong).lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(h.temperature.map { String(format: "%.0f°C", $0) } ?? "").monospacedDigit().foregroundStyle(Color.strong)
                            .frame(width: 52, alignment: .trailing)
                    }
                    FixedRow(label: "Vento", noteWidth: 70, valueWidth: 100) {
                        Text(h.gustKmh.map { "raffiche \($0)" } ?? "")
                    } value: {
                        HStack(spacing: 0) {
                            Text(h.windDirection).frame(width: 40, alignment: .trailing)
                            Text(h.windKmh.map { "\($0) km/h" } ?? "").frame(width: 60, alignment: .trailing)
                        }
                    }
                    if let u = h.humidity { FixedRow(label: "Umidità", valueWidth: 92) { Text("\(u)%") } }
                    if model.state.openMeteo, let c = model.cloudHour(at: b.date) {
                        FixedRow(label: "Nubi basse/medie/alte", noteWidth: 70, valueWidth: 92) { Text("Open-Meteo") } value: { Text("\(c.low)/\(c.mid)/\(c.high)%") }
                        if let t = c.temperature, let d = c.dewPoint {
                            FixedRow(label: "Punto di rugiada", noteWidth: 70, valueWidth: 92) {
                                HStack(spacing: 4) {
                                    DewWarning(risk: c.dewRisk, temperature: t, dewPoint: d)
                                    Text(String(format: "Δ %.0f°", t - d)).frame(width: 38, alignment: .trailing)
                                }
                            } value: { Text(String(format: "%.0f°C", d)) }
                        }
                    }
                    if let url = model.ilmeteoDayURL {
                        Link(destination: url) { HStack(spacing: 3) { Text("Previsione completa su ilMeteo"); Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold)) } }
                            .font(.system(size: TypeScale.small)).foregroundStyle(Color.soft)
                    }
                }
            } else {
                Text(model.forecast == nil ? "Previsioni ilMeteo non disponibili." : "Fuori dai 7 giorni coperti da ilMeteo.")
                    .font(.system(size: TypeScale.body)).foregroundStyle(Color.quiet)
            }
        }
    }
}

// MARK: Year

struct YearBlock: View {
    let nights: [YearNight]
    let target: Target
    let tz: TimeZone
    @State private var hover: Int?

    var body: some View {
        Block(title: "Nei prossimi 12 mesi", trailing: AnyView(readout)) {
            if nights.isEmpty {
                HStack { Spinner(); Text("Calcolo dell'anno…").font(.system(size: TypeScale.small)).foregroundStyle(Color.quiet) }
            } else {
                GeometryReader { g in
                    let maxH = max(nights.map(\.darkHours).max() ?? 1, 1)
                    let w = g.size.width / CGFloat(nights.count)
                    Canvas { ctx, sz in
                        for (i, n) in nights.enumerated() {
                            let x = CGFloat(i) * w
                            let h1 = CGFloat(n.darkHours / maxH) * (sz.height - 18)
                            let h2 = CGFloat(n.moonlessHours / maxH) * (sz.height - 18)
                            ctx.fill(Path(CGRect(x: x, y: sz.height - 18 - h1, width: max(w - 0.3, 0.5), height: h1)), with: .color(Color.targetLine.opacity(0.3)))
                            ctx.fill(Path(CGRect(x: x, y: sz.height - 18 - h2, width: max(w - 0.3, 0.5), height: h2)), with: .color(Color.targetLine))
                        }
                        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
                        for (i, n) in nights.enumerated() where cal.component(.day, from: n.date) == 1 {
                            let x = CGFloat(i) * w
                            var p = Path(); p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: sz.height - 14))
                            ctx.stroke(p, with: .color(Color.white.opacity(0.08)), lineWidth: 1)
                            ctx.draw(Text(Fmt.day(n.date, tz, "MMM")).font(.system(size: 10)).foregroundStyle(Color.quiet), at: CGPoint(x: x + 3, y: sz.height - 6), anchor: .leading)
                        }
                        if let h = hover {
                            var p = Path(); p.move(to: CGPoint(x: CGFloat(h) * w + w / 2, y: 0)); p.addLine(to: CGPoint(x: CGFloat(h) * w + w / 2, y: sz.height - 18))
                            ctx.stroke(p, with: .color(Color.white.opacity(0.6)), lineWidth: 1)
                        }
                    }
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        if case .active(let p) = phase { hover = min(max(Int(p.x / w), 0), nights.count - 1) } else { hover = nil }
                    }
                    .onTapGesture { if let h = hover { AppModel.shared.date = nights[h].date } }
                }
                .frame(height: 120)
                Text("Ore per notte sopra l'altezza minima nel buio astronomico; pieno: senza Luna. Clic per pianificare quella notte.")
                    .font(.system(size: TypeScale.small)).foregroundStyle(Color.quiet)
            }
        }
    }

    @ViewBuilder private var readout: some View {
        if let h = hover, nights.indices.contains(h) {
            let n = nights[h]
            Text("\(Fmt.day(n.date, tz, "EEE d MMM yyyy")) · \(String(format: "%.1f h", n.darkHours)), senza Luna \(String(format: "%.1f h", n.moonlessHours))")
                .font(.system(size: TypeScale.small)).monospacedDigit().foregroundStyle(Color.strong)
        } else if let best = nights.max(by: { $0.moonlessHours < $1.moonlessHours }), best.moonlessHours > 0 {
            Text("Notte migliore: \(Fmt.day(best.date, tz, "d MMMM")) · \(String(format: "%.1f h", best.moonlessHours)) senza Luna")
                .font(.system(size: TypeScale.small)).monospacedDigit().foregroundStyle(Color.soft)
        }
    }
}
