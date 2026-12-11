import AppKit
import MapKit
import SwiftUI
import ZenithCore

// The map of the Places page: an MKMapView, because the SwiftUI map cannot draw a tile overlay
// and always zooms on a double click. Here a double click only moves the pin.

struct PlaceMap: NSViewRepresentable {
    let placeID: UUID
    let coordinate: CLLocationCoordinate2D
    let showLight: Bool
    var onDoubleClick: (CLLocationCoordinate2D) -> Void
    var onHover: (CLLocationCoordinate2D?) -> Void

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
        map.onHover = onHover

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

        if showLight, c.overlay == nil {
            let o = LightPollutionOverlay()
            map.addOverlay(o, level: .aboveRoads)
            c.overlay = o
        } else if !showLight, let o = c.overlay {
            map.removeOverlay(o)
            c.overlay = nil
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        let pin = MKPointAnnotation()
        var placeID: UUID?
        var expected: CLLocationCoordinate2D?
        var overlay: LightPollutionOverlay?

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let t = overlay as? MKTileOverlay {
                let r = MKTileOverlayRenderer(tileOverlay: t)
                r.alpha = 0.6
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
    private static let queue = DispatchQueue(label: "zenith.lightpollution", qos: .userInitiated, attributes: .concurrent)
    /// Premultiplied RGBA for each zone.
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
    private static let cache: NSCache<NSString, NSData> = { let c = NSCache<NSString, NSData>(); c.countLimit = 400; return c }()

    override func loadTile(at path: MKTileOverlayPath, result: @escaping (Data?, Error?) -> Void) {
        let key = "\(path.z)/\(path.x)/\(path.y)" as NSString
        if let d = Self.cache.object(forKey: key) { result(d as Data, nil); return }
        Self.queue.async {
            let d = Self.render(path)
            if let d { Self.cache.setObject(d as NSData, forKey: key) }
            result(d, nil)
        }
    }

    static func render(_ path: MKTileOverlayPath) -> Data? {
        // Retina resolution only when zoomed out: from zoom 8 one atlas cell already covers more than a
        // pixel of a 256 px tile, and the zones are flat colours, so the double size only costs four times the work.
        let size = path.z <= 7 ? Int(256 * max(1, path.contentScaleFactor)) : 256
        let n = Double(1 << path.z)
        var pixels = [UInt32](repeating: 0, count: size * size)
        let atlas = LightPollutionAtlas.shared
        var any = false
        // Latitude depends on the row only, longitude on the column only.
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
        let data = pixels.withUnsafeMutableBytes { buf -> Data? in
            guard let ctx = CGContext(data: buf.baseAddress, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                  let image = ctx.makeImage() else { return nil }
            let rep = NSBitmapImageRep(cgImage: image)
            return rep.representation(using: .png, properties: [:])
        }
        return data
    }
}

// MARK: Pieces laid over the map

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

/// Sky brightness under the pointer, in fixed columns so nothing moves while the pointer does.
struct SkyUnderPointer: View {
    let point: CLLocationCoordinate2D?

    private var brightness: SkyBrightness? {
        guard let point else { return nil }
        return LightPollutionAtlas.shared.brightness(latitude: point.latitude, longitude: point.longitude)
    }
    private var zoneText: String { brightness.map { "zona \($0.zoneName)" } ?? "" }
    private var sqmText: String { brightness.map { Fmt.sqm($0.sqm) } ?? "-" }
    private var verdictText: String { brightness?.verdict ?? "" }

    var body: some View {
        ZStack(alignment: .leading) {
            HStack(spacing: 0) {
                ZoneSwatch(zone: brightness?.zone ?? 0).frame(width: 18, alignment: .leading)
                Text(zoneText).foregroundStyle(Color.soft).frame(width: 58, alignment: .leading)
                Text(sqmText).foregroundStyle(Color.strong).frame(width: 40, alignment: .trailing)
                Text(" mag/″²").foregroundStyle(Color.quiet).frame(width: 52, alignment: .leading)
                Text(verdictText).foregroundStyle(Color.soft).frame(width: 124, alignment: .leading).padding(.leading, 8)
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
        .frame(width: 300, alignment: .leading)
        .padding(.horizontal, 11)
        .frame(height: 26)
        .viewerCapsule()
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
