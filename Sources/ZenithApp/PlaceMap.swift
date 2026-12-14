import AppKit
import MapKit
import SwiftUI
import ZenithCore

// The map of the Places page: an MKMapView, because the SwiftUI map cannot draw a tile overlay
// and always zooms on a double click. Here a double click only moves the pin.

enum MapOverlayMode: String {
    case none, light, terrain
}

/// Isolated hover coordinate so moving the pointer only refreshes the small bottom-left readout,
/// never invalidating `PlaceDetail` or re-running `PlaceMap.updateNSView`.
@MainActor
final class MapHoverState: ObservableObject {
    @Published var point: CLLocationCoordinate2D?
}

struct PlaceMap: NSViewRepresentable {
    let placeID: UUID
    let coordinate: CLLocationCoordinate2D
    let overlayMode: MapOverlayMode
    let hoverState: MapHoverState
    var onDoubleClick: (CLLocationCoordinate2D) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> ZenithMapView {
        let map = ZenithMapView()
        // Flat: with the realistic terrain MapKit does not draw the pin until the map is zoomed, and it
        // loads elevation data that a map seen from straight above never shows.
        map.preferredConfiguration = MKHybridMapConfiguration(elevationStyle: .flat)
        map.showsCompass = true
        map.showsZoomControls = true
        map.showsScale = true
        map.showsUserLocation = false
        map.delegate = context.coordinator
        return map
    }

    func updateNSView(_ map: ZenithMapView, context: Context) {
        let c = context.coordinator
        map.onDoubleClick = { point in
            c.expected = point
            onDoubleClick(point)
        }
        let hs = hoverState
        map.onHover = { coord in hs.point = coord }

        let moved = c.pin.coordinate.latitude != coordinate.latitude || c.pin.coordinate.longitude != coordinate.longitude
        if moved || map.annotations.isEmpty {
            // Put back rather than moved: MapKit does not always notice a new coordinate on an annotation it has.
            map.removeAnnotation(c.pin)
            c.pin.coordinate = coordinate
            map.addAnnotation(c.pin)
        }
        if c.placeID != placeID {
            // Another place: show it.
            c.placeID = placeID
            c.expected = nil
            map.setRegion(MKCoordinateRegion(center: coordinate, latitudinalMeters: 20000, longitudinalMeters: 20000), animated: false)
        } else if moved {
            // Moved by a double click here: the view stays. Moved from elsewhere (search, current position): show it.
            if let e = c.expected, abs(e.latitude - coordinate.latitude) < 1e-6, abs(e.longitude - coordinate.longitude) < 1e-6 {
                c.expected = nil
            } else {
                map.setCenter(coordinate, animated: true)
            }
        }

        if c.overlayMode != overlayMode {
            c.transition(to: overlayMode, on: map)
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        private struct FadeAnim {
            let overlay: MKTileOverlay
            let from: CGFloat
            let to: CGFloat
            let start: CFTimeInterval
            let duration: CFTimeInterval
            let removeWhenDone: Bool
        }

        let pin = MKPointAnnotation()
        var placeID: UUID?
        var expected: CLLocationCoordinate2D?
        var overlayMode: MapOverlayMode = .none
        var activeOverlay: MKTileOverlay?
        var lightOverlay: LightPollutionOverlay?
        var terrainOverlay: TerrainOpennessOverlay?

        private var renderers: [ObjectIdentifier: MKTileOverlayRenderer] = [:]
        private var fadeAnimations: [ObjectIdentifier: FadeAnim] = [:]
        private var fadeTimer: Timer?
        private var pendingFallback: DispatchWorkItem?
        private weak var mapView: MKMapView?

        deinit {
            fadeTimer?.invalidate()
            pendingFallback?.cancel()
        }

        private func targetAlpha(for overlay: MKTileOverlay) -> CGFloat {
            overlay is TerrainOpennessOverlay ? 0.58 : 0.60
        }

        func transition(to mode: MapOverlayMode, on map: MKMapView) {
            mapView = map
            overlayMode = mode
            pendingFallback?.cancel()
            pendingFallback = nil

            let fadeInDuration: CFTimeInterval = Motion.reduceMotion ? 0.14 : 0.30
            let fadeOutDuration: CFTimeInterval = Motion.reduceMotion ? 0.12 : 0.26

            // Smoothly fade out the previous overlay instead of removing it abruptly.
            if let old = activeOverlay {
                let oldID = ObjectIdentifier(old)
                if let r = renderers[oldID], r.alpha > 0.005 {
                    fadeAnimations[oldID] = FadeAnim(
                        overlay: old,
                        from: r.alpha,
                        to: 0,
                        start: CACurrentMediaTime(),
                        duration: fadeOutDuration,
                        removeWhenDone: true
                    )
                    ensureFadeTimer(on: map)
                } else {
                    fadeAnimations.removeValue(forKey: oldID)
                    renderers.removeValue(forKey: oldID)
                    map.removeOverlay(old)
                }
                activeOverlay = nil
            }

            let next: MKTileOverlay?
            switch mode {
            case .none:
                next = nil
            case .light:
                next = lightOverlay ?? { let n = LightPollutionOverlay(); lightOverlay = n; return n }()
            case .terrain:
                next = terrainOverlay ?? { let n = TerrainOpennessOverlay(); terrainOverlay = n; return n }()
            }

            guard let overlay = next else { return }
            let id = ObjectIdentifier(overlay)
            let target = targetAlpha(for: overlay)
            activeOverlay = overlay

            // If this overlay is still on the map fading out, reverse smoothly from its current alpha.
            if let existing = renderers[id], fadeAnimations[id] != nil {
                fadeAnimations[id] = FadeAnim(
                    overlay: overlay,
                    from: existing.alpha,
                    to: target,
                    start: CACurrentMediaTime(),
                    duration: fadeInDuration,
                    removeWhenDone: false
                )
                ensureFadeTimer(on: map)
                return
            }

            let beginFadeIn: () -> Void = { [weak self, weak map, weak overlay] in
                guard let self, let map, let overlay, self.activeOverlay === overlay else { return }
                self.pendingFallback?.cancel()
                self.pendingFallback = nil
                let oid = ObjectIdentifier(overlay)
                guard self.fadeAnimations[oid]?.to != target else { return }
                let startAlpha = self.renderers[oid]?.alpha ?? 0.01
                self.fadeAnimations[oid] = FadeAnim(
                    overlay: overlay,
                    from: startAlpha,
                    to: target,
                    start: CACurrentMediaTime(),
                    duration: fadeInDuration,
                    removeWhenDone: false
                )
                self.ensureFadeTimer(on: map)
            }

            if let lo = overlay as? LightPollutionOverlay {
                lo.armFade { DispatchQueue.main.async { beginFadeIn() } }
            } else if let to = overlay as? TerrainOpennessOverlay {
                to.armFade { DispatchQueue.main.async { beginFadeIn() } }
            }

            map.addOverlay(overlay, level: .aboveRoads)

            // Fallback in case no tile loads immediately (e.g. outside coverage or slow network).
            let fallback = DispatchWorkItem { beginFadeIn() }
            pendingFallback = fallback
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: fallback)
        }

        private func ensureFadeTimer(on map: MKMapView) {
            guard fadeTimer == nil else { return }
            let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self, weak map] _ in
                self?.stepFades(on: map)
            }
            RunLoop.main.add(timer, forMode: .common)
            fadeTimer = timer
        }

        private func stepFades(on map: MKMapView?) {
            guard let map else {
                fadeTimer?.invalidate()
                fadeTimer = nil
                fadeAnimations.removeAll()
                return
            }
            let now = CACurrentMediaTime()
            var finished: [(ObjectIdentifier, FadeAnim)] = []

            for (id, anim) in fadeAnimations {
                let raw = anim.duration > 0 ? min(1.0, max(0.0, (now - anim.start) / anim.duration)) : 1.0
                // Smoothstep (ease-in-out) for fluid appear and disappear.
                let eased = raw * raw * (3.0 - 2.0 * raw)
                let alpha = anim.from + (anim.to - anim.from) * CGFloat(eased)
                if let r = renderers[id] {
                    r.alpha = alpha
                    r.setNeedsDisplay()
                }
                if raw >= 1.0 {
                    finished.append((id, anim))
                }
            }

            for (id, anim) in finished {
                fadeAnimations.removeValue(forKey: id)
                if anim.removeWhenDone {
                    map.removeOverlay(anim.overlay)
                    renderers.removeValue(forKey: id)
                }
            }

            if fadeAnimations.isEmpty {
                fadeTimer?.invalidate()
                fadeTimer = nil
            }
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let t = overlay as? MKTileOverlay {
                let r = MKTileOverlayRenderer(tileOverlay: t)
                let id = ObjectIdentifier(t)
                r.alpha = (activeOverlay === t && fadeAnimations[id] == nil) ? 0.01 : (fadeAnimations[id]?.from ?? targetAlpha(for: t))
                renderers[id] = r
                return r
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            let v = mapView.dequeueReusableAnnotationView(withIdentifier: "pin") ?? MKAnnotationView(annotation: annotation, reuseIdentifier: "pin")
            v.annotation = annotation
            v.displayPriority = .required
            v.zPriority = .max
            let config = NSImage.SymbolConfiguration(pointSize: 22, weight: .regular)
                .applying(NSImage.SymbolConfiguration(paletteColors: [.white, NSColor.black.withAlphaComponent(0.6)]))
            v.image = NSImage(systemSymbolName: "mappin.circle.fill", accessibilityDescription: "Luogo")?.withSymbolConfiguration(config)
            return v
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            if ProcessInfo.processInfo.environment["ZENITH_MAPLOG"] != nil {
                let r = mapView.region
                print(String(format: "MAP center %.5f %.5f span %.5f %.5f", r.center.latitude, r.center.longitude, r.span.latitudeDelta, r.span.longitudeDelta))
                fflush(stdout)
            }
        }
    }
}

final class ZenithMapView: MKMapView {
    var onDoubleClick: ((CLLocationCoordinate2D) -> Void)?
    var onHover: ((CLLocationCoordinate2D?) -> Void)?
    private var tracking: NSTrackingArea?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        disableDoubleClickZoom(in: self)
    }

    /// MapKit zooms in on a double click with its own recognisers: turn those off, the double click is ours.
    private func disableDoubleClickZoom(in view: NSView) {
        for g in view.gestureRecognizers {
            if let c = g as? NSClickGestureRecognizer, c.numberOfClicksRequired == 2 { c.isEnabled = false }
        }
        for s in view.subviews { disableDoubleClickZoom(in: s) }
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            let p = convert(event.locationInWindow, from: nil)
            onDoubleClick?(convert(p, toCoordinateFrom: self))
            return
        }
        super.mouseDown(with: event)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        // Skip hover updates while dragging/panning the map.
        guard NSEvent.pressedMouseButtons == 0 else { return }
        let p = convert(event.locationInWindow, from: nil)
        onHover?(convert(p, toCoordinateFrom: self))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHover?(nil)
    }
}

/// The atlas drawn on the map, one tile at a time from the bundled data: no network.
final class LightPollutionOverlay: MKTileOverlay {
    private static let workQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "zenith.lightpollution"
        q.qualityOfService = .userInitiated
        q.maxConcurrentOperationCount = max(2, min(4, ProcessInfo.processInfo.activeProcessorCount - 2))
        return q
    }()
    /// Straight/premultiplied RGBA for each zone (alpha = 255).
    private static let palette: [UInt32] = SkyBrightness.colors.map { c in
        UInt32(c.0) | UInt32(c.1) << 8 | UInt32(c.2) << 16 | UInt32(255) << 24
    }

    init() {
        super.init(urlTemplate: nil)
        canReplaceMapContent = false
        tileSize = CGSize(width: 256, height: 256)
        minimumZ = 3
    }

    /// Rendered tiles, so panning back and forth does not draw them again.
    private static let cache: NSCache<NSString, NSData> = {
        let c = NSCache<NSString, NSData>()
        c.totalCostLimit = 64 << 20
        return c
    }()

    private let fadeLock = NSLock()
    private var fadeCallback: (@Sendable () -> Void)?

    /// Arms a one-shot fade trigger when the first async tile arrives after switching to this overlay.
    func armFade(_ cb: @escaping @Sendable () -> Void) {
        fadeLock.lock(); fadeCallback = cb; fadeLock.unlock()
    }

    private func fireFadeOnce() {
        fadeLock.lock()
        let cb = fadeCallback
        fadeCallback = nil
        fadeLock.unlock()
        cb?()
    }

    override func loadTile(at path: MKTileOverlayPath, result: @escaping (Data?, Error?) -> Void) {
        let keyStr = "\(path.z)/\(path.x)/\(path.y)"
        if let d = Self.cache.object(forKey: keyStr as NSString) {
            fireFadeOnce()
            result(d as Data, nil)
            return
        }
        Self.workQueue.addOperation { [weak self] in
            let d = Self.render(path)
            if let d { Self.cache.setObject(d as NSData, forKey: keyStr as NSString, cost: d.count) }
            self?.fireFadeOnce()
            result(d, nil)
        }
    }

    static func render(_ path: MKTileOverlayPath) -> Data? {
        let size = path.z <= 7 ? Int(256 * max(1, path.contentScaleFactor)) : 256
        let n = Double(1 << path.z)
        var pixels = [UInt32](repeating: 0, count: size * size)
        let atlas = LightPollutionAtlas.shared
        var any = false
        let side = Double(size), x0 = Double(path.x), y0 = Double(path.y)
        var lons = [Double](repeating: 0, count: size)
        for px in 0..<size {
            let fx: Double = (x0 + (Double(px) + 0.5) / side) / n
            lons[px] = fx * 360 - 180
        }
        var row = [Int8](repeating: -1, count: size)
        for py in 0..<size {
            let fy: Double = (y0 + (Double(py) + 0.5) / side) / n
            let t: Double = Double.pi * (1 - 2 * fy)
            let lat = atan(sinh(t)) * 180 / .pi
            atlas.zones(latitude: lat, longitudes: lons, into: &row)
            for px in 0..<size where row[px] >= 0 {
                pixels[py * size + px] = palette[Int(row[px])]
                any = true
            }
        }
        guard any else { return nil }
        return FastPNG.encode(rgba: pixels, width: size, height: size)
    }
}

/// Topographic 360° horizon openness overlay (neutral white = sunken -> yellow = exposed -> red = unobstructed peak).
final class TerrainOpennessOverlay: MKTileOverlay {
    /// RGBA LUT for score 0...255 (alpha = 255).
    private static let lut: [UInt32] = (0..<256).map { i in
        let c = TerrainExposure.rgb(for: Double(i) / 255.0)
        return UInt32(c.0) | UInt32(c.1) << 8 | UInt32(c.2) << 16 | UInt32(255) << 24
    }

    /// Rendered PNG tiles cached in RAM (~64 MB cap).
    private static let cache: NSCache<NSString, NSData> = {
        let c = NSCache<NSString, NSData>()
        c.totalCostLimit = 64 << 20
        return c
    }()

    /// Bounded queue for fast PNG rasterisation so MapKit's Metal pan/zoom stays at 60/120 fps.
    private static let renderQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "zenith.terrain.render"
        q.qualityOfService = .userInitiated
        q.maxConcurrentOperationCount = max(2, min(4, ProcessInfo.processInfo.activeProcessorCount - 2))
        return q
    }()

    init() {
        super.init(urlTemplate: nil)
        canReplaceMapContent = false
        tileSize = CGSize(width: 256, height: 256)
        minimumZ = TerrainOpenness.minDEMZoom
    }

    private let fadeLock = NSLock()
    private var fadeCallback: (@Sendable () -> Void)?

    /// Arms a one-shot fade trigger when the first async tile arrives after switching to this overlay.
    func armFade(_ cb: @escaping @Sendable () -> Void) {
        fadeLock.lock(); fadeCallback = cb; fadeLock.unlock()
    }

    private func fireFadeOnce() {
        fadeLock.lock()
        let cb = fadeCallback
        fadeCallback = nil
        fadeLock.unlock()
        cb?()
    }

    override func loadTile(at path: MKTileOverlayPath, result: @escaping (Data?, Error?) -> Void) {
        let keyStr = "\(path.z)/\(path.x)/\(path.y)"
        if let d = Self.cache.object(forKey: keyStr as NSString) {
            fireFadeOnce()
            result(d as Data, nil)
            return
        }

        let demZ = min(path.z, TerrainOpenness.maxDEMZoom)
        let dz = path.z - demZ
        let demX = path.x >> dz
        let demY = path.y >> dz
        let scale = 1 << dz
        let subX = path.x - (demX << dz)
        let subY = path.y - (demY << dz)

        TerrainTileStore.shared.opennessGrid(z: demZ, x: demX, y: demY) { [weak self] tile, complete in
            guard let tile else {
                result(nil, NSError(domain: "zenith.terrain", code: 1))
                return
            }
            Self.renderQueue.addOperation {
                let png = Self.render(tile: tile, subX: subX, subY: subY, scale: scale)
                if complete, let png { Self.cache.setObject(png as NSData, forKey: keyStr as NSString, cost: png.count) }
                self?.fireFadeOnce()
                result(png, nil)
            }
        }
    }

    static func render(tile: OpennessTile, subX: Int, subY: Int, scale: Int) -> Data? {
        let size = 256
        let gSide = OpennessTile.side       // 129
        let intervals = OpennessTile.intervals // 128
        var pixels = [UInt32](repeating: 0, count: size * size)
        var any = false

        let u0 = Double(subX) / Double(scale)
        let v0 = Double(subY) / Double(scale)
        let span = 1.0 / Double(scale)
        let scores = tile.scores

        scores.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            for py in 0..<size {
                let gv = (v0 + (Double(py) + 0.5) / Double(size) * span) * Double(intervals)
                let y0 = max(0, min(intervals - 1, Int(floor(gv))))
                let y1 = y0 + 1
                let fy = Float(max(0, min(1, gv - Double(y0))))
                let row0 = y0 * gSide, row1 = y1 * gSide
                let outRow = py * size
                for px in 0..<size {
                    let gu = (u0 + (Double(px) + 0.5) / Double(size) * span) * Double(intervals)
                    let x0 = max(0, min(intervals - 1, Int(floor(gu))))
                    let x1 = x0 + 1
                    let fx = Float(max(0, min(1, gu - Double(x0))))

                    let s00 = base[row0 + x0], s10 = base[row0 + x1]
                    let s01 = base[row1 + x0], s11 = base[row1 + x1]
                    if s00 < 0 && s10 < 0 && s01 < 0 && s11 < 0 { continue }
                    let c00 = max(s00, 0), c10 = max(s10, 0), c01 = max(s01, 0), c11 = max(s11, 0)
                    let top = c00 + (c10 - c00) * fx
                    let bot = c01 + (c11 - c01) * fx
                    let val = top + (bot - top) * fy
                    let idx = min(255, max(0, Int((val * 255).rounded())))
                    pixels[outRow + px] = lut[idx]
                    any = true
                }
            }
        }
        guard any else { return nil }
        return FastPNG.encode(rgba: pixels, width: size, height: size)
    }
}

/// Bottom-left pointer readout container: observes `MapHoverState` locally so mouse movement never redraws `PlaceDetail`.
struct MapPointerReadout: View {
    let overlayMode: MapOverlayMode
    @ObservedObject var hoverState: MapHoverState

    var body: some View {
        ZStack(alignment: .leading) {
            switch overlayMode {
            case .light:
                SkyUnderPointer(point: hoverState.point).transition(.opacity)
            case .terrain:
                TerrainUnderPointer(point: hoverState.point).transition(.opacity)
            case .none:
                ElevationUnderPointer(point: hoverState.point).transition(.opacity)
            }
        }
        .animation(Motion.standard, value: overlayMode)
    }
}

// MARK: Pieces laid over the map

extension TerrainExposure {
    static func color(for score: Double) -> Color {
        let c = rgb(for: score)
        return Color(.sRGB, red: Double(c.0) / 255, green: Double(c.1) / 255, blue: Double(c.2) / 255)
    }
}

/// Topographic exposure & elevation under the pointer (refreshes automatically as tiles finish loading).
struct TerrainUnderPointer: View {
    let point: CLLocationCoordinate2D?
    @State private var tick = 0

    private var exposure: TerrainExposure? {
        _ = tick
        guard let point else { return nil }
        return TerrainTileStore.shared.cachedExposure(latitude: point.latitude, longitude: point.longitude)
    }

    private var fallbackElevation: Double? {
        _ = tick
        guard let point, exposure == nil else { return nil }
        return TerrainTileStore.shared.elevation(latitude: point.latitude, longitude: point.longitude, fetchIfMissing: true)
    }

    var body: some View {
        let elev = exposure?.elevation ?? fallbackElevation
        ZStack(alignment: .leading) {
            HStack(spacing: 0) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(TerrainExposure.color(for: exposure?.score ?? 0))
                    .overlay(RoundedRectangle(cornerRadius: 2, style: .continuous).strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5))
                    .frame(width: 10, height: 10)
                    .frame(width: 18, alignment: .leading)
                    .opacity(exposure == nil ? 0 : 1)
                Text(elev.map { "\(Int($0.rounded())) m" } ?? "-")
                    .foregroundStyle(Color.strong).frame(width: 58, alignment: .trailing)
                Text(exposure.map { String(format: "%+.1f°", $0.horizonAngle) } ?? "")
                    .foregroundStyle(Color.quiet).frame(width: 52, alignment: .trailing)
                Text(exposure?.verdict ?? "Calcolo esposizione…")
                    .foregroundStyle(Color.soft).frame(width: 158, alignment: .leading).padding(.leading, 10)
            }
            .opacity(elev == nil ? 0 : 1)
            Text(point == nil ? "Passa sulla mappa per leggere quota ed esposizione" : "Caricamento rilievi topografici…")
                .foregroundStyle(Color.soft)
                .opacity(elev == nil ? 1 : 0)
        }
        .font(.system(size: TypeScale.small))
        .monospacedDigit()
        .lineLimit(1)
        .frame(width: 300, alignment: .leading)
        .padding(.horizontal, 11)
        .frame(height: 26)
        .viewerCapsule()
        .onReceive(NotificationCenter.default.publisher(for: TerrainTileStore.didUpdateNotification)) { _ in tick &+= 1 }
    }
}

/// Live elevation readout shown on the plain map when no overlay is active.
struct ElevationUnderPointer: View {
    let point: CLLocationCoordinate2D?
    @State private var tick = 0

    private var elevation: Double? {
        _ = tick
        guard let point else { return nil }
        return TerrainTileStore.shared.elevation(latitude: point.latitude, longitude: point.longitude, fetchIfMissing: true)
    }

    var body: some View {
        HStack(spacing: 6) {
            if let e = elevation {
                Text("\(Int(e.rounded())) m")
                    .foregroundStyle(Color.strong)
                    .frame(width: 52, alignment: .trailing)
                Text("·").foregroundStyle(Color.quiet)
                Text("Doppio clic per spostare il punto").foregroundStyle(Color.soft)
            } else {
                Text("Doppio clic sulla mappa per spostare il punto").foregroundStyle(Color.soft)
            }
        }
        .font(.system(size: TypeScale.small))
        .monospacedDigit()
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(height: 24)
        .viewerCapsule()
        .onReceive(NotificationCenter.default.publisher(for: TerrainTileStore.didUpdateNotification)) { _ in tick &+= 1 }
    }
}

/// Gradient legend for topographic openness: sunken (white) -> exposed (yellow) -> 360° peak (red).
struct TerrainLegend: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            LinearGradient(
                stops: [
                    .init(color: TerrainExposure.color(for: 0.00), location: 0.00),
                    .init(color: TerrainExposure.color(for: 0.25), location: 0.25),
                    .init(color: TerrainExposure.color(for: 0.50), location: 0.50),
                    .init(color: TerrainExposure.color(for: 0.75), location: 0.75),
                    .init(color: TerrainExposure.color(for: 1.00), location: 1.00),
                ],
                startPoint: .leading, endPoint: .trailing
            )
            .frame(height: 8)
            .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 2, style: .continuous).strokeBorder(Color.white.opacity(0.2), lineWidth: 0.5))
            HStack {
                Text("Infossato")
                Spacer()
                Text("Esposto")
                Spacer()
                Text("Picco 360°")
            }
            .font(.system(size: TypeScale.micro)).foregroundStyle(Color.soft)
        }
        .frame(width: 14 * 15)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color(white: 0.09).opacity(0.9))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.lineStrong, lineWidth: 1)))
    }
}

extension SkyBrightness {
    static func color(_ zone: Int) -> Color {
        let c = colors[zone]
        return Color(.sRGB, red: Double(c.0) / 255, green: Double(c.1) / 255, blue: Double(c.2) / 255)
    }
}

/// The zone's colour as on the map.
struct ZoneSwatch: View {
    let zone: Int
    var body: some View {
        RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(SkyBrightness.color(zone))
            .overlay(RoundedRectangle(cornerRadius: 2, style: .continuous).strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5))
            .frame(width: 10, height: 10)
    }
}

/// Sky brightness (and ground elevation) under the pointer, in fixed columns so nothing moves while the pointer does.
struct SkyUnderPointer: View {
    let point: CLLocationCoordinate2D?
    @State private var tick = 0

    private var brightness: SkyBrightness? {
        guard let point else { return nil }
        return LightPollutionAtlas.shared.brightness(latitude: point.latitude, longitude: point.longitude)
    }
    private var elevation: Double? {
        _ = tick
        guard let point else { return nil }
        return TerrainTileStore.shared.elevation(latitude: point.latitude, longitude: point.longitude, fetchIfMissing: true)
    }
    private var zoneText: String { brightness.map { "zona \($0.zoneName)" } ?? "" }
    private var sqmText: String { brightness.map { Fmt.sqm($0.sqm) } ?? "-" }
    private var verdictText: String { brightness?.verdict ?? "" }

    var body: some View {
        ZStack(alignment: .leading) {
            HStack(spacing: 0) {
                ZoneSwatch(zone: brightness?.zone ?? 0).frame(width: 18, alignment: .leading)
                Text(zoneText).foregroundStyle(Color.soft).frame(width: 56, alignment: .leading)
                Text(sqmText).foregroundStyle(Color.strong).frame(width: 40, alignment: .trailing)
                Text(" mag/″²").foregroundStyle(Color.quiet).frame(width: 52, alignment: .leading)
                Text(verdictText).foregroundStyle(Color.soft).frame(width: 112, alignment: .leading).padding(.leading, 6)
                Text(elevation.map { "\(Int($0.rounded())) m" } ?? "")
                    .foregroundStyle(Color.strong).frame(width: 54, alignment: .trailing)
            }
            .opacity(brightness == nil ? 0 : 1)
            // Same capsule, same size: only the words change.
            Text(point == nil ? "Passa sulla mappa per leggere il buio del cielo" : "Fuori dalla zona dell'atlante (Europa)")
                .foregroundStyle(Color.soft)
                .opacity(brightness == nil ? 1 : 0)
        }
        .font(.system(size: TypeScale.small))
        .monospacedDigit()
        .lineLimit(1)
        .frame(width: 344, alignment: .leading)
        .padding(.horizontal, 11)
        .frame(height: 26)
        .viewerCapsule()
        .onReceive(NotificationCenter.default.publisher(for: TerrainTileStore.didUpdateNotification)) { _ in tick &+= 1 }
    }
}

/// The zones from dark to bright, with the zenith brightness at both ends.
struct LightLegend: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 0) {
                ForEach(0..<SkyBrightness.colors.count, id: \.self) { z in
                    Rectangle().fill(SkyBrightness.color(z))
                        .frame(width: 14, height: 8)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 2, style: .continuous).strokeBorder(Color.white.opacity(0.2), lineWidth: 0.5))
            HStack {
                Text("Buio · 22.0")
                Spacer()
                Text("Città · <17.8")
            }
            .font(.system(size: TypeScale.micro)).monospacedDigit().foregroundStyle(Color.soft)
        }
        .frame(width: 14 * 15)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color(white: 0.09).opacity(0.9))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.lineStrong, lineWidth: 1)))
    }
}
