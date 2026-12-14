import SwiftUI
import ZenithCore
import ImageIO

/// Where the sky view looks: azimuth and altitude of the centre, field of view across.
@MainActor
final class SkyCamera: ObservableObject {
    static let shared = SkyCamera()
    @Published var az: Double = 180
    @Published var alt: Double = 25
    @Published var fov: Double = 100

    static let minFov = 0.5

    func clamp() {
        az = norm(az)
        alt = min(max(alt, -90), 90)
        fov = min(max(fov, Self.minFov), 180)
    }
    private func norm(_ a: Double) -> Double { let r = a.truncatingRemainder(dividingBy: 360); return r < 0 ? r + 360 : r }
    private func turn(_ a: Double) -> Double { var d = a.truncatingRemainder(dividingBy: 360); if d > 180 { d -= 360 }; if d < -180 { d += 360 }; return d }

    // Every move glides at the display's rate: a jump to a direction, the wheel's zoom, flick inertia.
    private var flight: (from: (Double, Double, Double), to: (Double, Double, Double), t0: Double, dur: Double)?
    private var zoomGoal: Double?
    private var zoomAnchor: (CGPoint, CGSize)?
    private var coast: (vAz: Double, vAlt: Double)?
    private var lastTick = 0.0
    private lazy var ticker = Ticker { [weak self] in self?.tick() }

    /// Glides to a direction and field, the short way round.
    func fly(az: Double? = nil, alt: Double? = nil, fov: Double? = nil) {
        zoomGoal = nil; coast = nil
        let dAz = turn((az ?? self.az) - self.az)
        let to = (self.az + dAz, min(max(alt ?? self.alt, -90), 90), min(max(fov ?? self.fov, Self.minFov), 180))
        let span = max(abs(dAz), abs(to.1 - self.alt), abs(log(to.2 / self.fov)) * 60)
        guard span > 0.01 else { return }
        let dur = Motion.reduceMotion ? 0.15 : min(1.0, 0.4 + span / 300)
        flight = ((self.az, self.alt, self.fov), to, CACurrentMediaTime(), dur)
        start()
    }

    /// The pointer took the sky: any glide ends where it is.
    func stop() { flight = nil; zoomGoal = nil; coast = nil }

    /// Controlled momentum after a brisk drag release (skipped for slow/precise movements).
    func glide(vAz: Double, vAlt: Double) {
        guard !Motion.reduceMotion else { return }
        flight = nil; zoomGoal = nil
        coast = (vAz, vAlt)
        start()
    }

    /// Wheel and pinch: the field eases towards the goal and the point under the pointer stays put.
    func zoom(by factor: Double, at p: CGPoint, size: CGSize) {
        flight = nil; coast = nil
        zoomGoal = min(max((zoomGoal ?? fov) * factor, Self.minFov), 180)
        zoomAnchor = (p, size)
        start()
    }

    private func start() {
        if !ticker.running { lastTick = CACurrentMediaTime() }
        ticker.start()
    }

    private func tick() {
        let now = CACurrentMediaTime()
        let dt = min(now - lastTick, 0.05)
        lastTick = now
        if let f = flight {
            let t = min((now - f.t0) / f.dur, 1)
            let e = t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
            az = f.from.0 + (f.to.0 - f.from.0) * e
            alt = f.from.1 + (f.to.1 - f.from.1) * e
            fov = exp(log(f.from.2) + (log(f.to.2) - log(f.from.2)) * e)
            if t >= 1 { flight = nil }
            clamp()
        } else if let g = zoomGoal, let (p, size) = zoomAnchor {
            let k = Motion.reduceMotion ? 1 : 1 - exp(-dt / 0.07)
            let before = Horizontal(SkyProjector(az: az, alt: alt, fov: fov, size: size).unproject(p))
            var next = exp(log(fov) + (log(g) - log(fov)) * k)
            if abs(log(next / g)) < 0.003 { next = g; zoomGoal = nil }
            fov = next
            let after = Horizontal(SkyProjector(az: az, alt: alt, fov: fov, size: size).unproject(p))
            // Near the zenith or the nadir azimuth means little: there the view only zooms.
            if abs(before.alt) < 80 && abs(after.alt) < 80 && abs(alt) < 85 {
                az += turn(before.az - after.az)
                alt += before.alt - after.alt
            }
            clamp()
        } else if var c = coast {
            // Snappy exponential damping (tau = 0.14 s): natural momentum without feeling slippery.
            let tau = 0.14
            let decay = exp(-dt / tau)
            let step = tau * (1 - decay)
            az += c.vAz * step
            alt += c.vAlt * step
            c.vAz *= decay
            c.vAlt *= decay
            clamp()
            if alt >= 89.99 || alt <= -89.99 { c.vAlt = 0 }
            let eps = max(fov * 0.005, 0.02)
            let horizSpeed = abs(c.vAz) * max(cos(alt * deg), 0.3)
            coast = hypot(horizSpeed, c.vAlt) < eps ? nil : c
        }
        if Self.camLog { FileHandle.standardError.write(String(format: "CAM %.4f az %.3f alt %.3f fov %.3f\n", now, az, alt, fov).data(using: .utf8)!) }
        if flight == nil && zoomGoal == nil && coast == nil { ticker.stop() }
    }
    private static let camLog = ProcessInfo.processInfo.environment["ZENITH_SKYLOG"] != nil
}

/// Calls back on every frame of the display while running.
@MainActor
final class Ticker: NSObject {
    private var link: CADisplayLink?
    private let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    var running: Bool { link != nil }
    func start() {
        guard link == nil, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let l = screen.displayLink(target: self, selector: #selector(step))
        l.add(to: .main, forMode: .common)
        link = l
    }
    func stop() { link?.invalidate(); link = nil }
    @objc private func step() { action() }
}

/// Drives live progression of the sky clock while Cielo is visible.
/// Runs at full display rate when fast-forwarding/rewinding, smoothly when zoomed in at 1×,
/// and once per wall-clock second at wide field of view to keep CPU usage minimal.
@MainActor
final class SkyClock {
    static let shared = SkyClock()
    var active = false { didSet { sync() } }
    var scrubbing = false { didSet { sync() } }
    var editing = false { didSet { sync() } }
    var viewportWidth: CGFloat = 1320
    private var lastAdvance: Double = 0
    private var lastSecond: Int = -1
    private lazy var ticker = Ticker { [weak self] in self?.tick() }

    func sync() {
        let m = AppModel.shared
        if active && !scrubbing && !editing && m.skyRate != 0 {
            if !ticker.running {
                lastAdvance = 0
                lastSecond = -1
                m.advanceSkyClock()
            }
            ticker.start()
        } else {
            ticker.stop()
        }
    }

    private func tick() {
        let m = AppModel.shared
        guard active, !scrubbing, !editing, m.skyRate != 0 else { ticker.stop(); return }
        let nowMono = CACurrentMediaTime()
        let rate = abs(m.skyRate)
        if rate > 1 {
            lastAdvance = nowMono
            m.advanceSkyClock()
            return
        }
        // At 1× real time: Earth turns ~0.004178°/s. Smooth updates when zoomed in, 1 Hz when wide.
        let pxPerSec = 0.004178 * Double(max(viewportWidth, 600)) / max(SkyCamera.shared.fov, SkyCamera.minFov)
        if pxPerSec >= 1.5 {
            let interval = max(1.0 / 30.0, min(0.25, 0.5 / pxPerSec))
            if nowMono - lastAdvance >= interval {
                lastAdvance = nowMono
                m.advanceSkyClock()
            }
        } else {
            let now = Date()
            let sec = Int(floor(now.timeIntervalSince1970))
            if sec != lastSecond {
                lastSecond = sec
                lastAdvance = nowMono
                m.advanceSkyClock(at: now)
            }
        }
    }
}

/// How much of each layer is showing, 0 to 1: layers fade in and out instead of popping.
struct SkyFade: Equatable {
    var constellations = 1.0, constellationNames = 1.0, starNames = 1.0, deepSky = 1.0, milkyWay = 1.0
    var atmosphere = 1.0, grid = 0.0, equatorial = 0.0, frame = 0.0
    static let keys: [(WritableKeyPath<SkyFade, Double>, KeyPath<SkyOptions, Bool>)] = [
        (\.constellations, \.constellations), (\.constellationNames, \.constellationNames), (\.starNames, \.starNames),
        (\.deepSky, \.deepSky), (\.milkyWay, \.milkyWay), (\.atmosphere, \.atmosphere), (\.grid, \.grid),
        (\.equatorial, \.equatorial), (\.frame, \.frame),
    ]
    init() {}
    init(_ o: SkyOptions) { for (f, k) in Self.keys { self[keyPath: f] = o[keyPath: k] ? 1 : 0 } }
}

@MainActor
final class SkyFader: ObservableObject {
    static let shared = SkyFader()
    @Published private(set) var fade = SkyFade()
    private var goal = SkyFade()
    private var lastTick = 0.0
    private var started = false
    private lazy var ticker = Ticker { [weak self] in self?.tick() }

    func sync(_ o: SkyOptions) {
        goal = SkyFade(o)
        guard started else { fade = goal; started = true; return }
        if !ticker.running { lastTick = CACurrentMediaTime() }
        ticker.start()
    }

    private func tick() {
        let now = CACurrentMediaTime()
        let step = Motion.reduceMotion ? 1 : min(now - lastTick, 0.05) / 0.35
        lastTick = now
        var f = fade
        for (k, _) in SkyFade.keys {
            let d = goal[keyPath: k] - f[keyPath: k]
            f[keyPath: k] += max(-step, min(step, d))
        }
        fade = f
        if f == goal { ticker.stop() }
    }
}

/// Stereographic projection of the horizon frame (north, east, up) onto the view.
struct SkyProjector {
    let size: CGSize
    let f: Vec3, r: Vec3, u: Vec3
    let scale: Double

    init(az: Double, alt: Double, fov: Double, size: CGSize) {
        self.size = size
        let a = az * deg, h = alt * deg
        f = Vec3(cos(h) * cos(a), cos(h) * sin(a), sin(h))
        r = Vec3(-sin(a), cos(a), 0)
        u = Vec3(-sin(h) * cos(a), -sin(h) * sin(a), cos(h))
        scale = Double(size.width) / 2 / (2 * tan(fov * deg / 4))
    }

    /// Screen point for a unit vector in the horizon frame, nil when too far behind the viewer.
    @inline(__always) func project(_ v: Vec3) -> CGPoint? {
        let z = v.dot(f)
        guard z > -0.6 else { return nil }
        let k = 2 / (1 + z)
        return CGPoint(x: Double(size.width) / 2 + v.dot(r) * k * scale, y: Double(size.height) / 2 - v.dot(u) * k * scale)
    }

    /// Like project, with a looser cut: the horizon needs its far parts too, which are exact here.
    @inline(__always) func projectFar(_ v: Vec3) -> CGPoint? {
        let z = v.dot(f)
        guard z > -0.9 else { return nil }
        let k = 2 / (1 + z)
        return CGPoint(x: Double(size.width) / 2 + v.dot(r) * k * scale, y: Double(size.height) / 2 - v.dot(u) * k * scale)
    }

    func onScreen(_ p: CGPoint, margin: CGFloat = 20) -> Bool {
        p.x > -margin && p.y > -margin && p.x < size.width + margin && p.y < size.height + margin
    }

    /// Back from the screen to a direction (for dragging and clicking).
    func unproject(_ p: CGPoint) -> Vec3 {
        let x = (Double(p.x) - Double(size.width) / 2) / scale
        let y = (Double(size.height) / 2 - Double(p.y)) / scale
        let rho2 = x * x + y * y
        let z = (4 - rho2) / (4 + rho2)
        let k = (1 + z) / 2
        let vx = x * k, vy = y * k
        return Vec3(f.x * z + r.x * vx + u.x * vy, f.y * z + r.y * vx + u.y * vy, f.z * z + r.z * vx + u.z * vy)
    }

    /// Pixels for an angle at the centre.
    func pixels(_ angleDeg: Double) -> Double { 2 * tan(angleDeg * deg / 2) * scale }
}

/// A horizon vector with refraction added (only near the horizon, where it matters).
/// Everything drawn at a sky position goes through it (stars, lines, deep sky and their photos, grids),
/// so near the horizon nothing comes apart from what it belongs to.
@inline(__always) func refracted(_ v: Vec3) -> Vec3 {
    guard v.z < 0.2, v.z > -0.05 else { return v }
    let h = Horizontal(v)
    // Below the horizon the lift fades out by -3°, so the ground side has no seam where it stops.
    // Above 8° it fades too (it is under 0.1° there), so lines and photos do not kink where it stops.
    let fade = min(1, max(0, (h.alt + 2.87) / 1.5), max(0, (11.4 - h.alt) / 3.4))
    return Horizontal(alt: h.alt + refraction(trueAltitude: h.alt) * fade, az: h.az).vector
}

// MARK: The view

struct SkyView: View {
    /// Where the controls laid over the sky are: labels are not drawn under them.
    @State private var covered: [String: CGRect] = [:]
    @ObservedObject private var model = AppModel.shared
    @ObservedObject private var cam = SkyCamera.shared
    @ObservedObject private var fader = SkyFader.shared
    @ObservedObject private var photos = DSOPhotos.shared
    @State private var dragStart: (Double, Double)?
    @State private var dragSamples: [(Double, CGSize)] = []
    @State private var hoverPoint: CGPoint?
    @FocusState private var searching: Bool

    var body: some View {
        if let p = model.place {
            GeometryReader { g in
                let moment = SkyMoment(date: model.skyTime, observer: p.observer)
                ZStack {
                    SkyCanvas(moment: moment, cam: (cam.az, cam.alt, cam.fov), options: model.state.sky, fade: fader.fade,
                              selection: model.skySelection, frame: frameSize, photosReady: photos.ready,
                              reserved: Array(covered.values))
                        .gesture(drag(g.size))
                        .gesture(SpatialTapGesture().onEnded { pick(at: $0.location, size: g.size, moment: moment) })
                        .onContinuousHover { phase in
                            if case .active(let pt) = phase { hoverPoint = pt } else { hoverPoint = nil }
                        }
                        .background(ScrollCatcher { dy, at in zoom(dy, at: at, size: g.size) })

                    VStack(spacing: 0) {
                        HStack(alignment: .top) {
                            SkyToolbar(searching: $searching).reserving("toolbar", in: $covered)
                            Spacer()
                            if let t = model.skySelection { SkyInfoPanel(target: t, moment: moment).reserving("info", in: $covered) }
                        }
                        Spacer()
                        HStack(alignment: .bottom) {
                            pointer(g.size, moment).reserving("pointer", in: $covered)
                            Spacer()
                            SkyTimeBar().reserving("time", in: $covered)
                            Spacer()
                            Text("Campo \(Int(cam.fov.rounded()))°").font(.system(size: TypeScale.small)).monospacedDigit().foregroundStyle(Color.soft)
                                .frame(width: 170, alignment: .trailing)
                                .reserving("fov", in: $covered)
                        }
                    }
                    .padding(14)
                }
                .coordinateSpace(name: "sky")
                .clipped()
                .onAppear {
                    fader.sync(model.state.sky)
                    applyLook()
                    SkyClock.shared.viewportWidth = g.size.width
                    SkyClock.shared.active = true
                }
                .onDisappear {
                    SkyTimeEditor.shared.commitAndClose()
                    SkyClock.shared.active = false
                }
                .onChange(of: g.size.width) { _, w in SkyClock.shared.viewportWidth = w }
                .onChange(of: model.skyRate) { SkyClock.shared.sync() }
                .onChange(of: model.state.sky) { _, o in fader.sync(o) }
                .onChange(of: model.skyLook?.0) { applyLook() }
                .onChange(of: model.skyLook?.1) { applyLook() }
            }
            .background(Color.black)
        }
    }

    private var frameSize: (Double, Double, String) {
        let c = model.camera
        return (Exposure.fov(c.width, focal: model.focal), Exposure.fov(c.height, focal: model.focal), "\(c.name) · \(Int(model.focal)) mm")
    }

    private func applyLook() {
        // ZENITH_VIEW=az,alt,fov (development): point the view straight there.
        if let v = ProcessInfo.processInfo.environment["ZENITH_VIEW"]?.split(separator: ",").compactMap({ Double($0) }), v.count == 3 {
            cam.az = v[0]; cam.alt = v[1]; cam.fov = v[2]; cam.clamp(); model.skyLook = nil; return
        }
        guard let l = model.skyLook else { return }
        // ZENITH_FOV (development): the field of view for ZENITH_LOOK.
        let devFov = ProcessInfo.processInfo.environment["ZENITH_FOV"].flatMap(Double.init)
        cam.fly(az: l.0, alt: l.1, fov: devFov ?? (cam.fov > 90 ? 70 : nil))
        model.skyLook = nil
    }

    /// Alt/az under the pointer.
    @ViewBuilder private func pointer(_ size: CGSize, _ m: SkyMoment) -> some View {
        if let pt = hoverPoint {
            let v = SkyProjector(az: cam.az, alt: cam.alt, fov: cam.fov, size: size).unproject(pt)
            let h = Horizontal(v)
            HStack(spacing: 0) {
                Text("Alt").frame(width: 20, alignment: .leading)
                Text(Fmt.deg(h.alt, digits: 1)).frame(width: 44, alignment: .trailing)
                Text("Az").frame(width: 28, alignment: .trailing)
                Text("\(Int(h.az.rounded()) % 360)°").frame(width: 38, alignment: .trailing)
                Text(Compass.name(h.az)).frame(width: 34, alignment: .trailing)
            }
            .font(.system(size: TypeScale.small)).monospacedDigit().foregroundStyle(Color.soft).lineLimit(1)
            .frame(width: 170, alignment: .leading)
        } else {
            Color.clear.frame(width: 170, height: 1)
        }
    }

    private func dismissInputs() {
        searching = false
        NSApp.keyWindow?.makeFirstResponder(nil)
        SkyTimeEditor.shared.commitAndClose()
    }

    private func drag(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { v in
                let now = CACurrentMediaTime()
                if dragStart == nil {
                    dismissInputs()
                    cam.stop()
                    dragStart = (cam.az, cam.alt)
                    dragSamples = [(now, v.translation)]
                } else {
                    dragSamples.append((now, v.translation))
                    // Keep only the last ~90 ms so release speed reflects the final gesture, not earlier motion.
                    let cutoff = now - 0.09
                    if let idx = dragSamples.firstIndex(where: { $0.0 >= cutoff }), idx > 0 {
                        dragSamples.removeFirst(idx)
                    }
                }
                guard let s = dragStart else { return }
                let degPerPx = cam.fov / Double(size.width)
                cam.az = s.0 - Double(v.translation.width) * degPerPx / max(cos(cam.alt * deg), 0.3)
                cam.alt = s.1 + Double(v.translation.height) * degPerPx
                cam.clamp()
            }
            .onEnded { v in
                let now = CACurrentMediaTime()
                let samples = dragSamples
                dragStart = nil
                dragSamples = []
                // Precision threshold: no inertia for short tweaks, pauses before release, or slow careful drags.
                guard samples.count >= 3,
                      let first = samples.first, let last = samples.last,
                      now - last.0 < 0.06,
                      hypot(v.translation.width, v.translation.height) >= 24 else { return }
                let dt = last.0 - first.0
                guard dt >= 0.012 else { return }
                let vx = Double(last.1.width - first.1.width) / dt
                let vy = Double(last.1.height - first.1.height) / dt
                let speedPx = hypot(vx, vy)
                let thresholdPx = 320.0
                guard speedPx > thresholdPx else { return }
                // Smooth ramp from 0 at thresholdPx to full gain at 650 pt/s, capped to keep flicks controlled.
                let ramp = min(max((speedPx - thresholdPx) / 330.0, 0), 1)
                let gain = ramp * ramp * (3 - 2 * ramp)
                let scale = 0.75 * gain * min(speedPx, 1600.0) / speedPx
                let degPerPx = cam.fov / Double(size.width)
                let vAz = -(vx * scale) * degPerPx / max(cos(cam.alt * deg), 0.3)
                let vAlt = (vy * scale) * degPerPx
                cam.glide(vAz: vAz, vAlt: vAlt)
            }
    }

    private func zoom(_ dy: CGFloat, at: CGPoint, size: CGSize) {
        cam.zoom(by: exp(Double(dy) * 0.015), at: at, size: size)
    }

    private func pick(at pt: CGPoint, size: CGSize, moment m: SkyMoment) {
        cam.stop()
        let wasSearching = searching
        let recentlyDismissedTime = SkyTimeEditor.shared.active != nil || CACurrentMediaTime() - SkyTimeEditor.shared.lastClosedAt < 0.25
        dismissInputs()
        if wasSearching || recentlyDismissedTime { return }
        let proj = SkyProjector(az: cam.az, alt: cam.alt, fov: cam.fov, size: size)
        var best: (Target, CGFloat)?
        func consider(_ t: Target, _ v: Vec3, _ radius: CGFloat = 12) {
            guard let p = proj.project(refracted(v)) else { return }
            let d = hypot(p.x - pt.x, p.y - pt.y)
            if d < radius, d < (best?.1 ?? .infinity) { best = (t, d) }
        }
        let cat = model.catalog
        let lim = SkyCanvas.limitingMagnitude(fov: cam.fov, sunAlt: m.sun.alt, atmosphere: model.state.sky.atmosphere)
        for t in cat.targets {
            switch t.kind {
            case .sun: consider(t, m.sun.vector, 16)
            case .moon: consider(t, m.moon.0.vector, 16)
            case .planet(let pl): consider(t, m.planet(pl).vector, 14)
            case .star(let i): if cat.stars[i].mag < lim - 0.5 { consider(t, m.j2000ToHorizon.apply(cat.stars[i].vector), 9) }
            case .dso: if model.state.sky.deepSky, let j = t.j2000 { consider(t, m.j2000ToHorizon.apply(j), 10) }
            default: break
            }
        }
        model.skySelection = best?.0
    }
}

/// Scroll wheel and trackpad: zoom. The view sits under the sky drawing, which takes the pointer's events,
/// so it listens to the window's events instead and takes those over its own area.
struct ScrollCatcher: NSViewRepresentable {
    let onScroll: (CGFloat, CGPoint) -> Void
    final class V: NSView {
        var onScroll: ((CGFloat, CGPoint) -> Void)?
        private var monitor: Any?
        override var isFlipped: Bool { true }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify]) { [weak self] e in
                guard let self, let w = self.window, e.window === w, !self.isHiddenOrHasHiddenAncestor else { return e }
                let p = self.convert(e.locationInWindow, from: nil)
                guard self.bounds.contains(p) else { return e }
                if e.type == .magnify {
                    self.onScroll?(-e.magnification * 60, p)
                } else {
                    // A mouse wheel: about 12 % per notch, as in Stellarium. macOS accelerates fast spins to
                    // several lines per notch; that is capped, or one flick jumps from the whole sky to a planet.
                    let dy = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY : max(-2.5, min(2.5, e.scrollingDeltaY)) * 7.5
                    guard dy != 0 else { return e }
                    self.onScroll?(-dy, p)
                }
                return nil
            }
        }
        deinit { if let m = monitor { NSEvent.removeMonitor(m) } }
    }
    func makeNSView(context: Context) -> V { let v = V(); v.onScroll = onScroll; return v }
    func updateNSView(_ v: V, context: Context) { v.onScroll = onScroll }
}

// MARK: Drawing

struct SkyCanvas: View {
    @ObservedObject private var model = AppModel.shared
    let moment: SkyMoment
    let cam: (Double, Double, Double)
    let options: SkyOptions
    /// Layers fading in or out.
    var fade = SkyFade()
    let selection: Target?
    /// Camera frame: horizontal and vertical field (degrees) and a label.
    let frame: (Double, Double, String)?
    /// Photos decoded so far: a new one redraws the sky.
    var photosReady = 0
    /// Areas under the controls: no label goes there.
    var reserved: [CGRect] = []

    /// Faintest magnitude drawn: deeper when zoomed in, brighter in twilight.
    static func limitingMagnitude(fov: Double, sunAlt: Double, atmosphere: Bool) -> Double {
        var lim = 6.2 + 1.6 * log2(max(60 / fov, 1))
        lim = min(lim, 9.5)
        if atmosphere {
            if sunAlt > -0.5 { lim = min(lim, -1.5) }
            else if sunAlt > -6 { lim = min(lim, 1.0 + (-sunAlt) * 0.25) }
            else if sunAlt > -12 { lim = min(lim, 2.5 + (-sunAlt - 6) * 0.45) }
            else if sunAlt > -18 { lim = min(lim, 5.2 + (-sunAlt - 12) * 0.15) }
        }
        return lim
    }

    var body: some View {
        Canvas(rendersAsynchronously: false) { ctx, size in
            let t0 = SkyBench.enabled ? CACurrentMediaTime() : 0
            draw(&ctx, size)
            if SkyBench.enabled { SkyBench.record(CACurrentMediaTime() - t0) }
        }
    }

    private func draw(_ ctx: inout GraphicsContext, _ size: CGSize) {
        let proj = SkyProjector(az: cam.0, alt: cam.1, fov: cam.2, size: size)
        let m = moment
        let sun = m.sun
        let cat = model.catalog
        let M = m.j2000ToHorizon
        let full = CGRect(origin: .zero, size: size)

        // Sky colour from the Sun.
        let af = fade.atmosphere
        let (zenith, horizonCol) = skyColors(sun.alt, af)
        ctx.fill(Path(full), with: .color(zenith))
        if let hp = proj.project(Horizontal(alt: 0, az: cam.0).vector) {
            let top = max(hp.y - size.height * 0.9, -size.height)
            ctx.fill(Path(full), with: .linearGradient(Gradient(colors: [zenith.opacity(0), horizonCol]),
                                                       startPoint: CGPoint(x: 0, y: top), endPoint: CGPoint(x: 0, y: hp.y)))
        }
        let lim = Self.limitingMagnitude(fov: cam.2, sunAlt: sun.alt, atmosphere: false) * (1 - af)
            + Self.limitingMagnitude(fov: cam.2, sunAlt: sun.alt, atmosphere: true) * af
        // 0 in the dark, 1 with daylight or twilight brighter than -12°.
        let dayness = sun.alt < -12 ? 0 : af

        // Milky Way.
        let mwAlpha = ((1 - af) + af * min(1, max(0, (-sun.alt - 8) / 10))) * fade.milkyWay
        if mwAlpha > 0.001 { drawMilkyWay(&ctx, proj, M, alpha: mwAlpha) }

        // Grids (and their border coordinate labels).
        let groundOpaque = min(max(-cam.1 / 10, 0), 1) < 0.7
        var gridLabels: [GridLabel] = []
        if fade.grid > 0 { drawAltAzGrid(&ctx, proj, alpha: fade.grid, groundOpaque: groundOpaque, labels: &gridLabels) }
        if fade.equatorial > 0 { drawEquatorialGrid(&ctx, proj, M, alpha: fade.equatorial, groundOpaque: groundOpaque, labels: &gridLabels) }
        let placedGridLabels = GridLabel.layout(gridLabels, reserved: reserved, in: &ctx, size: size)

        // Constellations.
        if fade.constellations > 0 {
            let col = Color(red: 0.35, green: 0.55, blue: 0.80).opacity((0.55 - 0.25 * dayness) * fade.constellations)
            var path = Path()
            for c in cat.constellations {
                for (a, b) in c.segments {
                    guard let p = proj.project(refracted(M.apply(a))), let q = proj.project(refracted(M.apply(b))) else { continue }
                    guard proj.onScreen(p, margin: 400) || proj.onScreen(q, margin: 400) else { continue }
                    if hypot(p.x - q.x, p.y - q.y) > size.width { continue }
                    path.move(to: p); path.addLine(to: q)
                }
            }
            ctx.stroke(path, with: .color(col), lineWidth: 1)
        }
        // Every label is collected here and placed at the end, most important first, where it overlaps nothing.
        var labels: [SkyLabel] = []
        var disks: [CGRect] = []
        // Daylight (blue sky): deep sky names go, they cannot be seen anyway; constellation names turn white.
        let daylight = af * min(1, max(0, (sun.alt + 6) / 3))
        if fade.constellationNames > 0 {
            let dl = daylight
            let conCol = Color(red: 0.45 + 0.55 * dl, green: 0.62 + 0.38 * dl, blue: 0.85 + 0.15 * dl).opacity((0.75 + 0.15 * dl) * fade.constellationNames)
            for c in cat.constellations {
                let v = M.apply(c.center)
                guard v.z > -0.05, let p = proj.project(v), proj.onScreen(p) else { continue }
                labels.append(SkyLabel(key: "con-\(c.abbr)", text: Text(c.italian).font(.system(size: 10.5, weight: dl > 0.5 ? .medium : .regular))
                    .foregroundStyle(conCol), tier: 5, rank: 0, point: p, gap: 0, style: .centered))
            }
        }

        // Deep sky.
        if fade.deepSky > 0 {
            let photos = DSOPhotos.shared
            for d in cat.dsos {
                let photoFov = photos.fov[d.id]
                guard (d.mag ?? 10) < lim + 3 || d.messier != nil || photoFov != nil else { continue }
                let v = refracted(M.apply(d.vector))
                guard let p = proj.project(v) else { continue }
                let objPx = proj.pixels((d.major ?? 5) / 60)
                // The photograph fades in as the object grows on screen, like an eyepiece view; gone in daylight.
                var photoAlpha = 0.0
                if let photoFov, v.z > -0.05 {
                    let a = min(1, max(0, (objPx - 30) / 90)) * (1 - daylight) * (1 - 0.6 * dayness) * fade.deepSky
                    if a > 0.01, proj.onScreen(p, margin: CGFloat(proj.pixels(photoFov)) * 0.75), let photo = photos.photo(d.id) {
                        photoAlpha = a
                        drawPhoto(&ctx, photo, d, M, proj, at: p, alpha: a)
                    }
                }
                guard proj.onScreen(p) else { continue }
                let sizePx = max(5, CGFloat(objPx))
                drawDSO(&ctx, d, at: p, axis: d.type == .galaxy ? majorAxis(d, M, proj, at: p) : 0, size: sizePx, alpha: (0.8 - 0.4 * dayness) * fade.deepSky * (1 - 0.8 * photoAlpha))
                // Small symbols stay clear of labels; a galaxy filling the view would push every name away.
                if sizePx < 40 { disks.append(CGRect(x: p.x - sizePx / 2, y: p.y - sizePx / 2, width: sizePx, height: sizePx)) }
                if daylight < 1, d.messier != nil && cam.2 < 120 || cam.2 < 30 {
                    let label = d.messier.map { "M\($0)" } ?? d.id
                    labels.append(SkyLabel(key: "dso-\(d.id)", text: Text(cam.2 < 40 && !d.italian.isEmpty ? "\(label) \(d.italian)" : label).font(.system(size: 9.5))
                        .foregroundStyle(Color(red: 0.85, green: 0.65, blue: 0.45).opacity(0.85 * (1 - daylight) * fade.deepSky)),
                                           tier: 4, rank: d.mag ?? 12, point: p, gap: sizePx / 2 + 3, style: .side))
                }
            }
        }

        // Stars.
        let k = 0.9 * max(1, pow(60 / cam.2, 0.25))
        for s in cat.stars where s.mag <= lim {
            let v = refracted(M.apply(s.vector))
            guard let p = proj.project(v), proj.onScreen(p, margin: 4) else { continue }
            let rad = CGFloat(max(0.55, (lim - s.mag + 1.2) * 0.42 * k))
            let col = bvColor(s.bv)
            if rad > 2.4 {
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - rad * 2.2, y: p.y - rad * 2.2, width: rad * 4.4, height: rad * 4.4)),
                         with: .radialGradient(Gradient(colors: [col.opacity(0.35), col.opacity(0)]), center: p, startRadius: 0, endRadius: rad * 2.2))
            }
            ctx.fill(Path(ellipseIn: CGRect(x: p.x - rad, y: p.y - rad, width: rad * 2, height: rad * 2)), with: .color(col))
            // Stars that read as a dot are kept clear of labels; the faintest specks are not.
            if rad > 1.4 { disks.append(CGRect(x: p.x - rad, y: p.y - rad, width: rad * 2, height: rad * 2)) }
            if fade.starNames > 0, !s.name.isEmpty, s.mag < lim - 3.2 || s.mag < 1.6 {
                labels.append(SkyLabel(key: "star-\(s.id)", text: Text(s.name).font(.system(size: 10)).foregroundStyle(Color(white: 0.75 + 0.2 * daylight).opacity(0.85 * fade.starNames)),
                                       tier: 3, rank: s.mag, point: p, gap: rad + 3, style: .corner))
            }
        }

        // Planets.
        for pl in Planet.allCases {
            let st = pl.state(jd: m.jd)
            let v = refracted(M.apply(st.j2000))
            guard let p = proj.project(v), proj.onScreen(p) else { continue }
            let rad = CGFloat(max(2.2, min(5, (3 - st.magnitude) * 0.9)))
            ctx.fill(Path(ellipseIn: CGRect(x: p.x - rad * 3, y: p.y - rad * 3, width: rad * 6, height: rad * 6)),
                     with: .radialGradient(Gradient(colors: [planetColor(pl).opacity(0.35), .clear]), center: p, startRadius: 0, endRadius: rad * 3))
            ctx.fill(Path(ellipseIn: CGRect(x: p.x - rad, y: p.y - rad, width: rad * 2, height: rad * 2)), with: .color(planetColor(pl)))
            disks.append(CGRect(x: p.x - rad, y: p.y - rad, width: rad * 2, height: rad * 2))
            labels.append(SkyLabel(key: pl.rawValue, text: Text(pl.italian).font(.system(size: 11, weight: .medium)).foregroundStyle(planetColor(pl)),
                                   tier: 2, rank: st.magnitude, point: p, gap: rad + 4, style: .corner))
        }

        // Sun.
        let sunV = refracted(sun.vector)
        let sunP = proj.project(sunV)
        if let p = sunP, proj.onScreen(p, margin: 200) {
            let rad = CGFloat(max(7, proj.pixels(0.53) / 2))
            ctx.fill(Path(ellipseIn: CGRect(x: p.x - rad * 6, y: p.y - rad * 6, width: rad * 12, height: rad * 12)),
                     with: .radialGradient(Gradient(colors: [Color(red: 1, green: 0.9, blue: 0.7).opacity(0.45), .clear]), center: p, startRadius: rad, endRadius: rad * 6))
            ctx.fill(Path(ellipseIn: CGRect(x: p.x - rad, y: p.y - rad, width: rad * 2, height: rad * 2)), with: .color(Color(red: 1, green: 0.95, blue: 0.82)))
            disks.append(CGRect(x: p.x - rad, y: p.y - rad, width: rad * 2, height: rad * 2))
            labels.append(SkyLabel(key: "sun", text: Text("Sole").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.sunLine),
                                   tier: 1, rank: 0, point: p, gap: rad + 4, style: .corner))
        }

        // Moon, lit side towards the Sun.
        let (moonH, moonDist) = m.moon
        let moonV = refracted(moonH.vector)
        if let p = proj.project(moonV), proj.onScreen(p, margin: 100) {
            let ang = 2 * asin(1737.4 / moonDist) / deg
            let rad = CGFloat(max(7, proj.pixels(ang) / 2))
            let illum = Moon.illumination(jd: m.jd)
            // Direction to the Sun on screen: a small step along the great circle towards it.
            let toSun = (sunV - moonV * moonV.dot(sunV)).unit
            let step = proj.project((moonV + toSun * 0.01).unit) ?? p
            let angle = atan2(step.y - p.y, step.x - p.x)
            ctx.fill(Path(ellipseIn: CGRect(x: p.x - rad * 4, y: p.y - rad * 4, width: rad * 8, height: rad * 8)),
                     with: .radialGradient(Gradient(colors: [Color.white.opacity(0.18 * illum.fraction), .clear]), center: p, startRadius: rad, endRadius: rad * 4))
            var mc = ctx
            mc.translateBy(x: p.x, y: p.y)
            mc.fill(Path(ellipseIn: CGRect(x: -rad, y: -rad, width: 2 * rad, height: 2 * rad)), with: .color(Color(white: 0.13)))
            mc.rotate(by: .radians(Double(angle)))
            mc.fill(MoonGlyph.litPath(r: rad, fraction: illum.fraction, waxing: true), with: .color(Color(white: 0.9)))
            disks.append(CGRect(x: p.x - rad, y: p.y - rad, width: rad * 2, height: rad * 2))
            labels.append(SkyLabel(key: "moon", text: Text("Luna").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.moonLine),
                                   tier: 1, rank: 1, point: p, gap: rad + 4, style: .corner))
        }

        // The selection ring is drawn later, over the ground; its place is known now.
        let selectionPoint: CGPoint? = selection.flatMap { t in
            let v: Vec3
            switch t.kind {
            case .sun: v = sunV
            case .moon: v = moonV
            case .planet(let pl): v = refracted(M.apply(pl.state(jd: m.jd).j2000))
            default: v = refracted(M.apply(t.j2000 ?? Vec3(1, 0, 0)))
            }
            guard let p = proj.project(v), proj.onScreen(p) else { return nil }
            return p
        }
        if let p = selectionPoint { disks.append(CGRect(x: p.x - 15, y: p.y - 15, width: 30, height: 30)) }
        // A dark halo keeps names readable on a bright sky: stronger as the Sun rises.
        let halo = 0.45 + af * (min(0.9, max(0.45, 0.45 + (sun.alt + 12) / 18 * 0.45)) - 0.45)
        SkyLabel.place(labels, avoiding: disks, reserved: reserved + placedGridLabels.map(\.1), selected: selection?.id, halo: halo, in: &ctx, size: size)

        // Ground: everything outside the horizon circle (the view never looks below the horizon).
        drawGround(&ctx, proj, size: size, sunAlt: sun.alt)

        // Grid border labels, drawn over the sky edges after the ground so they stay crisp.
        if !placedGridLabels.isEmpty {
            ctx.drawLayer { layer in
                layer.addFilter(.shadow(color: .black.opacity(max(halo, 0.75)), radius: 1.5))
                for (r, rect) in placedGridLabels { layer.draw(r, in: rect) }
            }
        }

        // Selection.
        do {
            if let p = selectionPoint {
                let r: CGFloat = 13
                for a in stride(from: 0.0, to: 360, by: 90) {
                    var path = Path()
                    path.addArc(center: p, radius: r, startAngle: .degrees(a + 15), endAngle: .degrees(a + 75), clockwise: false)
                    ctx.stroke(path, with: .color(Color.white.opacity(0.9)), lineWidth: 1.5)
                }
            }
        }

        // Camera frame at the centre.
        if let (w, h, label) = frame, fade.frame > 0 {
            let pw = CGFloat(proj.pixels(w)), ph = CGFloat(proj.pixels(h))
            let r = CGRect(x: size.width / 2 - pw / 2, y: size.height / 2 - ph / 2, width: pw, height: ph)
            ctx.stroke(Path(r), with: .color(Color.white.opacity(0.75 * fade.frame)), lineWidth: 1)
            ctx.draw(Text(label).font(.system(size: 10, weight: .medium)).foregroundStyle(Color.white.opacity(0.8 * fade.frame)),
                     at: CGPoint(x: r.minX + 4, y: r.minY - 4), anchor: .bottomLeading)
        }
    }

    // MARK: Pieces

    /// Zenith and horizon colours; `af` blends from the airless sky (0) to the lit atmosphere (1).
    private func skyColors(_ sunAlt: Double, _ af: Double) -> (Color, Color) {
        let dark = ((0.01, 0.015, 0.03), (0.02, 0.03, 0.05))
        // Zenith and horizon colours at Sun altitudes, interpolated.
        let stops: [(Double, (Double, Double, Double), (Double, Double, Double))] = [
            (-90, (0.008, 0.012, 0.025), (0.02, 0.03, 0.05)),
            (-18, (0.008, 0.012, 0.025), (0.03, 0.04, 0.07)),
            (-12, (0.02, 0.035, 0.08), (0.08, 0.10, 0.18)),
            (-6, (0.05, 0.09, 0.20), (0.35, 0.30, 0.40)),
            (-2, (0.12, 0.20, 0.38), (0.80, 0.52, 0.35)),
            (3, (0.22, 0.38, 0.62), (0.88, 0.70, 0.50)),
            (12, (0.24, 0.45, 0.75), (0.62, 0.72, 0.85)),
            (90, (0.20, 0.42, 0.78), (0.62, 0.74, 0.88)),
        ]
        var i = 0
        while i < stops.count - 2 && sunAlt > stops[i + 1].0 { i += 1 }
        let a = stops[i], b = stops[i + 1]
        let t = min(max((sunAlt - a.0) / (b.0 - a.0), 0), 1)
        func lerp(_ x: (Double, Double, Double), _ y: (Double, Double, Double), _ t: Double) -> (Double, Double, Double) {
            (x.0 + (y.0 - x.0) * t, x.1 + (y.1 - x.1) * t, x.2 + (y.2 - x.2) * t)
        }
        func color(_ c: (Double, Double, Double)) -> Color { Color(red: c.0, green: c.1, blue: c.2) }
        return (color(lerp(dark.0, lerp(a.1, b.1, t), af)), color(lerp(dark.1, lerp(a.2, b.2, t), af)))
    }

    /// The ground's outline on screen (even-odd), the horizon's points, and whether they close.
    static func groundShape(_ proj: SkyProjector, fov: Double, alt: Double, size: CGSize) -> (Path, [CGPoint], Bool)? {
        // The horizon is a circle on screen (a line when the view is level). Its far side, behind the
        // viewer, is left out; what remains is either the whole circle or one arc running off screen.
        let step = min(1, max(0.1, fov / 30))
        var pts: [CGPoint?] = []
        for a in stride(from: 0.0, to: 360, by: step) { pts.append(proj.projectFar(Horizontal(alt: 0, az: a).vector)) }
        guard pts.contains(where: { $0 != nil }) else { return nil }
        var ring: [CGPoint] = []
        let closed: Bool
        if let gap = pts.firstIndex(where: { $0 == nil }) {
            // Start right after the gap, so the arc is in one piece.
            let n = pts.count
            var i = gap
            while pts[i % n] == nil { i += 1 }
            for j in 0..<n { if let p = pts[(i + j) % n] { ring.append(p) } else if !ring.isEmpty { break } }
            closed = false
        } else {
            ring = pts.compactMap { $0 }
            closed = true
        }
        guard ring.count > 1 else { return nil }
        // Far points lie millions of pixels away; the renderer can drop such a fill for a frame (a flash),
        // so every shape is cut to the window first.
        let box = CGRect(origin: .zero, size: size).insetBy(dx: -40, dy: -40)
        var shape: [CGPoint]
        if closed {
            shape = ring
        } else {
            // An arc: the ground is below it (the view never rolls). Close it outward from each end, then far
            // below: straight down from the ends would cut through the arc where it bulges past them.
            let far = max(ring.map(\.y).max() ?? 0, size.height) + 1e4
            let left = min(ring.map(\.x).min() ?? 0, 0) - 1e4, right = max(ring.map(\.x).max() ?? 0, size.width) + 1e4
            let (first, last) = (ring.first!, ring.last!)
            let (xa, xb) = last.x >= first.x ? (right, left) : (left, right)
            shape = ring + [CGPoint(x: xa, y: last.y), CGPoint(x: xa, y: far), CGPoint(x: xb, y: far), CGPoint(x: xb, y: first.y)]
        }
        let cut = clip(shape, to: box)
        var path = Path()
        if closed && alt >= 0 {
            // Looking up, the circle holds the sky and the ground is the rest of the window.
            path.addRect(box)
            if cut.count > 2 { path.addLines(cut); path.closeSubpath() }
        } else if cut.count > 2 {
            path.addLines(cut); path.closeSubpath()
        }
        return (path, ring, closed)
    }

    private func drawGround(_ ctx: inout GraphicsContext, _ proj: SkyProjector, size: CGSize, sunAlt: Double) {
        guard let (path, ring, closed) = Self.groundShape(proj, fov: cam.2, alt: cam.1, size: size) else { return }
        let box = CGRect(origin: .zero, size: size).insetBy(dx: -40, dy: -40)
        let light = min(max((sunAlt + 12) / 18, 0), 1)
        let ground = Color(red: 0.035 + 0.06 * light, green: 0.04 + 0.065 * light, blue: 0.035 + 0.05 * light)
        // Going below the horizon on purpose, the ground clears completely (by 10° down).
        let below = min(max(-cam.1 / 10, 0), 1)
        if below < 1 {
            ctx.fill(path, with: .color(ground.opacity(0.94 * (1 - below))), style: FillStyle(eoFill: true))
        }
        var line = Path()
        let edges = closed ? Array(zip(ring, ring.dropFirst() + [ring[0]])) : Array(zip(ring, ring.dropFirst()))
        for (p, q) in edges { if let (a, b) = clipSegment(p, q, to: box) { line.move(to: a); line.addLine(to: b) } }
        ctx.stroke(line, with: .color(Color(white: 0.5).opacity(0.5)), lineWidth: 1)
        // Cardinal points and degrees on the horizon.
        let names = [(0.0, "N"), (45, "NE"), (90, "E"), (135, "SE"), (180, "S"), (225, "SO"), (270, "O"), (315, "NO")]
        for (a, n) in names {
            guard let p = proj.project(Horizontal(alt: 0, az: a).vector), proj.onScreen(p) else { continue }
            let main = n.count == 1
            ctx.draw(Text(n).font(.system(size: main ? 15 : 11, weight: .semibold)).foregroundStyle(main ? (a == 0 ? Color.danger : Color.strong) : Color.soft),
                     at: CGPoint(x: p.x, y: p.y + (main ? 14 : 12)))
        }
        if cam.2 < 60 {
            for a in stride(from: 0.0, to: 360, by: 10) where a.truncatingRemainder(dividingBy: 45) != 0 {
                guard let p = proj.project(Horizontal(alt: 0, az: a).vector), proj.onScreen(p) else { continue }
                ctx.draw(Text("\(Int(a))°").font(.system(size: 9)).foregroundStyle(Color.quiet), at: CGPoint(x: p.x, y: p.y + 10))
            }
        }
    }

    /// The band as soft layers along the galactic plane, brighter towards the centre.
    private func drawMilkyWay(_ ctx: inout GraphicsContext, _ proj: SkyProjector, _ M: Mat3, alpha: Double) {
        ctx.drawLayer { layer in
            layer.addFilter(.blur(radius: max(6, CGFloat(proj.pixels(2.2)))))
            for (width, opacity) in [(14.0, 0.05), (7.0, 0.06), (3.0, 0.07)] {
                for l in stride(from: 0.0, to: 360, by: 6) {
                    // Brightness along the band: Sagittarius bright, Auriga faint; a dark rift near Cygnus.
                    let lr = l * deg
                    var b = 0.45 + 0.55 * pow((1 + cos(lr)) / 2, 1.6)
                    if l > 20 && l < 90 { b *= 0.9 }
                    let off = (l > 10 && l < 60) ? 1.5 : 0
                    var pts: [CGPoint] = []
                    var ok = true
                    for (ll, bb) in [(l, -width + off), (l + 6, -width + off), (l + 6, width + off), (l, width + off)] {
                        let v = M.apply(galacticToJ2000(l: ll, b: bb))
                        guard v.z > -0.15, let p = proj.project(v) else { ok = false; break }
                        pts.append(p)
                    }
                    guard ok, pts.contains(where: { proj.onScreen($0, margin: 300) }) else { continue }
                    var path = Path(); path.addLines(pts); path.closeSubpath()
                    layer.fill(path, with: .color(Color(red: 0.85, green: 0.88, blue: 1).opacity(opacity * b * alpha * 1.6)))
                }
            }
        }
    }

    private func drawAltAzGrid(_ ctx: inout GraphicsContext, _ proj: SkyProjector, alpha: Double, groundOpaque: Bool, labels: inout [GridLabel]) {
        var path = Path()
        let labelCol = Color(red: 0.45, green: 0.82, blue: 0.62).opacity(0.85 * alpha)
        let cardinals: [Int: String] = [0: "N", 45: "NE", 90: "E", 135: "SE", 180: "S", 225: "SO", 270: "O", 315: "NO"]
        for alt in stride(from: 10.0, to: 90, by: 10) {
            var pts: [CGPoint?] = []
            pts.reserveCapacity(181)
            for az in stride(from: 0.0, through: 360, by: 2) {
                pts.append(proj.project(Horizontal(alt: alt, az: az).vector))
            }
            GridLabel.trace(pts, into: &path, text: "\(Int(alt))°", color: labelCol, isParallel: true, proj: proj, groundOpaque: groundOpaque, labels: &labels)
        }
        for az in stride(from: 0.0, to: 360, by: 15) {
            var pts: [CGPoint?] = []
            pts.reserveCapacity(46)
            for alt in stride(from: 0.0, through: 90, by: 2) {
                pts.append(proj.project(Horizontal(alt: alt, az: az).vector))
            }
            GridLabel.trace(pts, into: &path, text: cardinals[Int(az)], color: labelCol, isParallel: false, proj: proj, groundOpaque: groundOpaque, labels: &labels)
        }
        ctx.stroke(path, with: .color(Color(red: 0.4, green: 0.75, blue: 0.55).opacity(0.25 * alpha)), lineWidth: 0.8)
    }

    private func drawEquatorialGrid(_ ctx: inout GraphicsContext, _ proj: SkyProjector, _ M: Mat3, alpha: Double, groundOpaque: Bool, labels: inout [GridLabel]) {
        var path = Path()
        let labelCol = Color(red: 0.50, green: 0.72, blue: 1.0).opacity(0.85 * alpha)
        // Circles every 10°, and one at ±85° that closes the meridians around the poles (Polaris sits inside).
        for dec in Array(stride(from: -80.0, through: 80, by: 10)) + [-85, 85] {
            var pts: [CGPoint?] = []
            pts.reserveCapacity(121)
            for ra in stride(from: 0.0, through: 360, by: 3) {
                pts.append(proj.project(refracted(M.apply(Vec3(ra: ra, dec: dec)))))
            }
            let text = dec > 0 ? "+\(Int(dec))°" : "\(Int(dec))°"
            GridLabel.trace(pts, into: &path, text: text, color: labelCol, isParallel: true, proj: proj, groundOpaque: groundOpaque, labels: &labels)
        }
        for ra in stride(from: 0.0, to: 360, by: 15) {
            var pts: [CGPoint?] = []
            pts.reserveCapacity(69)
            for dec in Array(stride(from: -85.0, through: 85, by: 2.5)) {
                pts.append(proj.project(refracted(M.apply(Vec3(ra: ra, dec: dec)))))
            }
            GridLabel.trace(pts, into: &path, text: "\(Int(ra / 15))h", color: labelCol, isParallel: false, proj: proj, groundOpaque: groundOpaque, labels: &labels)
        }
        ctx.stroke(path, with: .color(Color(red: 0.4, green: 0.6, blue: 0.95).opacity(0.22 * alpha)), lineWidth: 0.8)
    }

    /// A DSS2 cutout (north up, east left, `fov` degrees across) laid on the sky: the image axes follow the
    /// projected north and east at the object, so it keeps its true size and orientation at any view.
    private func drawPhoto(_ ctx: inout GraphicsContext, _ photo: DSOPhotos.Photo, _ d: DSO, _ M: Mat3, _ proj: SkyProjector,
                           at p: CGPoint, alpha: Double) {
        let a = d.ra * deg, dc = d.dec * deg
        let north = Vec3(-sin(dc) * cos(a), -sin(dc) * sin(a), cos(dc))
        let east = Vec3(-sin(a), cos(a), 0)
        let eps = 0.002   // radians
        guard let pn = proj.project(refracted(M.apply((d.vector + north * eps).unit))),
              let pe = proj.project(refracted(M.apply((d.vector + east * eps).unit))) else { return }
        // Screen pixels per image pixel along each image axis: +x goes west, +y goes south.
        let k = photo.fov * deg / eps / Double(photo.image.width)
        let t = CGAffineTransform(a: -(pe.x - p.x) * k, b: -(pe.y - p.y) * k, c: -(pn.x - p.x) * k, d: -(pn.y - p.y) * k, tx: p.x, ty: p.y)
        var c = ctx
        c.concatenate(t)
        c.opacity = alpha
        c.blendMode = .screen
        let w = CGFloat(photo.image.width), h = CGFloat(photo.image.height)
        c.draw(Image(decorative: photo.image, scale: 1).interpolation(.high), in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
    }

    /// Screen angle (radians) of a galaxy's major axis. The position angle counts from north towards east,
    /// and where north and east point on screen depends on the view, so it is measured there.
    private func majorAxis(_ d: DSO, _ M: Mat3, _ proj: SkyProjector, at p: CGPoint) -> Double {
        let a = d.ra * deg, dc = d.dec * deg, pa = (d.angle ?? 0) * deg
        let north = Vec3(-sin(dc) * cos(a), -sin(dc) * sin(a), cos(dc))
        let east = Vec3(-sin(a), cos(a), 0)
        let dir = north * cos(pa) + east * sin(pa)
        guard let q = proj.project(refracted(M.apply((d.vector + dir * 0.002).unit))) else { return 0 }
        return atan2(Double(q.y - p.y), Double(q.x - p.x))
    }

    private func drawDSO(_ ctx: inout GraphicsContext, _ d: DSO, at p: CGPoint, axis: Double, size: CGFloat, alpha: Double) {
        let col = Color(red: 0.85, green: 0.65, blue: 0.45).opacity(alpha)
        let r = min(size / 2, 60)
        switch d.type {
        case .galaxy:
            let ratio = CGFloat(min(max((d.minor ?? d.major ?? 1) / max(d.major ?? 1, 0.1), 0.25), 1))
            var c = ctx
            c.translateBy(x: p.x, y: p.y)
            c.rotate(by: .radians(axis))
            c.stroke(Path(ellipseIn: CGRect(x: -r, y: -r * ratio, width: 2 * r, height: 2 * r * ratio)), with: .color(col), lineWidth: 1)
        case .open:
            ctx.stroke(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)), with: .color(col), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
        case .globular:
            ctx.stroke(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)), with: .color(col), lineWidth: 1)
            var plus = Path()
            plus.move(to: CGPoint(x: p.x - r, y: p.y)); plus.addLine(to: CGPoint(x: p.x + r, y: p.y))
            plus.move(to: CGPoint(x: p.x, y: p.y - r)); plus.addLine(to: CGPoint(x: p.x, y: p.y + r))
            ctx.stroke(plus, with: .color(col), lineWidth: 0.7)
        case .planetary:
            ctx.stroke(Path(ellipseIn: CGRect(x: p.x - r * 0.6, y: p.y - r * 0.6, width: r * 1.2, height: r * 1.2)), with: .color(col), lineWidth: 1)
            for a in stride(from: 0.0, to: 360, by: 90) {
                var t = Path()
                t.move(to: CGPoint(x: p.x + r * 0.6 * CGFloat(cos(a * deg)), y: p.y + r * 0.6 * CGFloat(sin(a * deg))))
                t.addLine(to: CGPoint(x: p.x + r * CGFloat(cos(a * deg)), y: p.y + r * CGFloat(sin(a * deg))))
                ctx.stroke(t, with: .color(col), lineWidth: 1)
            }
        default:
            ctx.stroke(Path(roundedRect: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r), cornerRadius: r * 0.3), with: .color(col), lineWidth: 1)
        }
    }

    private func planetColor(_ p: Planet) -> Color {
        switch p {
        case .mercury: Color(white: 0.8)
        case .venus: Color(red: 1, green: 0.96, blue: 0.85)
        case .mars: Color(red: 1, green: 0.6, blue: 0.45)
        case .jupiter: Color(red: 1, green: 0.9, blue: 0.75)
        case .saturn: Color(red: 0.95, green: 0.85, blue: 0.6)
        case .uranus: Color(red: 0.7, green: 0.9, blue: 0.95)
        case .neptune: Color(red: 0.55, green: 0.7, blue: 1)
        }
    }
}

/// Star colour from B-V (blackbody temperature after Ballesteros, then an sRGB approximation).
func bvColor(_ bv: Double) -> Color {
    let b = min(max(bv, -0.4), 2.0)
    let t = 4600 * (1 / (0.92 * b + 1.7) + 1 / (0.92 * b + 0.62))
    // Tanner Helland's fit of blackbody colours.
    let k = t / 100
    var r = 255.0, g: Double, bl: Double
    if k <= 66 {
        g = 99.4708025861 * log(k) - 161.1195681661
        bl = k <= 19 ? 0 : 138.5177312231 * log(k - 10) - 305.0447927307
    } else {
        r = 329.698727446 * pow(k - 60, -0.1332047592)
        g = 288.1221695283 * pow(k - 60, -0.0755148492)
        bl = 255
    }
    func c(_ x: Double) -> Double { min(max(x, 0), 255) / 255 }
    // Desaturate a little: stars look nearly white to the eye.
    let mix = 0.55
    return Color(red: 1 - (1 - c(r)) * mix, green: 1 - (1 - c(g)) * mix, blue: 1 - (1 - c(bl)) * mix)
}

/// Galactic (l, b) to a J2000 equatorial unit vector.
/// Sutherland–Hodgman: the part of a polygon inside a rectangle.
func clip(_ poly: [CGPoint], to r: CGRect) -> [CGPoint] {
    var out = poly
    let edges: [(CGPoint) -> CGFloat] = [{ $0.x - r.minX }, { r.maxX - $0.x }, { $0.y - r.minY }, { r.maxY - $0.y }]
    for inside in edges {
        guard !out.isEmpty else { break }
        let input = out; out = []
        var prev = input.last!
        for cur in input {
            let dc = inside(cur), dp = inside(prev)
            if dc >= 0 {
                if dp < 0 { let t = dp / (dp - dc); out.append(CGPoint(x: prev.x + (cur.x - prev.x) * t, y: prev.y + (cur.y - prev.y) * t)) }
                out.append(cur)
            } else if dp >= 0 {
                let t = dp / (dp - dc); out.append(CGPoint(x: prev.x + (cur.x - prev.x) * t, y: prev.y + (cur.y - prev.y) * t))
            }
            prev = cur
        }
    }
    return out
}

/// Liang–Barsky: the part of a segment inside a rectangle, if any.
func clipSegment(_ a: CGPoint, _ b: CGPoint, to r: CGRect) -> (CGPoint, CGPoint)? {
    var t0: CGFloat = 0, t1: CGFloat = 1
    let dx = b.x - a.x, dy = b.y - a.y
    for (p, q) in [(-dx, a.x - r.minX), (dx, r.maxX - a.x), (-dy, a.y - r.minY), (dy, r.maxY - a.y)] {
        if p == 0 { if q < 0 { return nil } else { continue } }
        let t = q / p
        if p < 0 { if t > t1 { return nil }; t0 = max(t0, t) } else { if t < t0 { return nil }; t1 = min(t1, t) }
    }
    return (CGPoint(x: a.x + dx * t0, y: a.y + dy * t0), CGPoint(x: a.x + dx * t1, y: a.y + dy * t1))
}

func galacticToJ2000(l: Double, b: Double) -> Vec3 {
    let g = Vec3(cos(b * deg) * cos(l * deg), cos(b * deg) * sin(l * deg), sin(b * deg))
    // Rows: J2000 equatorial -> galactic; we apply the transpose.
    return Vec3(-0.0548755604 * g.x + 0.4941094279 * g.y - 0.8676661490 * g.z,
                -0.8734370902 * g.x - 0.4448296300 * g.y - 0.1980763734 * g.z,
                -0.4838350155 * g.x + 0.7469822445 * g.y + 0.4559837762 * g.z)
}

// MARK: Overlays

struct SkyToolbar: View {
    @ObservedObject private var model = AppModel.shared
    @ObservedObject private var cam = SkyCamera.shared
    @State private var query = ""
    @FocusState.Binding var searching: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 2) {
                toggle(\.constellations, "line.diagonal", "Linee delle costellazioni")
                toggle(\.constellationNames, "textformat", "Nomi delle costellazioni")
                toggle(\.starNames, "star", "Nomi delle stelle")
                toggle(\.deepSky, "circle.dashed", "Oggetti del cielo profondo")
                toggle(\.milkyWay, "sparkles", "Via Lattea")
                toggle(\.atmosphere, "cloud.sun", "Atmosfera (luce del giorno e crepuscolo)")
                toggle(\.grid, "circle.grid.cross", "Griglia altazimutale")
                toggle(\.equatorial, "globe", "Griglia equatoriale")
                toggle(\.frame, "camera.viewfinder", "Inquadratura della fotocamera (clic destro: scegli l'obiettivo)")
                    .contextMenu { lensMenu }
            }
            .padding(3)
            .viewerCapsule()
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.quiet)
                TextField("", text: $query, prompt: Text("Trova nel cielo…").foregroundStyle(Color.quiet))
                    .textFieldStyle(.plain).font(.system(size: 12)).foregroundStyle(Color.strong)
                    .focused($searching)
                    .onSubmit {
                        if let t = model.catalog.search(query).first { model.showInSky(t, at: model.skyTime) }
                        query = ""; searching = false
                    }
                    .onExitCommand { query = ""; searching = false }
            }
            .padding(.horizontal, 10)
            .frame(width: 220, height: 28)
            .viewerCapsule()
            HStack(spacing: 2) {
                ForEach([(0.0, "N"), (90, "E"), (180, "S"), (270, "O")], id: \.0) { a, n in
                    Button(n) { cam.fly(az: a, alt: 25) }
                        .buttonStyle(.plain)
                        .font(.system(size: TypeScale.small, weight: .semibold))
                        .foregroundStyle(Color.soft)
                        .frame(width: 26, height: 24)
                        .contentShape(Rectangle())
                        .help("Guarda a \(n)")
                }
                Button("Zenit") { cam.fly(alt: 90, fov: 180) }
                    .buttonStyle(.plain).font(.system(size: TypeScale.small, weight: .semibold)).foregroundStyle(Color.soft)
                    .padding(.horizontal, 6).frame(height: 24).contentShape(Rectangle())
                    .help("Tutto il cielo")
            }
            .padding(3)
            .viewerCapsule()
        }
    }

    /// Right click on the frame button: the lenses in the bag (from Darkroom), each zoom at its usual
    /// focal lengths. Choosing one shows the frame.
    @ViewBuilder private var lensMenu: some View {
        if model.lenses.isEmpty {
            ForEach(Self.stops, id: \.self) { f in lensItem("\(Int(f)) mm", lens: nil, focal: f) }
        } else {
            ForEach(model.lenses) { l in
                if l.maxFocal - l.minFocal < 1 {
                    lensItem(l.name, lens: l, focal: l.minFocal)
                } else {
                    Menu(l.name) {
                        ForEach(Self.stops(l), id: \.self) { f in lensItem("\(Int(f)) mm", lens: l, focal: f) }
                    }
                }
            }
        }
        if model.cameras.count > 1 {
            Divider()
            Menu("Fotocamera") {
                ForEach(model.cameras) { c in
                    Button { model.state.cameraName = c.name; showFrame() } label: { checked(c.name, c.name == model.camera.name) }
                }
            }
        }
        Divider()
        Button(model.state.sky.frame ? "Nascondi l'inquadratura" : "Mostra l'inquadratura") {
            withAnimation(Motion.hover) { model.state.sky.frame.toggle() }
        }
    }

    private func lensItem(_ title: String, lens: Lens?, focal: Double) -> some View {
        let on = model.lens?.name == lens?.name && abs(model.focal - focal) < 0.5
        return Button {
            if model.state.lensName != lens?.name { model.state.aperture = nil }
            model.state.lensName = lens?.name
            model.state.focal = focal
            showFrame()
        } label: { checked(title, on) }
    }

    @ViewBuilder private func checked(_ title: String, _ on: Bool) -> some View {
        if on { Label(title, systemImage: "checkmark") } else { Text(title) }
    }

    private func showFrame() {
        if !model.state.sky.frame { withAnimation(Motion.hover) { model.state.sky.frame = true } }
    }

    /// Usual focal lengths, for a zoom: its ends and the stops in between.
    static let stops: [Double] = [14, 20, 24, 35, 50, 85, 135, 200, 300, 400, 600]
    static func stops(_ l: Lens) -> [Double] {
        let common: [Double] = [12, 14, 16, 18, 20, 24, 28, 35, 50, 70, 85, 100, 135, 150, 200, 250, 300, 400, 500, 600, 800]
        return Array(Set([l.minFocal, l.maxFocal] + common.filter { $0 > l.minFocal && $0 < l.maxFocal })).sorted()
    }

    private func toggle(_ kp: WritableKeyPath<SkyOptions, Bool>, _ symbol: String, _ label: String) -> some View {
        IconButton(symbol: symbol, size: 28, symbolSize: 12, active: model.state.sky[keyPath: kp], label: label) {
            withAnimation(Motion.hover) { model.state.sky[keyPath: kp].toggle() }
        }
    }
}

/// Individual time segment editable via double-click in `SkyTimeBar`.
enum TimeSegment: Int, CaseIterable {
    case hour, minute, second
    var maxValue: Int { self == .hour ? 23 : 59 }
    var next: TimeSegment { TimeSegment(rawValue: (rawValue + 1) % 3)! }
    var prev: TimeSegment { TimeSegment(rawValue: (rawValue + 2) % 3)! }
    var helpText: String {
        switch self {
        case .hour: "Doppio clic per modificare l'ora"
        case .minute: "Doppio clic per modificare i minuti"
        case .second: "Doppio clic per modificare i secondi"
        }
    }
}

/// Handles double-click editing of HH, mm, ss segments with two-digit shift-in typing (0x -> xy).
@MainActor
final class SkyTimeEditor: ObservableObject {
    static let shared = SkyTimeEditor()
    @Published private(set) var active: TimeSegment?
    @Published private(set) var draftValue: Int = 0
    /// Bounding box of the clock digits in window coordinates (AppKit bottom-left origin) to detect outside clicks.
    var clockWindowFrame: CGRect = .zero
    private(set) var lastClosedAt: Double = 0

    private var digitsEntered = 0
    private var originalDate: Date?
    private var monitor: Any?

    func beginEditing(_ segment: TimeSegment) {
        NSApp.keyWindow?.makeFirstResponder(nil)
        let m = AppModel.shared
        if active == nil { originalDate = m.skyTime }
        active = segment
        digitsEntered = 0
        draftValue = componentValue(segment, from: m.skyTime, tz: m.tz)
        SkyClock.shared.editing = true
        installMonitor()
    }

    func commitAndClose() {
        guard active != nil else { return }
        active = nil
        digitsEntered = 0
        originalDate = nil
        lastClosedAt = CACurrentMediaTime()
        removeMonitor()
        SkyClock.shared.editing = false
    }

    func cancelAndClose() {
        guard active != nil else { return }
        if let orig = originalDate {
            AppModel.shared.setSkyTime(orig, syncDate: true)
        }
        active = nil
        digitsEntered = 0
        originalDate = nil
        lastClosedAt = CACurrentMediaTime()
        removeMonitor()
        SkyClock.shared.editing = false
    }

    private func switchSegment(_ segment: TimeSegment) {
        let m = AppModel.shared
        active = segment
        digitsEntered = 0
        draftValue = componentValue(segment, from: m.skyTime, tz: m.tz)
    }

    private func componentValue(_ seg: TimeSegment, from date: Date, tz: TimeZone) -> Int {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        let c = cal.dateComponents([.hour, .minute, .second], from: date)
        switch seg {
        case .hour: return c.hour ?? 0
        case .minute: return c.minute ?? 0
        case .second: return c.second ?? 0
        }
    }

    private func applyDraft() {
        guard let seg = active else { return }
        let m = AppModel.shared
        var cal = Calendar(identifier: .gregorian); cal.timeZone = m.tz
        var c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: m.skyTime)
        switch seg {
        case .hour: c.hour = draftValue
        case .minute: c.minute = draftValue
        case .second: c.second = draftValue
        }
        if let d = cal.date(from: c) {
            m.setSkyTime(d, syncDate: true)
        }
    }

    private func installMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] e in
            guard let self, let seg = self.active else { return e }
            if e.type == .leftMouseDown {
                if !self.clockWindowFrame.contains(e.locationInWindow) {
                    self.commitAndClose()
                }
                return e
            }
            // KeyDown while editing a time segment.
            if e.modifierFlags.intersection([.command, .control, .option]).isEmpty,
               let ch = e.charactersIgnoringModifiers, ch.count == 1, let digit = Int(ch), digit >= 0, digit <= 9 {
                if self.digitsEntered == 0 {
                    // First key x: becomes 0x.
                    self.draftValue = digit
                    self.digitsEntered = 1
                    self.applyDraft()
                } else {
                    // Second key y: becomes xy (clamped to valid range) and finishes editing.
                    self.draftValue = min(self.draftValue * 10 + digit, seg.maxValue)
                    self.digitsEntered = 2
                    self.applyDraft()
                    self.commitAndClose()
                }
                return nil
            }
            switch e.keyCode {
            case 36, 76: // Return / Enter
                self.commitAndClose()
                return nil
            case 53: // Escape
                self.cancelAndClose()
                return nil
            case 51, 117: // Backspace / Forward Delete
                self.draftValue = 0
                self.digitsEntered = 0
                self.applyDraft()
                return nil
            case 126: // Up arrow
                self.draftValue = (self.draftValue + 1) % (seg.maxValue + 1)
                self.digitsEntered = 0
                self.applyDraft()
                return nil
            case 125: // Down arrow
                self.draftValue = (self.draftValue + seg.maxValue) % (seg.maxValue + 1)
                self.digitsEntered = 0
                self.applyDraft()
                return nil
            case 124: // Right arrow
                self.switchSegment(seg.next)
                return nil
            case 123: // Left arrow
                self.switchSegment(seg.prev)
                return nil
            case 48: // Tab / Shift-Tab
                self.switchSegment(e.modifierFlags.contains(.shift) ? seg.prev : seg.next)
                return nil
            default:
                return nil
            }
        }
    }

    private func removeMonitor() {
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
    }
}

/// Reports a SwiftUI view's frame in AppKit window coordinates (bottom-left origin).
private struct WindowFrameReporter: NSViewRepresentable {
    let onChange: (CGRect) -> Void
    final class V: NSView {
        var onChange: ((CGRect) -> Void)?
        override func layout() { super.layout(); report() }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); report() }
        func report() {
            guard window != nil else { return }
            onChange?(convert(bounds, to: nil))
        }
    }
    func makeNSView(context: Context) -> V { let v = V(); v.onChange = onChange; return v }
    func updateNSView(_ v: V, context: Context) { v.onChange = onChange; v.report() }
}

/// Time controls: day steps, double-click editable HH:mm:ss clock, live playback, now, and night scrubber.
struct SkyTimeBar: View {
    @ObservedObject private var model = AppModel.shared
    @ObservedObject private var editor = SkyTimeEditor.shared
    @State private var hoverNow = false
    @State private var hoverSegment: TimeSegment?

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 2) {
                step("chevron.left", -86400, "-1 giorno")
                VStack(spacing: 1) {
                    editableClock
                    HStack(spacing: 4) {
                        Text(Fmt.day(model.skyTime, model.tz, "EEE d MMM").capitalizedFirst)
                        if let badge = speedBadge {
                            Text("·").foregroundStyle(Color.quiet)
                            Text(badge).foregroundStyle(model.skyRate == 0 ? Color.caution : Color.strong)
                        }
                    }
                    .font(.system(size: TypeScale.micro)).monospacedDigit().foregroundStyle(Color.soft)
                }
                .frame(width: 124)
                step("chevron.right", 86400, "+1 giorno")
                Hairline(vertical: true).frame(height: 18).padding(.horizontal, 4)
                IconButton(symbol: "backward.fill", size: 28, symbolSize: 10, active: model.skyRate < 0, label: "Rallenta / riavvolgi") {
                    editor.commitAndClose()
                    model.skySlower()
                }
                IconButton(symbol: model.skyRate == 0 ? "play.fill" : "pause.fill", size: 28, symbolSize: 10, active: model.skyRate == 0,
                           label: model.skyRate == 0 ? "Riprendi il tempo (1×)" : "Metti in pausa") {
                    editor.commitAndClose()
                    model.toggleSkyPause()
                }
                IconButton(symbol: "forward.fill", size: 28, symbolSize: 10, active: model.skyRate > 1, label: "Accelera il tempo") {
                    editor.commitAndClose()
                    model.skyFaster()
                }
                nowButton
            }
            NightScrubber().frame(width: 362, height: 16)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .floatingPanel()
    }

    private var editableClock: some View {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = model.tz
        let c = cal.dateComponents([.hour, .minute, .second], from: model.skyTime)
        let h = editor.active == .hour ? editor.draftValue : (c.hour ?? 0)
        let m = editor.active == .minute ? editor.draftValue : (c.minute ?? 0)
        let s = editor.active == .second ? editor.draftValue : (c.second ?? 0)
        return HStack(spacing: 0) {
            clockSegment(.hour, value: h)
            Text(":").foregroundStyle(editor.active == nil ? Color.strong : Color.soft)
            clockSegment(.minute, value: m)
            Text(":").foregroundStyle(editor.active == nil ? Color.strong : Color.soft)
            clockSegment(.second, value: s)
        }
        .font(.system(size: 16, weight: .semibold)).monospacedDigit()
        .background(WindowFrameReporter { editor.clockWindowFrame = $0 })
    }

    private func clockSegment(_ seg: TimeSegment, value: Int) -> some View {
        let editing = editor.active == seg
        let hovered = hoverSegment == seg
        return Text(String(format: "%02d", value))
            .foregroundStyle(editing ? Color.white : Color.strong)
            .padding(.horizontal, 1.5).padding(.vertical, 0.5)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.white.opacity(editing ? 0.22 : hovered ? 0.09 : 0))
                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(editing ? Color.lineStrong : .clear, lineWidth: 1))
            )
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { editor.beginEditing(seg) }
            .onHover { h in withAnimation(Motion.hover) { hoverSegment = h ? seg : (hoverSegment == seg ? nil : hoverSegment) } }
            .help(seg.helpText)
    }

    private var speedBadge: String? {
        if model.skyRate == 0 { return "Pausa" }
        if model.skyRate == 1 { return nil }
        return "\(Int(model.skyRate))×"
    }

    private var nowButton: some View {
        let live = model.isSkyLiveNow
        return Button {
            editor.commitAndClose()
            model.skyNow()
        } label: {
            HStack(alignment: .center, spacing: 5) {
                Circle()
                    .fill(live ? Color.positive : Color.quiet.opacity(0.45))
                    .frame(width: 5, height: 5)
                Text("Adesso")
            }
            .font(.system(size: TypeScale.small, weight: .semibold))
            .foregroundStyle(live || hoverNow ? Color.strong : Color.soft)
            .padding(.leading, 9.5).padding(.trailing, 8.5).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(hoverNow ? 0.10 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(Motion.hover) { hoverNow = h } }
        .help(live ? "Tempo reale attivo" : "Torna all'ora attuale in tempo reale")
    }

    private func step(_ symbol: String, _ s: TimeInterval, _ label: String) -> some View {
        IconButton(symbol: symbol, size: 28, symbolSize: 11, label: label) {
            editor.commitAndClose()
            model.setSkyTime(model.skyTime.addingTimeInterval(s))
        }
    }
}

/// The night from noon to noon, coloured by the light of the sky; drag to move the clock.
struct NightScrubber: View {
    @ObservedObject private var model = AppModel.shared

    var body: some View {
        GeometryReader { g in
            if let plan = model.skyDayPlan() {
                let span = plan.end.timeIntervalSince(plan.start)
                ZStack(alignment: .leading) {
                    Canvas { ctx, sz in
                        for band in LightPhase.bands(plan.sun) {
                            let x0 = CGFloat(band.from.timeIntervalSince(plan.start) / span) * sz.width
                            let x1 = CGFloat(band.to.timeIntervalSince(plan.start) / span) * sz.width
                            ctx.fill(Path(CGRect(x: x0, y: 4, width: x1 - x0 + 0.5, height: sz.height - 8)), with: .color(band.phase.color))
                        }
                    }
                    .clipShape(Capsule())
                    let t = model.skyTime.timeIntervalSince(plan.start) / span
                    if t >= 0 && t <= 1 {
                        Capsule().fill(Color.strong).frame(width: 3, height: g.size.height)
                            .offset(x: CGFloat(t) * g.size.width - 1.5)
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        SkyTimeEditor.shared.commitAndClose()
                        SkyClock.shared.scrubbing = true
                        let f = min(max(Double(v.location.x / g.size.width), 0), 1)
                        model.setSkyTime(plan.start.addingTimeInterval(f * span), syncDate: false)
                    }
                    .onEnded { _ in
                        SkyClock.shared.scrubbing = false
                    })
                .help("Trascina per muovere l'ora")
            }
        }
    }
}

/// Floating card for the object clicked in the sky.
struct SkyInfoPanel: View {
    @ObservedObject private var model = AppModel.shared
    let target: Target
    let moment: SkyMoment

    /// The panel redraws with every step of the sky's clock; the night's rise, culmination and set only change
    /// with the object, the place or the night, so they are computed once for those.
    private static var cached: (key: String, v: NightVisibility)?
    private static func visibility(_ t: Target, _ p: Place, night: Date, minAltitude: Double) -> NightVisibility {
        let key = "\(t.id)|\(p.latitude),\(p.longitude),\(p.elevation),\(p.timeZone)|\(Fmt.day(night, p.tz, "yyyy-MM-dd"))|\(minAltitude)"
        if let c = cached, c.key == key { return c.v }
        let v = NightVisibility(target: t, observer: p.observer, night: night, tz: p.tz, minAltitude: minAltitude)
        cached = (key, v)
        return v
    }

    var body: some View {
        let h = target.horizontal(moment)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(target.name).font(.system(size: TypeScale.panel, weight: .semibold)).foregroundStyle(Color.strong)
                    Text(target.detail).font(.system(size: TypeScale.small)).foregroundStyle(Color.quiet).lineLimit(2)
                }
                Spacer()
                IconButton(symbol: "xmark", size: 22, symbolSize: 10, label: "Chiudi") { model.skySelection = nil }
            }
            VStack(spacing: 5) {
                FixedRow(label: "Altezza", valueWidth: 80) { Text(Fmt.deg(h.alt + (h.alt > -2 ? refraction(trueAltitude: h.alt) : 0), digits: 1)) }
                FixedRow(label: "Azimut", valueWidth: 80) {
                    HStack(spacing: 0) {
                        Text("\(Int(h.az.rounded()) % 360)°").frame(width: Col.azNumber, alignment: .trailing)
                        Text(Compass.name(h.az)).frame(width: Col.compass + 6, alignment: .trailing)
                    }
                }
                if let m = target.mag { FixedRow(label: "Magnitudine", valueWidth: 80) { Text(String(format: "%.1f", m)) } }
                if case .moon = target.kind {
                    let i = MoonInfo(jd: moment.jd)
                    FixedRow(label: "Fase", noteWidth: 110, valueWidth: 40) { Text(i.phaseName) } value: { Text(Fmt.percent(i.fraction)) }
                }
                if let p = model.place {
                    let v = Self.visibility(target, p, night: model.date, minAltitude: model.state.minAltitude)
                    let day = AppModel.shared.date
                    if let r = v.rise { FixedRow(label: "Sorge", noteWidth: 38, valueWidth: 76) { Text(Compass.name(r.1)) } value: { Text(Fmt.time(r.0, p.tz, planned: day)) } }
                    if let c = v.culmination { FixedRow(label: "Culmina", noteWidth: 38, valueWidth: 76) { Text(Fmt.deg(c.pos.alt)) } value: { Text(Fmt.time(c.date, p.tz, planned: day)) } }
                    if let s = v.set { FixedRow(label: "Tramonta", noteWidth: 38, valueWidth: 76) { Text(Compass.name(s.1)) } value: { Text(Fmt.time(s.0, p.tz, planned: day)) } }
                }
            }
            HStack {
                Button("Pianifica") { model.show(target, in: .objects) }.buttonStyle(.secondary)
                Button("Inquadra") { model.state.sky.frame = true; model.skyLook = (h.az, max(h.alt, 5)) }.buttonStyle(.textual)
            }
        }
        .padding(14)
        .frame(width: 260)
        .floatingPanel()
    }
}

// MARK: Grid border labels

/// A degree/hour label placed where a grid curve meets the viewport border (or on the ring itself
/// when a closed altitude/declination circle lies completely inside the screen).
struct GridLabel {
    enum Edge: Int { case left, right, top, bottom, interior }
    let text: String
    let color: Color
    let point: CGPoint
    let edge: Edge
    let isParallel: Bool
    /// Fallback interior points when the primary candidate collides with a control or label.
    var fallbacks: [CGPoint] = []

    /// Appends a projected grid curve to `path` and collects its border-intersection labels (if `text != nil`).
    static func trace(_ pts: [CGPoint?], into path: inout Path, text: String?, color: Color, isParallel: Bool,
                      proj: SkyProjector, groundOpaque: Bool, labels: inout [GridLabel]) {
        let size = proj.size
        let w = size.width, h = size.height
        let maxJump = max(w, h) * 2
        var prev: CGPoint?
        var lineHits: [CGPoint] = []
        var visiblePts: [CGPoint] = []

        func visibleAboveGround(_ p: CGPoint) -> Bool {
            guard groundOpaque else { return true }
            return Horizontal(proj.unproject(p)).alt >= -0.5
        }

        func addHit(_ hit: CGPoint, edge: Edge) {
            guard let text, visibleAboveGround(hit) else { return }
            guard !lineHits.contains(where: { hypot($0.x - hit.x, $0.y - hit.y) < 80 }) else { return }
            lineHits.append(hit)
            labels.append(GridLabel(text: text, color: color, point: hit, edge: edge, isParallel: isParallel))
        }

        for cur in pts {
            guard let p = cur else { prev = nil; continue }
            if let a = prev {
                let jump = hypot(p.x - a.x, p.y - a.y)
                if jump < maxJump {
                    path.addLine(to: p)
                    if text != nil {
                        // Check crossings with the four screen borders.
                        if (a.x < 0 && p.x >= 0) || (a.x >= 0 && p.x < 0) {
                            let t = -a.x / (p.x - a.x)
                            let y = a.y + (p.y - a.y) * t
                            if y >= 0 && y <= h { addHit(CGPoint(x: 0, y: y), edge: .left) }
                        }
                        if (a.x <= w && p.x > w) || (a.x > w && p.x <= w) {
                            let t = (w - a.x) / (p.x - a.x)
                            let y = a.y + (p.y - a.y) * t
                            if y >= 0 && y <= h { addHit(CGPoint(x: w, y: y), edge: .right) }
                        }
                        if (a.y < 0 && p.y >= 0) || (a.y >= 0 && p.y < 0) {
                            let t = -a.y / (p.y - a.y)
                            let x = a.x + (p.x - a.x) * t
                            if x >= 0 && x <= w { addHit(CGPoint(x: x, y: 0), edge: .top) }
                        }
                        if (a.y <= h && p.y > h) || (a.y > h && p.y <= h) {
                            let t = (h - a.y) / (p.y - a.y)
                            let x = a.x + (p.x - a.x) * t
                            if x >= 0 && x <= w { addHit(CGPoint(x: x, y: h), edge: .bottom) }
                        }
                    }
                } else {
                    path.move(to: p)
                }
            } else {
                path.move(to: p)
            }
            if text != nil && isParallel && p.x > 16 && p.x < w - 16 && p.y > 16 && p.y < h - 16 && visibleAboveGround(p) {
                visiblePts.append(p)
            }
            prev = p
        }

        // Closed circles or arcs entirely inside the viewport (e.g. around Zenith or Polaris)
        // never cross a border, so place one neat label directly on the curve.
        if let text, isParallel && lineHits.isEmpty && visiblePts.count >= 4 {
            let top = visiblePts.min { $0.y < $1.y }!
            let bottom = visiblePts.max { $0.y < $1.y }!
            let right = visiblePts.max { $0.x < $1.x }!
            let left = visiblePts.min { $0.x < $1.x }!
            labels.append(GridLabel(text: text, color: color, point: top, edge: .interior, isParallel: true, fallbacks: [bottom, right, left]))
        }
    }

    static func layout(_ labels: [GridLabel], reserved: [CGRect], in ctx: inout GraphicsContext, size: CGSize) -> [(GraphicsContext.ResolvedText, CGRect)] {
        guard !labels.isEmpty else { return [] }
        let inset: CGFloat = 6
        let bounds = CGRect(origin: .zero, size: size)
        // Border labels before interior ones; parallels (+60°) before meridians (15° / 4h).
        let sorted = labels.sorted { a, b in
            let ai = a.edge == .interior ? 1 : 0, bi = b.edge == .interior ? 1 : 0
            if ai != bi { return ai < bi }
            if a.isParallel != b.isParallel { return a.isParallel }
            return a.edge.rawValue < b.edge.rawValue
        }
        var taken: [CGRect] = reserved.map { $0.insetBy(dx: -4, dy: -4) }
        var placed: [(GraphicsContext.ResolvedText, CGRect)] = []

        func rectFor(_ pt: CGPoint, edge: Edge, w: CGFloat, h: CGFloat) -> CGRect {
            let clampX: (CGFloat) -> CGFloat = { min(max($0, inset), size.width - inset - w) }
            let clampY: (CGFloat) -> CGFloat = { min(max($0, inset), size.height - inset - h) }
            switch edge {
            case .left: return CGRect(x: inset, y: clampY(pt.y - h / 2), width: w, height: h)
            case .right: return CGRect(x: size.width - inset - w, y: clampY(pt.y - h / 2), width: w, height: h)
            case .top: return CGRect(x: clampX(pt.x - w / 2), y: inset, width: w, height: h)
            case .bottom: return CGRect(x: clampX(pt.x - w / 2), y: size.height - inset - h, width: w, height: h)
            case .interior: return CGRect(x: clampX(pt.x - w / 2), y: clampY(pt.y - h - 2), width: w, height: h)
            }
        }

        for l in sorted {
            let r = ctx.resolve(Text(l.text).font(.system(size: 10, weight: .medium)).monospacedDigit().foregroundStyle(l.color))
            let m = r.measure(in: CGSize(width: 120, height: 24))
            let w = ceil(m.width), h = ceil(m.height)
            let candidates = [l.point] + l.fallbacks
            for pt in candidates {
                let rect = rectFor(pt, edge: l.edge, w: w, h: h)
                let padded = rect.insetBy(dx: -4, dy: -2)
                guard bounds.contains(rect), !taken.contains(where: { $0.intersects(padded) }) else { continue }
                taken.append(padded)
                placed.append((r, rect))
                break
            }
        }
        return placed
    }
}

// MARK: Labels that never overlap

/// A name to draw next to an object. Placed by `SkyLabel.place`, not drawn where it is made.
struct SkyLabel {
    enum Style {
        /// Stars, planets, Sun, Moon: first above right, as on a chart.
        case corner
        /// Deep sky: first to the right of the symbol, on its centre line.
        case side
        /// Constellation names: on the point or not at all.
        case centered
    }
    let key: String
    let text: Text
    /// 0 selected, 1 Sun and Moon, 2 planets, 3 stars, 4 deep sky, 5 constellations.
    let tier: Int
    /// Within a tier, lower comes first (magnitude).
    let rank: Double
    let point: CGPoint
    /// Distance from the point to the label: the object's radius and a little air.
    let gap: CGFloat
    let style: Style

    /// Where each label stood in the last frame: tried first, and labels already shown win ties,
    /// so a label does not jump or blink while the sky is dragged.
    @MainActor private static var last: [String: Int] = [:]

    private func candidates(_ w: CGFloat, _ h: CGFloat, outside ring: Bool) -> [CGRect] {
        // The selected object's name sits outside its selection ring.
        let p = point, g = ring ? max(gap, 17) : gap
        let right = p.x + g, left = p.x - g - w
        let up = p.y - g * 0.7 - h, down = p.y + g * 0.7, mid = p.y - h / 2
        let corner = [CGRect(x: right, y: up, width: w, height: h), CGRect(x: right, y: down, width: w, height: h),
                      CGRect(x: left, y: up, width: w, height: h), CGRect(x: left, y: down, width: w, height: h)]
        let side = [CGRect(x: right, y: mid, width: w, height: h), CGRect(x: left, y: mid, width: w, height: h)]
        switch style {
        case .corner: return corner + side
        case .side: return side + corner
        case .centered: return [CGRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h)]
        }
    }

    @MainActor
    static func place(_ labels: [SkyLabel], avoiding disks: [CGRect], reserved: [CGRect], selected: String?, halo: Double, in ctx: inout GraphicsContext, size: CGSize) {
        let bounds = CGRect(origin: .zero, size: size)
        func order(_ l: SkyLabel) -> (Int, Int, Double) {
            (l.key == selected ? 0 : l.tier, last[l.key] == nil ? 1 : 0, l.rank)
        }
        let sorted = labels.sorted { order($0) < order($1) }
        var taken: [CGRect] = reserved.map { $0.insetBy(dx: -4, dy: -4) }
        var now: [String: Int] = [:]
        var placed: [(GraphicsContext.ResolvedText, CGRect)] = []
        for l in sorted {
            let r = ctx.resolve(l.text)
            let m = r.measure(in: CGSize(width: 400, height: 40))
            let spots = l.candidates(ceil(m.width), ceil(m.height), outside: l.key == selected)
            var tries = Array(spots.indices)
            if let i = last[l.key], i < spots.count { tries.removeAll { $0 == i }; tries.insert(i, at: 0) }
            for i in tries {
                let rect = spots[i]
                // A little air around each label, so two never touch.
                let padded = rect.insetBy(dx: -2, dy: -1)
                guard bounds.contains(rect) || l.style == .centered,
                      !taken.contains(where: { $0.intersects(padded) }),
                      l.style == .centered || !disks.contains(where: { $0.intersects(padded) }) else { continue }
                taken.append(padded)
                now[l.key] = i
                placed.append((r, rect))
                break
            }
        }
        last = now
        ctx.drawLayer { layer in
            layer.addFilter(.shadow(color: .black.opacity(halo), radius: 1.5))
            for (r, rect) in placed { layer.draw(r, in: rect) }
        }
    }
}

extension View {
    /// Reports this view's frame in the sky's coordinates, under `key`, while it is on screen.
    func reserving(_ key: String, in rects: Binding<[String: CGRect]>) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .named("sky")) } action: { rects.wrappedValue[key] = $0 }
            .onDisappear { rects.wrappedValue[key] = nil }
    }
}


/// DSS2 colour photographs of the Messier objects and the brightest NGC/IC nebulae and galaxies
/// (Resources/Data/dsoimages, from scripts/fetch-dso-images.py and scripts/process-dso-images.swift).
/// Only the list is read at start; each photo is decoded in the background the first time it is about to show
/// (the large ones are 2048 px), and the sky redraws when it is ready.
final class DSOPhotos: ObservableObject, @unchecked Sendable {
    struct Photo { let fov: Double; let image: CGImage }
    static let shared = DSOPhotos()
    /// Field of view of each photo, degrees; main thread only.
    let fov: [String: Double]
    @Published private(set) var ready = 0
    private var files: [String: URL] = [:]
    /// Decoded photos, up to about 200 MB (the large ones are 16 MB each): one that drops out is decoded again
    /// in the background the next time it is on screen.
    private let images: NSCache<NSString, CGImage> = { let c = NSCache<NSString, CGImage>(); c.totalCostLimit = 200 << 20; return c }()
    private var loading: Set<String> = []
    private static let queue = DispatchQueue(label: "zenith.dsophotos", qos: .userInitiated)

    private init() {
        struct Entry: Decodable { let id: String; let file: String; let fov: Double }
        var fov: [String: Double] = [:]
        if let dir = Catalog.defaultDirectory()?.appendingPathComponent("dsoimages"),
           let data = try? Data(contentsOf: dir.appendingPathComponent("manifest.json")),
           let list = try? JSONDecoder().decode([Entry].self, from: data) {
            for e in list { fov[e.id] = e.fov; files[e.id] = dir.appendingPathComponent(e.file) }
        }
        self.fov = fov
    }

    /// The decoded photo, or nil while it loads (the first call starts the load). Main thread.
    func photo(_ id: String) -> Photo? {
        guard let f = fov[id] else { return nil }
        if let img = images.object(forKey: id as NSString) { return Photo(fov: f, image: img) }
        guard !loading.contains(id), let url = files[id] else { return nil }
        loading.insert(id)
        Self.queue.async {
            let img = CGImageSourceCreateWithURL(url as CFURL, nil).flatMap {
                CGImageSourceCreateImageAtIndex($0, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
            }
            DispatchQueue.main.async {
                // A file that cannot be read stays "loading", so it is not tried again on every frame.
                guard let img else { return }
                self.loading.remove(id)
                self.images.setObject(img, forKey: id as NSString, cost: img.bytesPerRow * img.height)
                self.ready += 1
            }
        }
        return nil
    }
}

/// ZENITH_GROUNDTEST=1 (development): sweeps the view from 40° below the horizon to 40° above, at several
/// fields, and checks the ground shape against the true altitude of points across the window. Prints and exits.
enum GroundTest {
    static func run() {
        let size = CGSize(width: 1400, height: 900)
        var worst = 0.0, fails = 0
        for fov in [20.0, 60, 90, 120, 180] {
            for i in 0...1600 {
                let alt = -40 + Double(i) * 0.05
                let proj = SkyProjector(az: 180, alt: alt, fov: fov, size: size)
                guard let (path, _, _) = SkyCanvas.groundShape(proj, fov: fov, alt: alt, size: size) else { print("no shape alt \(alt) fov \(fov)"); fails += 1; continue }
                var bad = 0, n = 0
                for y in stride(from: 5.0, to: 900, by: 30) { for x in stride(from: 5.0, to: 1400, by: 30) {
                    let p = CGPoint(x: x, y: y)
                    let h = Horizontal(proj.unproject(p)).alt
                    guard abs(h) > 0.3 * fov / 30 else { continue }
                    n += 1
                    if path.contains(p, eoFill: true) != (h < 0) { bad += 1 }
                } }
                let frac = Double(bad) / Double(max(n, 1))
                worst = max(worst, frac)
                if bad > 0 { fails += 1; if fails < 40 { print(String(format: "fov %3.0f alt %6.2f  wrong %d/%d", fov, alt, bad, n)) } }
            }
        }
        print("ground test: \(fails) views wrong, worst \(worst)")
        exit(0)
    }
}
