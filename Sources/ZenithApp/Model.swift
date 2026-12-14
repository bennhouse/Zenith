import AppKit
import CoreLocation
import MapKit
import SwiftUI
import ZenithCore

enum Section: String, CaseIterable, Identifiable {
    case plan, sky, objects, places
    var id: String { rawValue }
    var title: String {
        switch self {
        case .plan: "Pianifica"
        case .sky: "Cielo"
        case .objects: "Oggetti"
        case .places: "Luoghi"
        }
    }
    var key: KeyEquivalent {
        switch self {
        case .plan: "1"
        case .sky: "2"
        case .objects: "3"
        case .places: "4"
        }
    }
}

/// A shooting spot.
struct Place: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var latitude: Double
    var longitude: Double
    var elevation: Double = 0
    var timeZone: String = TimeZone.current.identifier
    /// ilMeteo's comune, "Sant'Anna di Valdieri (CN)"; nil until chosen.
    var comune: String?
    /// The town or locality for ilMeteo's search, from the map.
    var locality: String?
    var notes: String = ""

    var observer: Observer { Observer(latitude: latitude, longitude: longitude, elevation: elevation) }
    var tz: TimeZone { TimeZone(identifier: timeZone) ?? .current }
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
    /// Artificial sky brightness at zenith from the bundled atlas (nil outside Europe).
    var sky: SkyBrightness? { LightPollutionAtlas.shared.brightness(latitude: latitude, longitude: longitude) }
    var coordinateText: String {
        String(format: "%.4f° %@  %.4f° %@", abs(latitude), latitude >= 0 ? "N" : "S", abs(longitude), longitude >= 0 ? "E" : "O")
    }
}

enum DayMode: String, Codable { case day, night }

struct Persisted: Codable {
    var places: [Place] = []
    var selected: UUID?
    var minAltitude: Double = 20
    var mode: DayMode = .day
    var cameraName: String?
    var lensName: String?
    var focal: Double?
    var aperture: Double?
    var openMeteo = true
    var sky = SkyOptions()
}

// Tolerant decoding: a key that is missing (a setting added in a later version) or unreadable takes its
// default, so the rest of the file, the places above all, is never lost with it.
extension Place {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Place(name: "", latitude: 0, longitude: 0)
        self.init(id: (try? c.decode(UUID.self, forKey: .id)) ?? UUID(),
                  name: try c.decode(String.self, forKey: .name),
                  latitude: try c.decode(Double.self, forKey: .latitude),
                  longitude: try c.decode(Double.self, forKey: .longitude),
                  elevation: (try? c.decode(Double.self, forKey: .elevation)) ?? d.elevation,
                  timeZone: (try? c.decode(String.self, forKey: .timeZone)) ?? d.timeZone,
                  comune: try? c.decode(String.self, forKey: .comune),
                  locality: try? c.decode(String.self, forKey: .locality),
                  notes: (try? c.decode(String.self, forKey: .notes)) ?? d.notes)
    }
}

extension Persisted {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        // One unreadable place is skipped, not the whole list.
        struct Lenient: Decodable { let place: Place?; init(from d: Decoder) throws { place = try? Place(from: d) } }
        places = ((try? c.decode([Lenient].self, forKey: .places)) ?? []).compactMap(\.place)
        selected = try? c.decode(UUID.self, forKey: .selected)
        minAltitude = (try? c.decode(Double.self, forKey: .minAltitude)) ?? minAltitude
        mode = (try? c.decode(DayMode.self, forKey: .mode)) ?? mode
        cameraName = try? c.decode(String.self, forKey: .cameraName)
        lensName = try? c.decode(String.self, forKey: .lensName)
        focal = try? c.decode(Double.self, forKey: .focal)
        aperture = try? c.decode(Double.self, forKey: .aperture)
        openMeteo = (try? c.decode(Bool.self, forKey: .openMeteo)) ?? openMeteo
        sky = (try? c.decode(SkyOptions.self, forKey: .sky)) ?? sky
    }
}

extension SkyOptions {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        func v(_ k: CodingKeys, _ d: Bool) -> Bool { (try? c.decode(Bool.self, forKey: k)) ?? d }
        constellations = v(.constellations, constellations)
        constellationNames = v(.constellationNames, constellationNames)
        starNames = v(.starNames, starNames)
        deepSky = v(.deepSky, deepSky)
        milkyWay = v(.milkyWay, milkyWay)
        atmosphere = v(.atmosphere, atmosphere)
        grid = v(.grid, grid)
        equatorial = v(.equatorial, equatorial)
        frame = v(.frame, frame)
    }
}

struct SkyOptions: Codable, Equatable {
    var constellations = true
    var constellationNames = true
    var starNames = true
    var deepSky = true
    var milkyWay = true
    var atmosphere = true
    var grid = false
    var equatorial = false
    var frame = false
}

enum WeatherState: Equatable {
    case idle, loading, ready, failed(String), noComune
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published var section: Section = .plan
    @Published var date: Date = Date() { didSet { if oldValue != date { dateChanged(from: oldValue) } } }
    @Published var skyTime: Date = Date()
    /// Time multiplier in the sky view: 1 = live real time, 0 = paused, >1 or <0 = fast-forward / rewind.
    @Published var skyRate: Double = 1
    private var skyAnchorReal: Date = Date()
    private var skyAnchorSky: Date = Date()
    private var suppressDateSync = false
    @Published var target: Target?
    @Published var hoverTime: Date?
    @Published var state = Persisted() { didSet { scheduleSave() } }

    @Published var forecasts: [UUID: ILMeteoForecast] = [:]
    @Published var clouds: [UUID: [CloudHour]] = [:]
    @Published var weatherState: [UUID: WeatherState] = [:]

    @Published var cameras: [Camera] = []
    @Published var lenses: [Lens] = []

    /// Asks the sky view to look at a direction (az, alt) once.
    @Published var skyLook: (Double, Double)?
    @Published var skySelection: Target?

    let catalog: Catalog

    var places: [Place] { state.places }
    var place: Place? { state.places.first { $0.id == state.selected } ?? state.places.first }

    var dataFolder: URL {
        // ZENITH_STATE_DIR: development runs keep their own places and settings.
        if let d = ProcessInfo.processInfo.environment["ZENITH_STATE_DIR"] { return URL(fileURLWithPath: d) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Zenith")
    }

    /// ZENITH_FIXTURES=<folder>: no network; the forecast comes from saved ilMeteo pages (development).
    private var fixtures: String? { ProcessInfo.processInfo.environment["ZENITH_FIXTURES"] }

    private init() {
        guard let dir = Catalog.defaultDirectory(), let c = try? Catalog(directory: dir) else {
            fatalError("Sky catalogue missing from the app bundle")
        }
        catalog = c
        let file = dataFolder.appendingPathComponent("state.json")
        if let d = try? Data(contentsOf: file) {
            if let s = try? JSONDecoder().decode(Persisted.self, from: d) {
                state = s
            } else {
                // Not JSON at all (truncated, damaged): kept aside before anything is saved over it.
                let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd-HHmmss"
                try? FileManager.default.moveItem(at: file, to: dataFolder.appendingPathComponent("state.unreadable-\(f.string(from: Date())).json"))
            }
        }
        if state.places.isEmpty { section = .places }
        loadGear()
        refreshWeather()
    }

    // MARK: Persistence

    private var saveTask: Task<Void, Never>?
    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            self?.saveNow()
        }
    }

    func saveNow() {
        try? FileManager.default.createDirectory(at: dataFolder, withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? enc.encode(state) {
            let url = dataFolder.appendingPathComponent("state.json")
            try? d.write(to: url, options: .atomic)
        }
    }

    // MARK: Places

    func select(_ p: Place) {
        state.selected = p.id
        refreshWeather()
    }

    func add(_ p: Place) {
        state.places.append(p)
        state.selected = p.id
        refreshWeather()
    }

    func update(_ p: Place) {
        guard let i = state.places.firstIndex(where: { $0.id == p.id }) else { return }
        let comuneChanged = state.places[i].comune != p.comune
        state.places[i] = p
        if comuneChanged { forecasts[p.id] = nil; refreshWeather(force: true) }
    }

    func remove(_ p: Place) {
        state.places.removeAll { $0.id == p.id }
        if state.selected == p.id { state.selected = state.places.first?.id }
    }

    // MARK: Date & Sky clock

    static let skySpeeds: [Double] = [-3600, -600, -60, -10, -1, 1, 10, 60, 600, 3600]

    private func dateChanged(from old: Date) {
        guard !suppressDateSync else { return }
        // The sky keeps the clock time and moves to the new calendar day.
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: old), to: cal.startOfDay(for: date)).day ?? 0
        guard days != 0 else { return }
        if let shifted = cal.date(byAdding: .day, value: days, to: skyTime) {
            setSkyTime(shifted, syncDate: false)
        }
    }

    var tz: TimeZone { place?.tz ?? .current }

    func shiftDay(_ n: Int) {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        date = cal.date(byAdding: .day, value: n, to: date) ?? date
    }

    func today() {
        let now = Date()
        suppressDateSync = true
        date = now
        suppressDateSync = false
        skyAnchorReal = now
        skyAnchorSky = now
        skyTime = now
        skyRate = 1
    }

    var isToday: Bool {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        return cal.isDate(date, inSameDayAs: Date())
    }

    /// Sets the sky clock to `d`, re-anchoring live progression, and optionally keeps the planning day in sync.
    func setSkyTime(_ d: Date, syncDate: Bool = true) {
        skyAnchorReal = Date()
        skyAnchorSky = d
        skyTime = d
        if syncDate { syncPlanningDay(to: d) }
    }

    /// Jumps the sky clock to the exact current moment and resumes live 1× time.
    func skyNow() {
        let now = Date()
        skyAnchorReal = now
        skyAnchorSky = now
        skyRate = 1
        skyTime = now
        syncPlanningDay(to: now)
    }

    /// Changes the playback speed (0 = paused, 1 = live, ±10..±3600 = accelerated) without jumping the clock.
    func setSkyRate(_ rate: Double) {
        let now = Date()
        if skyRate != 0 {
            let current = skyAnchorSky.addingTimeInterval(now.timeIntervalSince(skyAnchorReal) * skyRate)
            skyAnchorSky = current
            skyTime = current
        } else {
            skyAnchorSky = skyTime
        }
        skyAnchorReal = now
        skyRate = rate
    }

    func toggleSkyPause() {
        setSkyRate(skyRate == 0 ? 1 : 0)
    }

    func skyFaster() {
        if skyRate == 0 { setSkyRate(10); return }
        if let next = Self.skySpeeds.first(where: { $0 > skyRate }) { setSkyRate(next) }
    }

    func skySlower() {
        if skyRate == 0 { setSkyRate(-10); return }
        if let prev = Self.skySpeeds.last(where: { $0 < skyRate }) { setSkyRate(prev) }
    }

    /// Advances `skyTime` from its wall-clock anchor when running.
    func advanceSkyClock(at now: Date = Date()) {
        guard skyRate != 0 else { return }
        let next = skyAnchorSky.addingTimeInterval(now.timeIntervalSince(skyAnchorReal) * skyRate)
        skyTime = next
        syncPlanningDay(to: next)
    }

    var isSkyLiveNow: Bool {
        skyRate == 1 && abs(skyTime.timeIntervalSinceNow) < 2.5
    }

    /// Keeps `date` aligned with the noon-to-noon night containing `t` without shifting `skyTime`.
    private func syncPlanningDay(to t: Date) {
        let mid = Planner.midday(t.addingTimeInterval(-12 * 3600), tz: tz)
        if Fmt.day(mid, tz, "yyyyMMdd") != Fmt.day(date, tz, "yyyyMMdd") {
            suppressDateSync = true
            date = mid
            suppressDateSync = false
        }
    }

    // MARK: Weather

    func refreshWeather(force: Bool = false) {
        guard let p = place else { return }
        if let dir = fixtures {
            var hours: [ILMeteoHour] = []
            for f in ["ilmeteo-oggi", "ilmeteo-domani", "ilmeteo-6"] {
                if let h = try? String(contentsOfFile: "\(dir)/\(f).html", encoding: .utf8) {
                    let new = ILMeteo.parse(h)
                    hours += new.filter { n in !hours.contains { $0.date == n.date } }
                }
            }
            forecasts[p.id] = ILMeteoForecast(place: p.comune ?? "Milano (MI)", pageURL: URL(string: "https://www.ilmeteo.it/meteo/milano")!, fetched: Date(), hours: hours.sorted { $0.date < $1.date })
            weatherState[p.id] = .ready
            return
        }
        if !force, let f = forecasts[p.id], Date().timeIntervalSince(f.fetched) < 45 * 60 { return }
        if weatherState[p.id] == .loading { return }
        let id = p.id
        if state.openMeteo {
            Task {
                if let c = try? await OpenMeteo.clouds(latitude: p.latitude, longitude: p.longitude) { self.clouds[id] = c }
            }
        }
        Task {
            var comune = p.comune
            if comune == nil, let loc = p.locality ?? Optional(p.name) {
                weatherState[id] = .loading
                if let s = try? await ILMeteo.suggest(loc), let c = ILMeteo.choose(s, name: loc, province: nil) {
                    comune = c
                    if let i = state.places.firstIndex(where: { $0.id == id }) { state.places[i].comune = c }
                }
            }
            guard let comune else { weatherState[id] = .noComune; return }
            weatherState[id] = .loading
            do {
                let page = try await ILMeteo.pageURL(for: comune)
                let f = try await ILMeteo.forecast(comune: comune, page: page)
                forecasts[id] = f
                weatherState[id] = .ready
            } catch {
                weatherState[id] = .failed("ilMeteo non risponde")
            }
        }
    }

    var forecast: ILMeteoForecast? { place.flatMap { forecasts[$0.id] } }
    var cloudHours: [CloudHour] { place.flatMap { clouds[$0.id] } ?? [] }

    func ilmeteoHour(at d: Date) -> ILMeteoHour? {
        forecast?.hours.first { d >= $0.date && d < $0.date.addingTimeInterval(3600) }
    }

    func cloudHour(at d: Date) -> CloudHour? {
        cloudHours.first { d >= $0.date && d < $0.date.addingTimeInterval(3600) }
    }

    /// The ilMeteo page for the selected day.
    var ilmeteoDayURL: URL? {
        guard let f = forecast else { return nil }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: Date()), to: cal.startOfDay(for: date)).day ?? 0
        guard days >= 0, days < ILMeteo.dayPaths.count else { return f.pageURL }
        return URL(string: f.pageURL.absoluteString + ILMeteo.dayPaths[days])
    }

    // MARK: Gear

    func loadGear() {
        // ZENITH_NOGEAR=1 (development, screenshots): Darkroom's library is not read; a generic full frame camera.
        let g = ProcessInfo.processInfo.environment["ZENITH_NOGEAR"] != nil ? (cameras: [], lenses: []) : DarkroomGear.load()
        cameras = g.cameras.isEmpty ? [.fullFrame] : g.cameras
        lenses = g.lenses
    }

    var camera: Camera { cameras.first { $0.name == state.cameraName } ?? cameras.first ?? .fullFrame }
    var lens: Lens? { lenses.first { $0.name == state.lensName } ?? lenses.min { $0.minFocal < $1.minFocal } }
    var focal: Double {
        let f = state.focal ?? lens?.minFocal ?? 24
        guard let l = lens else { return f }
        return min(max(f, l.minFocal), l.maxFocal)
    }
    var aperture: Double { max(state.aperture ?? lens?.maxAperture ?? 2.8, lens?.maxAperture ?? 0.95) }

    // MARK: Navigation

    func show(_ t: Target, in section: Section) {
        target = t
        self.section = section
    }

    /// Opens the sky at the target's best moment tonight.
    func showInSky(_ t: Target, at time: Date? = nil) {
        guard let p = place else { return }
        let when = time ?? NightVisibility(target: t, observer: p.observer, night: date, tz: p.tz, minAltitude: state.minAltitude).best?.date ?? skyTime
        setSkyTime(when, syncDate: true)
        let h = t.horizontal(SkyMoment(date: when, observer: p.observer))
        skyLook = (h.az, max(h.alt, 15))
        skySelection = t
        section = .sky
    }
}

func copyToPasteboard(_ s: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(s, forType: .string)
}

// MARK: Formatting

enum Fmt {
    static func time(_ d: Date, _ tz: TimeZone) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "it_IT"); f.timeZone = tz; f.dateFormat = "HH:mm"
        return f.string(from: d)
    }
    static func timeWithSeconds(_ d: Date, _ tz: TimeZone) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "it_IT"); f.timeZone = tz; f.dateFormat = "HH:mm:ss"
        return f.string(from: d)
    }
    /// "20:00" on the planned day, "sab 10:42" on another day (the plan runs from noon to noon).
    static func time(_ d: Date, _ tz: TimeZone, planned ref: Date) -> String {
        day(d, tz, "yyyyMMdd") == day(ref, tz, "yyyyMMdd") ? time(d, tz) : "\(day(d, tz, "EEE")) \(time(d, tz))"
    }

    static func day(_ d: Date, _ tz: TimeZone, _ format: String = "EEE d MMM") -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "it_IT"); f.timeZone = tz; f.dateFormat = format
        return f.string(from: d)
    }
    static func duration(_ s: TimeInterval) -> String {
        let m = Int((s / 60).rounded())
        if m < 60 { return "\(m) min" }
        return m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) min"
    }
    static func deg(_ v: Double, digits: Int = 0) -> String { String(format: "%.\(digits)f°", v) }
    static func az(_ v: Double) -> String { "\(Int(v.rounded()) % 360)° \(Compass.name(v))" }
    static func mag(_ v: Double?) -> String { v.map { String(format: "mag %.1f", $0) } ?? "" }
    static func percent(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }
    /// Sky brightness, mag/arcsec²: "21.28".
    static func sqm(_ v: Double) -> String { String(format: "%.2f", v) }
    static func seconds(_ s: Double) -> String { s >= 10 ? String(format: "%.0f s", s) : String(format: "%.1f s", s) }
}

// MARK: The day being planned

/// Everything about one day and its night at one place, computed once.
struct DayPlan {
    let key: String
    let start: Date
    let end: Date
    let sun: [Sample]
    let moon: [Sample]
    let core: [Sample]
    let events: [SkyEvent]
    let moonInfo: MoonInfo
    let phases: [MoonPhaseEvent]

    func first(_ k: SkyEvent.Kind) -> SkyEvent? { events.first { $0.kind == k } }
    func all(_ k: SkyEvent.Kind) -> [SkyEvent] { events.filter { $0.kind == k } }
}

extension AppModel {
    func dayPlan(for dayDate: Date? = nil) -> DayPlan? {
        guard let p = place else { return nil }
        let targetDate = dayDate ?? date
        let key = "\(p.latitude),\(p.longitude),\(p.elevation),\(p.timeZone),\(Fmt.day(targetDate, p.tz, "yyyy-MM-dd"))"
        if let c = DayPlanCache.shared.plan, c.key == key { return c }
        let tz = p.tz, o = p.observer
        let start = Planner.midday(targetDate, tz: tz)
        // Events from the morning of the day to the next morning.
        let morning = Planner.startOfDay(targetDate, tz: tz).addingTimeInterval(3 * 3600)
        let end = start.addingTimeInterval(86400)
        let plan = DayPlan(
            key: key, start: start, end: end,
            sun: Planner.samples(.sun, observer: o, from: start, to: end),
            moon: Planner.samples(.moon, observer: o, from: start, to: end),
            core: Planner.samples(.core, observer: o, from: start, to: end, step: 300),
            events: Planner.events(observer: o, from: morning, to: end.addingTimeInterval(1800), catalog: catalog),
            moonInfo: MoonInfo(jd: AstroTime.jd(start.addingTimeInterval(12 * 3600))),
            phases: Planner.moonPhases(after: start.addingTimeInterval(-3 * 86400), count: 6))
        DayPlanCache.shared.plan = plan
        return plan
    }

    /// The noon-to-noon DayPlan containing `skyTime` (so the scrubber always holds the current moment).
    func skyDayPlan() -> DayPlan? {
        dayPlan(for: Planner.midday(skyTime.addingTimeInterval(-12 * 3600), tz: tz))
    }
}

extension AppModel {
    /// The nights of the strip in Pianifica: a week back to two months ahead, always with the chosen day and a
    /// week around it. 0.5 ms a night; each night is computed once per place.
    func nights() -> [NightOutlook] {
        guard let p = place else { return [] }
        let tz = p.tz, o = p.observer
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        let today = Planner.midday(Date(), tz: tz), chosen = Planner.midday(date, tz: tz)
        // From tonight on: the past is not planned. A past day chosen in the top bar is still shown.
        let from = min(today, chosen)
        let to = max(cal.date(byAdding: .day, value: 60, to: today)!, cal.date(byAdding: .day, value: 7, to: chosen)!)
        let cache = DayPlanCache.shared
        let placeKey = "\(p.latitude),\(p.longitude),\(p.elevation),\(p.timeZone)"
        if cache.nightsPlace != placeKey { cache.nights = [:]; cache.nightsPlace = placeKey }
        var out: [NightOutlook] = []
        var d = from
        while d <= to {
            let k = Fmt.day(d, tz, "yyyy-MM-dd")
            if let n = cache.nights[k] { out.append(n) } else {
                let n = NightOutlook(date: Planner.midday(d, tz: tz), observer: o, tz: tz)
                cache.nights[k] = n; out.append(n)
            }
            d = cal.date(byAdding: .day, value: 1, to: d)!
        }
        return out
    }
}

@MainActor
final class DayPlanCache {
    var nights: [String: NightOutlook] = [:]
    var nightsPlace = ""
    static let shared = DayPlanCache()
    var plan: DayPlan?
}
