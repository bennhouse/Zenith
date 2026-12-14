import MapKit
import AppKit
import SwiftUI
import ZenithCore

@main
struct ZenithApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ObservedObject private var model = AppModel.shared

    var body: some Scene {
        Window("Zenith", id: "main") {
            RootView()
                .scrollIndicators(.never)
                // Studio Matte: always dark, never the system blue, no focus ring.
                .preferredColorScheme(.dark)
                .tint(.white)
                .focusEffectDisabled()
        }
        .defaultSize(width: 1320, height: 880)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Nuovo luogo…") { model.section = .places; PlacesModel.shared.focusSearch = true }
                    .keyboardShortcut("n", modifiers: .command)
            }
            CommandMenu("Vai") {
                ForEach(Section.allCases) { s in
                    Button(s.title) { model.section = s }.keyboardShortcut(s.key, modifiers: .command)
                }
                Divider()
                Button("Cerca un oggetto") { model.section = .objects; ObjectsModel.shared.focusSearch = true }
                    .keyboardShortcut("f", modifiers: .command)
                Divider()
                Button("Giorno precedente") { model.shiftDay(-1) }.keyboardShortcut("[", modifiers: .command)
                Button("Giorno successivo") { model.shiftDay(1) }.keyboardShortcut("]", modifiers: .command)
                Button("Oggi") { model.today() }.keyboardShortcut("t", modifiers: .command)
                Divider()
                Button("Aggiorna meteo") { model.refreshWeather(force: true) }.keyboardShortcut("r", modifiers: .command)
            }
            CommandGroup(replacing: .help) {}
        }

        Settings {
            SettingsView()
                .preferredColorScheme(.dark)
                .tint(.white)
                .focusEffectDisabled()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            NSApp.appearance = NSAppearance(named: .darkAqua)
            Snapshots.startIfRequested()
            DevHooks.start()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { AppModel.shared.saveNow() }
    }
}

/// Development aid (with ZENITH_SNAPSHOT): ZENITH_SECTION=plan|sky|objects|places opens a section,
/// ZENITH_TARGET=<query> opens an object, ZENITH_DATE=yyyy-MM-dd sets the day, ZENITH_SKYTIME=HH:mm
/// the sky's clock, ZENITH_PLACE=<lat>,<lon>,<name> adds a place if there is none.
@MainActor
enum DevHooks {
    static func start() {
        let env = ProcessInfo.processInfo.environment
        if env["ZENITH_GROUNDTEST"] != nil { GroundTest.run() }
        // ZENITH_LPTILES=dir: writes the light pollution overlay for a few map tiles as PNG, then quits.
        if let dir = env["ZENITH_LPTILES"] {
            for (z, x, y) in [(6, 33, 22), (8, 134, 91), (10, 538, 366), (12, 2152, 1466), (5, 16, 11)] {
                let t0 = Date()
                let path = MKTileOverlayPath(x: x, y: y, z: z, contentScaleFactor: 2)
                let png = LightPollutionOverlay.render(path)
                print(String(format: "tile %d/%d/%d %.1f ms %d bytes", z, x, y, Date().timeIntervalSince(t0) * 1000, png?.count ?? 0))
                try? png?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("lp-\(z)-\(x)-\(y).png"))
            }
            exit(0)
        }
        guard env["ZENITH_SNAPSHOT"] != nil || env["ZENITH_BENCH"] != nil || env["ZENITH_MAPLOG"] != nil || env["ZENITH_SKYLOG"] != nil else { return }
        let m = AppModel.shared
        // ZENITH_PLACE=lat,lon,name[,elevation][;lat,lon,name...]: places for an empty state folder; the first is selected.
        if m.places.isEmpty, let all = env["ZENITH_PLACE"] {
            for p in all.split(separator: ";") {
                let f = p.split(separator: ",").map(String.init)
                if f.count >= 3, let lat = Double(f[0]), let lon = Double(f[1]) {
                    m.add(Place(name: f[2], latitude: lat, longitude: lon, elevation: f.count > 3 ? Double(f[3]) ?? 0 : 0, locality: f[2]))
                }
            }
            if let first = m.places.first { m.select(first) }
        }
        if let d = env["ZENITH_DATE"] {
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"; f.timeZone = m.tz
            if let date = f.date(from: d + " 12:00") { m.date = date; m.setSkyRate(0) }
        }
        if let t = env["ZENITH_SKYTIME"] {
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"; f.timeZone = m.tz
            let day = Fmt.day(m.date, m.tz, "yyyy-MM-dd")
            if let d = f.date(from: day + " " + t) { m.setSkyTime(d, syncDate: false); m.setSkyRate(0) }
        }
        if let r = env["ZENITH_RATE"].flatMap(Double.init) { m.setSkyRate(r) }
        if let g = env["ZENITH_GRIDS"] {
            m.state.sky.grid = g.contains("altaz") || g == "both"
            m.state.sky.equatorial = g.contains("eq") || g == "both"
        }
        if env["ZENITH_BENCH"] != nil { m.setSkyRate(0) }
        if let q = env["ZENITH_TARGET"], let t = m.catalog.search(q).first { m.target = t }
        if let s = env["ZENITH_SECTION"].flatMap(Section.init(rawValue:)) { m.section = s }
        if env["ZENITH_LOOK"] != nil, let t = m.target { m.showInSky(t) }
        if env["ZENITH_HEIGHT"] != nil || env["ZENITH_WIDTH"] != nil {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                if let w = NSApp.windows.first(where: { $0.isVisible }) {
                    let h = env["ZENITH_HEIGHT"].flatMap(Double.init) ?? w.frame.height
                    let wd = env["ZENITH_WIDTH"].flatMap(Double.init) ?? w.frame.width
                    w.setFrame(NSRect(x: w.frame.minX, y: w.frame.maxY - h, width: wd, height: h), display: true)
                }
            }
        }
        // ZENITH_SCROLL=<points>: scrolls the page's main scroll view down, to capture what is below the fold.
        if let y = env["ZENITH_SCROLL"].flatMap(Double.init) {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(4))
                @MainActor func all(_ v: NSView) -> [NSScrollView] {
                    var found = v.subviews.flatMap(all)
                    if let s = v as? NSScrollView { found.append(s) }
                    return found
                }
                guard let root = NSApp.windows.first(where: { $0.isVisible })?.contentView,
                      let sv = all(root).max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else { return }
                let docH = sv.documentView?.frame.height ?? 0, viewH = sv.contentView.bounds.height
                let top = sv.documentView?.isFlipped == false ? docH - viewH : 0
                sv.contentView.scroll(to: NSPoint(x: 0, y: sv.documentView?.isFlipped == false ? top - y : min(y, max(0, docH - viewH))))
                sv.reflectScrolledClipView(sv.contentView)
            }
        }
        if env["ZENITH_BENCH"] != nil { Task { @MainActor in try? await Task.sleep(for: .seconds(3)); SkyBench.live() } }
        if env["ZENITH_SETTINGS"] == "1" {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                NotificationCenter.default.post(name: .zenithOpenSettings, object: nil)
            }
        }
    }
}

/// ZENITH_BENCH=1 ZENITH_SECTION=sky (without ZENITH_SNAPSHOT, whose captures slow every frame): pans and scrubs the
/// real window's sky, prints frames per second and the cost of building each frame, quits.
@MainActor enum SkyBench {
    nonisolated static let enabled = ProcessInfo.processInfo.environment["ZENITH_BENCH"] != nil
    nonisolated(unsafe) static var draws: [Double] = []
    nonisolated static func record(_ t: Double) { draws.append(t) }

    /// Pans the real window's sky for 4 s per case (like a drag) and reports frames drawn and the draw cost.
    static func live() {
        let cam = SkyCamera.shared
        let cases: [(String, Double, Double)] = [("sud 100°", 30, 100), ("zenit 180°", 90, 180), ("40°", 50, 40), ("5°", 50, 5), ("tempo 100°", 30, 100)]
        let m = AppModel.shared, start = m.skyTime
        var i = 0
        func next() {
            guard i < cases.count else { fflush(stdout); exit(0) }
            let (name, alt, fov) = cases[i]; i += 1
            cam.alt = alt; cam.fov = fov; cam.az = 150
            draws = []
            let t0 = CACurrentMediaTime()
            Timer.scheduledTimer(withTimeInterval: 1 / 120, repeats: true) { t in
                MainActor.assumeIsolated {
                    let el = CACurrentMediaTime() - t0
                    if name.hasPrefix("tempo") { m.skyTime = start.addingTimeInterval(el * 1800) } else { cam.az = 150 + el * 15 }
                    if el > 4 {
                        t.invalidate()
                        let d = draws.sorted()
                        let avg = d.isEmpty ? 0 : d.reduce(0, +) / Double(d.count)
                        let p95 = d.isEmpty ? 0 : d[Int(Double(d.count - 1) * 0.95)]
                        print(String(format: "LIVE %-12@ %5.1f fps   draw avg %5.2f ms  p95 %5.2f ms", name as NSString, Double(d.count) / el, avg * 1000, p95 * 1000))
                        fflush(stdout)
                        next()
                    }
                }
            }
        }
        next()
    }
}

extension Notification.Name {
    /// Opens the settings window (the top bar holds SwiftUI's openSettings action).
    static let zenithOpenSettings = Notification.Name("ZenithOpenSettings")
}
