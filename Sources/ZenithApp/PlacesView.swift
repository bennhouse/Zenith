import CoreLocation
import MapKit
import SwiftUI
import ZenithCore

@MainActor
final class PlacesModel: NSObject, ObservableObject, MKLocalSearchCompleterDelegate, CLLocationManagerDelegate {
    static let shared = PlacesModel()
    @Published var query = "" { didSet { completer.queryFragment = query } }
    @Published var completions: [MKLocalSearchCompletion] = []
    @Published var focusSearch = false
    @Published var busy = false
    @Published var locating = false
    @Published var note: String?

    private let completer = MKLocalSearchCompleter()
    private let location = CLLocationManager()

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
        location.delegate = self
    }

    nonisolated func completerDidUpdateResults(_ c: MKLocalSearchCompleter) {
        let r = Array(c.results.prefix(8))
        Task { @MainActor in self.completions = r }
    }
    nonisolated func completer(_ c: MKLocalSearchCompleter, didFailWithError error: Error) {}

    func choose(_ c: MKLocalSearchCompletion) async {
        busy = true; defer { busy = false }
        let req = MKLocalSearch.Request(completion: c)
        guard let item = try? await MKLocalSearch(request: req).start().mapItems.first else { note = "Luogo non trovato"; return }
        let coord = item.placemark.coordinate
        query = ""
        completions = []
        await add(name: item.name ?? c.title, coordinate: coord)
    }

    func add(name: String, coordinate: CLLocationCoordinate2D) async {
        var p = Place(name: name, latitude: coordinate.latitude, longitude: coordinate.longitude)
        AppModel.shared.add(p)
        p = await enrich(p)
        AppModel.shared.update(p)
        AppModel.shared.refreshWeather(force: true)
    }

    /// Elevation, time zone, the town for ilMeteo and its comune.
    func enrich(_ place: Place) async -> Place {
        var p = place
        let loc = CLLocation(latitude: p.latitude, longitude: p.longitude)
        if let pm = try? await CLGeocoder().reverseGeocodeLocation(loc, preferredLocale: Locale(identifier: "it_IT")).first {
            if let tz = pm.timeZone { p.timeZone = tz.identifier }
            p.locality = pm.locality ?? pm.subAdministrativeArea ?? p.name
            if pm.isoCountryCode == "IT", let town = pm.locality {
                let province = pm.subAdministrativeArea.flatMap(Self.provinceCode)
                if let s = try? await ILMeteo.suggest(town), let c = ILMeteo.choose(s, name: town, province: province) { p.comune = c }
            }
        }
        if let e = await OpenMeteo.elevation(latitude: p.latitude, longitude: p.longitude) { p.elevation = max(0, e) }
        return p
    }

    func moveSelected(to c: CLLocationCoordinate2D) async {
        guard var p = AppModel.shared.place else { return }
        p.latitude = c.latitude; p.longitude = c.longitude
        p.comune = nil
        AppModel.shared.update(p)
        p = await enrich(p)
        AppModel.shared.update(p)
        AppModel.shared.refreshWeather(force: true)
    }

    func locate() {
        locating = true
        note = nil
        location.requestWhenInUseAuthorization()
        location.requestLocation()
    }

    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations l: [CLLocation]) {
        guard let c = l.last?.coordinate else { return }
        Task { @MainActor in
            locating = false
            await add(name: "Posizione attuale", coordinate: c)
            if var p = AppModel.shared.place, p.name == "Posizione attuale", let loc = p.locality { p.name = loc; AppModel.shared.update(p) }
        }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in locating = false; note = "Posizione non disponibile (consenti l'accesso in Impostazioni di Sistema › Privacy › Localizzazione)." }
    }

    /// "Provincia di Cuneo" -> "CN" for the most common names; nil when unknown.
    static func provinceCode(_ s: String) -> String? {
        let name = s.replacingOccurrences(of: "Provincia di ", with: "").replacingOccurrences(of: "Città Metropolitana di ", with: "")
        return provinces[name]
    }

    static let provinces: [String: String] = [
        "Agrigento": "AG", "Alessandria": "AL", "Ancona": "AN", "Aosta": "AO", "Valle d'Aosta": "AO", "Arezzo": "AR", "Ascoli Piceno": "AP", "Asti": "AT",
        "Avellino": "AV", "Bari": "BA", "Barletta-Andria-Trani": "BT", "Belluno": "BL", "Benevento": "BN", "Bergamo": "BG", "Biella": "BI",
        "Bologna": "BO", "Bolzano": "BZ", "Alto Adige": "BZ", "Brescia": "BS", "Brindisi": "BR", "Cagliari": "CA", "Caltanissetta": "CL",
        "Campobasso": "CB", "Caserta": "CE", "Catania": "CT", "Catanzaro": "CZ", "Chieti": "CH", "Como": "CO", "Cosenza": "CS", "Cremona": "CR",
        "Crotone": "KR", "Cuneo": "CN", "Enna": "EN", "Fermo": "FM", "Ferrara": "FE", "Firenze": "FI", "Foggia": "FG", "Forlì-Cesena": "FC",
        "Frosinone": "FR", "Genova": "GE", "Gorizia": "GO", "Grosseto": "GR", "Imperia": "IM", "Isernia": "IS", "L'Aquila": "AQ", "La Spezia": "SP",
        "Latina": "LT", "Lecce": "LE", "Lecco": "LC", "Livorno": "LI", "Lodi": "LO", "Lucca": "LU", "Macerata": "MC", "Mantova": "MN",
        "Massa-Carrara": "MS", "Matera": "MT", "Messina": "ME", "Milano": "MI", "Modena": "MO", "Monza e Brianza": "MB", "Napoli": "NA",
        "Novara": "NO", "Nuoro": "NU", "Oristano": "OR", "Padova": "PD", "Palermo": "PA", "Parma": "PR", "Pavia": "PV", "Perugia": "PG",
        "Pesaro e Urbino": "PU", "Pescara": "PE", "Piacenza": "PC", "Pisa": "PI", "Pistoia": "PT", "Pordenone": "PN", "Potenza": "PZ",
        "Prato": "PO", "Ragusa": "RG", "Ravenna": "RA", "Reggio Calabria": "RC", "Reggio Emilia": "RE", "Rieti": "RI", "Rimini": "RN",
        "Roma": "RM", "Rovigo": "RO", "Salerno": "SA", "Sassari": "SS", "Savona": "SV", "Siena": "SI", "Siracusa": "SR", "Sondrio": "SO",
        "Sud Sardegna": "SU", "Taranto": "TA", "Teramo": "TE", "Terni": "TR", "Torino": "TO", "Trapani": "TP", "Trento": "TN", "Trentino": "TN",
        "Treviso": "TV", "Trieste": "TS", "Udine": "UD", "Varese": "VA", "Venezia": "VE", "Verbano-Cusio-Ossola": "VB", "Vercelli": "VC",
        "Verona": "VR", "Vibo Valentia": "VV", "Vicenza": "VI", "Viterbo": "VT",
    ]
}

/// Luoghi: the places to plan for.
struct PlacesView: View {
    @ObservedObject private var model = AppModel.shared
    @ObservedObject private var pm = PlacesModel.shared
    @FocusState private var searching: Bool

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                searchField.padding(12)
                if !pm.completions.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(pm.completions, id: \.self) { c in
                            HoverRow(action: { Task { await pm.choose(c) } }) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(c.title).font(.system(size: TypeScale.body, weight: .medium)).foregroundStyle(Color.strong).lineLimit(1)
                                    if !c.subtitle.isEmpty { Text(c.subtitle).font(.system(size: TypeScale.small)).foregroundStyle(Color.quiet).lineLimit(1) }
                                }
                                .padding(.horizontal, 14).padding(.vertical, 6)
                            }
                        }
                    }
                    Hairline().padding(.vertical, 6)
                }
                HStack(spacing: 8) {
                    Button { pm.locate() } label: { Label("Posizione attuale", systemImage: "location") }.buttonStyle(.textual)
                    if pm.busy || pm.locating { Spinner() }
                }
                .padding(.horizontal, 12).padding(.bottom, 8)
                if let n = pm.note { Text(n).font(.system(size: TypeScale.small)).foregroundStyle(Color.caution).padding(.horizontal, 14).padding(.bottom, 8) }
                Hairline()
                GroupLabel(text: "Luoghi salvati", style: .sidebar).padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 6)
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(model.places) { p in
                            HoverRow(selected: p.id == model.place?.id, action: { model.select(p) }) {
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(p.name).font(.system(size: TypeScale.body, weight: .medium)).foregroundStyle(Color.strong).lineLimit(1)
                                        Text(p.comune ?? p.coordinateText).font(.system(size: TypeScale.small)).foregroundStyle(Color.quiet).lineLimit(1)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    if let b = p.sky {
                                        HStack(spacing: 5) {
                                            ZoneSwatch(zone: b.zone)
                                            Text(Fmt.sqm(b.sqm)).font(.system(size: TypeScale.small)).monospacedDigit().foregroundStyle(Color.soft)
                                                .frame(width: 32, alignment: .trailing)
                                        }
                                        .help("Cielo allo zenit: \(Fmt.sqm(b.sqm)) mag/″², zona \(b.zoneName) (\(b.verdict.lowercased()))")
                                    }
                                }
                                .padding(.horizontal, 14).padding(.vertical, 7)
                            }
                            .contextMenu { Button("Elimina", role: .destructive) { model.remove(p) } }
                        }
                    }
                }
                if model.places.isEmpty {
                    Text("Cerca un luogo qui sopra: una città, un rifugio, un passo di montagna.")
                        .font(.system(size: TypeScale.small)).foregroundStyle(Color.quiet).padding(14)
                }
            }
            .frame(width: 300)
            .background(Color.window)
            Rectangle().fill(Color.line).frame(width: 1)
            if let p = model.place {
                PlaceDetail(place: p).id(p.id)
            } else {
                EmptyNote(symbol: "mappin.and.ellipse", text: "Nessun luogo salvato.").background(Color.page)
            }
        }
        .onChange(of: pm.focusSearch) { if pm.focusSearch { searching = true; pm.focusSearch = false } }
        .onAppear { if pm.focusSearch || model.places.isEmpty { searching = true; pm.focusSearch = false } }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.quiet)
            TextField("", text: $pm.query, prompt: Text("Cerca un luogo").foregroundStyle(Color.quiet))
                .textFieldStyle(.plain).font(.system(size: TypeScale.body)).foregroundStyle(Color.strong)
                .focused($searching)
                .onSubmit { if let c = pm.completions.first { Task { await pm.choose(c) } } }
                .onExitCommand { pm.query = ""; searching = false }
        }
        .padding(.horizontal, 9).frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.well))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(searching ? Color.lineStrong : Color.line, lineWidth: 1))
    }
}

struct PlaceDetail: View {
    @ObservedObject private var model = AppModel.shared
    let place: Place
    @State private var name = ""
    @State private var notes = ""
    @State private var comuneQuery = ""
    @State private var comuneResults: [String] = []
    @AppStorage("zenith.mapOverlay") private var overlayRaw = ProcessInfo.processInfo.environment["ZENITH_TERRAINMAP"] != nil
        ? MapOverlayMode.terrain.rawValue
        : (ProcessInfo.processInfo.environment["ZENITH_LIGHTMAP"] != nil ? MapOverlayMode.light.rawValue : MapOverlayMode.none.rawValue)
    /// Isolated hover state so mouse movement never invalidates `PlaceDetail` or calls `PlaceMap.updateNSView`.
    @StateObject private var hoverState = MapHoverState()

    private var overlayMode: MapOverlayMode {
        get { MapOverlayMode(rawValue: overlayRaw) ?? .none }
        nonmutating set { overlayRaw = newValue.rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            PlaceMap(placeID: place.id, coordinate: place.coordinate, overlayMode: overlayMode, hoverState: hoverState,
                     onDoubleClick: { c in Task { await PlacesModel.shared.moveSelected(to: c) } })
            .frame(maxHeight: .infinity)
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 6) {
                    overlayButton(
                        mode: .light,
                        symbol: "moon.stars",
                        title: "Inquinamento luminoso",
                        help: "Mostra la luminosità artificiale del cielo allo zenit (Light Pollution Atlas 2025)"
                    )
                    overlayButton(
                        mode: .terrain,
                        symbol: "mountain.2",
                        title: "Esposizione e picchi",
                        help: "Mostra l'apertura dell'orizzonte a 360° dai rilievi: bianco infossato, giallo esposto, rosso picco"
                    )
                }
                // Below the map scale bar, which MapKit draws in the top left corner.
                .padding(.leading, 12).padding(.top, 44)
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 6) {
                    MapPointerReadout(overlayMode: overlayMode, hoverState: hoverState)
                    switch overlayMode {
                    case .light: LightLegend().transition(.opacity)
                    case .terrain: TerrainLegend().transition(.opacity)
                    case .none: EmptyView()
                    }
                }
                .animation(Motion.standard, value: overlayMode)
                // Above the Maps logo and legal link, which MapKit draws in the bottom left corner.
                .padding(.leading, 12).padding(.bottom, 38)
            }
            Hairline()
            HStack(alignment: .top, spacing: 36) {
                VStack(alignment: .leading, spacing: 12) {
                    GroupLabel(text: "Luogo")
                    MatteField(placeholder: "Nome", text: $name)
                        .onSubmit { save() }
                        .onChange(of: name) { save() }
                    VStack(spacing: 5) {
                        KV(label: "Coordinate", value: place.coordinateText)
                        KV(label: "Altitudine", value: "\(Int(place.elevation)) m", note: "Open-Meteo")
                        KV(label: "Fuso orario", value: place.timeZone)
                        if let b = place.sky {
                            FixedRow(label: "Cielo allo zenit", noteWidth: 110, valueWidth: 100) {
                                HStack(spacing: 5) { ZoneSwatch(zone: b.zone); Text("zona \(b.zoneName)") }
                            } value: { Text("\(Fmt.sqm(b.sqm)) mag/″²") }
                        }
                    }
                    MatteField(placeholder: "Note (accesso, parcheggio, inquinamento luminoso…)", text: $notes)
                        .onChange(of: notes) { save() }
                }
                .frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 12) {
                    GroupLabel(text: "Comune per ilMeteo")
                    HStack {
                        Text(place.comune ?? "non scelto").font(.system(size: TypeScale.body, weight: .medium))
                            .foregroundStyle(place.comune == nil ? Color.caution : Color.strong)
                        Spacer()
                        if let f = model.forecasts[place.id] {
                            Link(destination: f.pageURL) { HStack(spacing: 3) { Text("Apri"); Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold)) } }
                                .font(.system(size: TypeScale.small)).foregroundStyle(Color.soft)
                        }
                    }
                    HStack(spacing: 6) {
                        MatteField(placeholder: "Cerca un comune o una località", text: $comuneQuery)
                            .onSubmit { Task { comuneResults = (try? await ILMeteo.suggest(comuneQuery)) ?? [] } }
                        Button("Cerca") { Task { comuneResults = (try? await ILMeteo.suggest(comuneQuery)) ?? [] } }.buttonStyle(.secondary)
                    }
                    if !comuneResults.isEmpty {
                        ScrollView {
                            VStack(spacing: 0) {
                                ForEach(comuneResults.prefix(12), id: \.self) { r in
                                    HoverRow(selected: r == place.comune, action: {
                                        var p = place; p.comune = r; model.update(p); comuneResults = []
                                    }) {
                                        Text(r).font(.system(size: TypeScale.body)).foregroundStyle(Color.strong).padding(.horizontal, 8).padding(.vertical, 5)
                                    }
                                }
                            }
                        }
                        .frame(maxHeight: 120)
                    } else {
                        // The results take this line's place: the panel never grows, nothing above it moves.
                        Text("ilMeteo copre l'Italia. Il meteo nella pagina Pianifica viene da questo comune.")
                            .font(.system(size: TypeScale.small)).foregroundStyle(Color.quiet)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .padding(24)
            .frame(height: 280, alignment: .top)
            .clipped()
            .background(Color.page)
        }
        .onAppear {
            name = place.name; notes = place.notes
            comuneQuery = place.locality ?? place.name
        }
    }

    private func overlayButton(mode: MapOverlayMode, symbol: String, title: String, help: String) -> some View {
        let active = overlayMode == mode
        return Button {
            withAnimation(Motion.standard) {
                overlayMode = active ? .none : mode
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 11, weight: .medium)).frame(width: 14)
                Text(title).font(.system(size: TypeScale.small, weight: .medium))
            }
            .foregroundStyle(active ? Color.strong : Color.soft)
            .padding(.horizontal, 11).frame(height: 26)
            .background(Capsule().fill(active ? Color.white.opacity(0.16) : Color.clear))
            .viewerCapsule()
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func save() {
        guard var p = model.places.first(where: { $0.id == place.id }) else { return }
        let n = name.trimmingCharacters(in: .whitespaces)
        if !n.isEmpty { p.name = n }
        p.notes = notes
        if p != place { model.update(p) }
    }
}
