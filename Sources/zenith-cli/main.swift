import CoreGraphics
import Foundation
import ImageIO
import ZenithCore

// zenith-cli selftest [Tests/Fixtures]   compare with Skyfield/DE421 and parse the saved ilMeteo pages
// zenith-cli ilmeteo <comune>            live: resolve and download an ilMeteo forecast
// zenith-cli night <lat> <lon> <target>  visibility of a target tonight
// zenith-cli gear                        cameras and lenses read from Darkroom

let args = CommandLine.arguments.dropFirst()
let iso = ISO8601DateFormatter()
var failures = 0

func check(_ ok: Bool, _ msg: @autoclosure () -> String) {
    if !ok { failures += 1; print("FAIL  " + msg()) }
}

func angle(_ a: Double, _ b: Double) -> Double { var d = abs(a - b).truncatingRemainder(dividingBy: 360); if d > 180 { d = 360 - d }; return d }

func selftest(_ dir: URL) {
    guard let d = try? Data(contentsOf: dir.appendingPathComponent("reference.json")),
          let ref = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { print("no reference.json"); exit(1) }
    guard let catDir = Catalog.defaultDirectory(), let catalog = try? Catalog(directory: catDir) else { print("no catalogue"); exit(1) }
    print("catalogue: \(catalog.stars.count) stars, \(catalog.dsos.count) deep-sky, \(catalog.constellations.count) constellations, \(catalog.targets.count) targets")
    let messier = Set(catalog.dsos.compactMap(\.messier))
    check(messier == Set(1...110), "Messier objects missing: \(Set(1...110).subtracting(messier).sorted())")
    check(catalog.constellations.allSatisfy { !$0.segments.isEmpty }, "constellation without lines")
    check(catalog.search("andromeda").first?.id == "dso-M31", "search andromeda finds the galaxy first")
    check(catalog.search("m31").first?.id == "dso-M31", "search m31 -> \(catalog.search("m31").first?.id ?? "-")")
    check(catalog.search("giove").first?.id == "jupiter", "search giove")
    check(catalog.search("vega").first?.name == "Vega", "search vega")

    // Positions: alt within 0.05° for Sun/Moon/stars, 0.15° for planets (geometric, no refraction).
    var worst: [String: Double] = [:]
    for p in ref["positions"] as? [[String: Any]] ?? [] {
        let obs = Observer(latitude: p["lat"] as! Double, longitude: p["lon"] as! Double, elevation: (p["elev"] as! NSNumber).doubleValue)
        let date = iso.date(from: p["utc"] as! String)!
        let m = SkyMoment(date: date, observer: obs)
        let objs = p["objects"] as! [String: [Double]]
        func cmp(_ name: String, _ h: Horizontal, tol: Double) {
            guard let r = objs[name] else { return }
            let err = max(abs(h.alt - r[0]), r[0] < 85 ? angle(h.az, r[1]) * cos(r[0] * .pi / 180) : 0)
            worst[name] = max(worst[name] ?? 0, err)
            check(err < tol, "\(p["site"]!) \(p["utc"]!) \(name): alt \(h.alt) az \(h.az) vs \(r)")
        }
        cmp("sun", m.sun, tol: 0.03)
        cmp("moon", m.moon.0, tol: 0.05)
        cmp("venus", m.planet(.venus), tol: 0.1)
        cmp("mars", m.planet(.mars), tol: 0.1)
        cmp("jupiter", m.planet(.jupiter), tol: 0.1)
        cmp("saturn", m.planet(.saturn), tol: 0.1)
        cmp("vega", m.horizontal(j2000: Vec3(ra: 18.61565 * 15, dec: 38.78369)), tol: 0.05)
        cmp("m31", m.horizontal(j2000: Vec3(ra: 10.6848, dec: 41.2691)), tol: 0.05)
        cmp("polaris", m.horizontal(j2000: Vec3(ra: 2.52975 * 15, dec: 89.26411)), tol: 0.05)
        let illum = Moon.illumination(jd: AstroTime.jd(date)).fraction
        let ri = (p["moonIllum"] as! NSNumber).doubleValue
        worst["moonIllum"] = max(worst["moonIllum"] ?? 0, abs(illum - ri))
        check(abs(illum - ri) < 0.005, "moon illumination \(illum) vs \(ri)")
    }
    print("worst position errors (°): " + worst.sorted { $0.key < $1.key }.map { "\($0.key) \(String(format: "%.4f", $0.value))" }.joined(separator: ", "))

    // Events: within 2 minutes.
    var worstEvent = 0.0
    for e in ref["events"] as? [[String: Any]] ?? [] {
        let obs = Observer(latitude: e["lat"] as! Double, longitude: e["lon"] as! Double, elevation: (e["elev"] as! NSNumber).doubleValue)
        let from = iso.date(from: e["from"] as! String)!, to = iso.date(from: e["to"] as! String)!
        let mine = Planner.events(observer: obs, from: from, to: to)
        for item in e["list"] as! [[String]] {
            let kind: SkyEvent.Kind? = switch item[0] {
            case "sunrise": .sunrise
            case "sunset": .sunset
            case "moonrise": .moonrise
            case "moonset": .moonset
            case "twilight civil->nautical": .blueEnd
            case "twilight nautical->civil": .blueStart
            case "twilight nautical->astro": .nauticalDusk
            case "twilight astro->nautical": .nauticalDawn
            case "twilight astro->night": .astroDusk
            case "twilight night->astro": .astroDawn
            default: nil
            }
            guard let kind else { continue }
            let t = iso.date(from: item[1])!
            let best = mine.filter { $0.kind == kind }.map { abs($0.date.timeIntervalSince(t)) }.min() ?? .infinity
            worstEvent = max(worstEvent, best)
            check(best < 120, "\(e["site"]!) \(item[0]) \(item[1]): off by \(Int(best)) s")
        }
    }
    print("worst event error: \(Int(worstEvent)) s")

    // Moon phases: within 15 minutes.
    let phases = Planner.moonPhases(after: iso.date(from: "2026-12-01T00:00:00Z")!, count: 10)
    var worstPhase = 0.0
    for p in ref["phases"] as? [[Any]] ?? [] {
        let k = (p[0] as! NSNumber).intValue, t = iso.date(from: p[1] as! String)!
        guard t > iso.date(from: "2026-12-01T00:00:00Z")! else { continue }
        let best = phases.filter { $0.kind.rawValue == k }.map { abs($0.date.timeIntervalSince(t)) }.min() ?? .infinity
        if best < 86400 * 3 { worstPhase = max(worstPhase, best) }
        check(best < 900 || t > phases.last!.date, "phase \(k) \(p[1]): off by \(Int(best)) s")
    }
    print("worst moon phase error: \(Int(worstPhase)) s")

    // ilMeteo pages.
    for (f, minRows) in [("ilmeteo-oggi.html", 10), ("ilmeteo-domani.html", 24), ("ilmeteo-6.html", 24)] {
        let html = (try? String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8)) ?? ""
        let hours = ILMeteo.parse(html)
        check(hours.count >= minRows, "\(f): \(hours.count) hours")
        check(hours.allSatisfy { $0.symbol > 0 && $0.temperature != nil && $0.humidity != nil }, "\(f): incomplete rows")
        check(zip(hours, hours.dropFirst()).allSatisfy { $0.date < $1.date }, "\(f): not in order")
        if let h = hours.first { print("\(f): \(hours.count) hours, first \(h.date) \(h.sky.italian) \(h.temperature ?? 0)° \(h.windDirection) \(h.windKmh ?? -1) km/h UR \(h.humidity ?? -1)% vis \(h.visibility)") }
    }
    check(ILMeteo.choose(["Sant'anna (VC)", "Sant'Anna (CT)", "Sant'Anna di Valdieri (CN)"], name: "Sant'Anna", province: "CT") == "Sant'Anna (CT)", "ilMeteo choose province")

    check(DarkroomGear.lens(name: "Tamron 28-75mm f/2.8 Di III VXD G2") == Lens(name: "Tamron 28-75mm f/2.8 Di III VXD G2", minFocal: 28, maxFocal: 75, maxAperture: 2.8), "lens parse")
    let cam = DarkroomGear.camera(name: "Sony A7 IV", intro: "con sensore FF (1.0x) da 33 megapixels , prodotta")
    check(cam.megapixels == 33 && abs(cam.width - 35.9) < 0.01, "camera parse \(cam)")

    // The chart's "Notte" band: exactly where the Sun is below -18° (no sunlight), edges on the verified events.
    do {
        let o = Observer(latitude: 45.4642, longitude: 9.19, elevation: 120)
        let start = Date(timeIntervalSince1970: 1_796_990_400) // 2026-12-11 11:00 UTC, noon in Milan
        let end = start.addingTimeInterval(86400)
        let sun = Planner.samples(.sun, observer: o, from: start, to: end)
        let ev = Planner.events(observer: o, from: start, to: end)
        let night = LightPhase.bands(sun).filter { $0.phase == .night }
        let dusk = ev.first { $0.kind == .astroDusk }!.date, dawn = ev.first { $0.kind == .astroDawn }!.date
        check(night.count == 1, "one night band, got \(night.count)")
        if let n = night.first {
            let e1 = abs(n.from.timeIntervalSince(dusk)), e2 = abs(n.to.timeIntervalSince(dawn))
            print(String(format: "night band edges vs events: %.0f s, %.0f s", e1, e2))
            check(e1 < 20 && e2 < 20, "night band edges")
            // Inside the band the Sun is below -18° at every minute.
            var worst = -90.0
            for t in stride(from: n.from.timeIntervalSince1970 + 30, to: n.to.timeIntervalSince1970 - 30, by: 60) {
                worst = max(worst, SkyMoment(date: Date(timeIntervalSince1970: t), observer: o).sun.alt)
            }
            print(String(format: "highest Sun inside the night band: %.3f°", worst))
            check(worst < -18, "sun below -18 in night band")
        }
    }

    // Light pollution: the same points read by the atlas's own web page (scripts decode in Python).
    do {
        let lp = LightPollutionAtlas.shared
        check(lp.isAvailable, "light pollution data bundled")
        for (name, lat, lon, sqm, zone) in [("Milano", 45.4642, 9.19, 17.5547, "7b"), ("Valdieri", 44.277, 7.396, 20.9598, "4a"),
                                            ("Sant'Anna di Valdieri", 44.249, 7.326, 21.2814, "3b"), ("Monza", 45.58, 9.27, 17.9904, "7a")] {
            guard let b = lp.brightness(latitude: lat, longitude: lon) else { check(false, "light pollution at \(name)"); continue }
            print(String(format: "sky at %@: %.4f mag/arcsec², zone %@", name, b.sqm, b.zoneName))
            check(abs(b.sqm - sqm) < 0.001 && b.zoneName == zone, "light pollution at \(name)")
        }
        check(lp.brightness(latitude: 40.7, longitude: -74.0) == nil, "outside the region: no value")
    }

    // Terrain 360° horizon openness: verify valley < slope < plain < hill < peak, and flat sea = transparent.
    do {
        let pad = 40
        let side = TerrainOpenness.tileSide
        let fullW = side + 2 * pad
        let cx = side / 2 + pad, cy = side / 2 + pad
        func grid(_ f: (Double, Double) -> Double) -> [Float] {
            var out = [Float](repeating: 0, count: fullW * fullW)
            for y in 0..<fullW {
                for x in 0..<fullW {
                    out[y * fullW + x] = Float(f(Double(x - cx), Double(y - cy)))
                }
            }
            return out
        }
        let mpp = 50.0
        // Sharp conical peak: 1500 m summit dropping 15 m per pixel (~16.7° slope all around).
        let peak = TerrainOpenness.computeGrid(padded: grid { dx, dy in max(100, 1500 - hypot(dx, dy) * 15) }, pad: pad, metersPerPixel: mpp, maxRadius: 36)
        // Flat-topped panoramic mountaintop (250 m wide meadow at 1500 m dropping steeply around it).
        let plateauPeak = TerrainOpenness.computeGrid(padded: grid { dx, dy in max(100, 1500 - max(0, hypot(dx, dy) - 5) * 16) }, pad: pad, metersPerPixel: mpp, maxRadius: 36)
        // Gentle hilltop: 400 m dropping 2.5 m per pixel (~2.9° all around).
        let hill = TerrainOpenness.computeGrid(padded: grid { dx, dy in max(100, 400 - hypot(dx, dy) * 2.5) }, pad: pad, metersPerPixel: mpp, maxRadius: 36)
        // Flat plain at 120 m.
        let plain = TerrainOpenness.computeGrid(padded: grid { _, _ in 120 }, pad: pad, metersPerPixel: mpp, maxRadius: 36)
        // Steep constant mountainside (half blocked uphill, half open downhill): must NOT look like a 360° peak.
        let slope = TerrainOpenness.computeGrid(padded: grid { dx, _ in 1000 + dx * 12 }, pad: pad, metersPerPixel: mpp, maxRadius: 36)
        // Deep bowl/valley: 500 m bottom rising 15 m per pixel all around.
        let valley = TerrainOpenness.computeGrid(padded: grid { dx, dy in 500 + hypot(dx, dy) * 15 }, pad: pad, metersPerPixel: mpp, maxRadius: 36)
        // Flat ocean at 0 m -> transparent (-1).
        let sea = TerrainOpenness.computeGrid(padded: grid { _, _ in 0 }, pad: pad, metersPerPixel: mpp, maxRadius: 36)

        let midIdx = (OpennessTile.intervals / 2) * OpennessTile.side + (OpennessTile.intervals / 2)
        let (sPeak, sPlateau, sHill, sPlain, sSlope, sValley, sSea) = (peak.scores[midIdx], plateauPeak.scores[midIdx], hill.scores[midIdx], plain.scores[midIdx], slope.scores[midIdx], valley.scores[midIdx], sea.scores[midIdx])
        print(String(format: "terrain openness: valley %.2f, slope %.2f, plain %.2f, hill %.2f, plateauPeak %.2f, peak %.2f, sea %.1f", sValley, sSlope, sPlain, sHill, sPlateau, sPeak, sSea))
        check(sValley < 0.05, "valley should be sunken (~0), got \(sValley)")
        check(sSlope < 0.15, "half-blocked slope should not score high, got \(sSlope)")
        check(abs(sPlain - 0.18) < 0.05, "flat plain ~0.18, got \(sPlain)")
        check(sHill > 0.42 && sHill < 0.72, "gentle hill should be yellow (~0.5), got \(sHill)")
        check(sPlateau > 0.80, "flat-topped panoramic summit should be orange-red (>0.8), got \(sPlateau)")
        check(sPeak > 0.90, "360° peak should be red (>0.9), got \(sPeak)")
        check(sSea < 0, "flat ocean should be transparent (-1), got \(sSea)")

        // Tile boundary continuity: a ridge crossing the vertical border between tile X and X+1 must match bit-for-bit.
        func ridgeWorld(_ wx: Int, _ wy: Int) -> Float {
            Float(max(200.0, 1400.0 - abs(Double(wx) - 256.0 - Double(wy - 128) * 0.4) * 12.0))
        }
        func samplePadded(tileX0: Int) -> [Float] {
            var out = [Float](repeating: 0, count: fullW * fullW)
            for fy in 0..<fullW {
                for fx in 0..<fullW {
                    out[fy * fullW + fx] = ridgeWorld(tileX0 + fx - pad, fy - pad)
                }
            }
            return out
        }
        let leftTile = TerrainOpenness.computeGrid(padded: samplePadded(tileX0: 0), pad: pad, metersPerPixel: mpp, maxRadius: 36, tileZ: 12, tileY: 1450)
        let rightTile = TerrainOpenness.computeGrid(padded: samplePadded(tileX0: 256), pad: pad, metersPerPixel: mpp, maxRadius: 36, tileZ: 12, tileY: 1450)
        var maxSeamDiff: Float = 0
        for oy in 0..<OpennessTile.side {
            let l = leftTile.scores[oy * OpennessTile.side + OpennessTile.intervals]
            let r = rightTile.scores[oy * OpennessTile.side + 0]
            maxSeamDiff = max(maxSeamDiff, abs(l - r))
        }
        print(String(format: "terrain tile boundary max seam diff: %.6f", maxSeamDiff))
        check(maxSeamDiff < 1e-6, "vertical tile boundary must be seamless, got diff \(maxSeamDiff)")

        // FastPNG round-trip check via ImageIO + timing check.
        var pixels = [UInt32](repeating: 0, count: 256 * 256)
        for i in 0..<pixels.count {
            let r = UInt32(i & 0xFF), g = UInt32((i >> 8) & 0xFF), b: UInt32 = 173, a: UInt32 = (i % 7 == 0) ? 0 : 255
            pixels[i] = r | (g << 8) | (b << 16) | (a << 24)
        }
        let t0 = Date()
        let png = FastPNG.encode(rgba: pixels, width: 256, height: 256)
        let pngMs = Date().timeIntervalSince(t0) * 1000
        let decodedOK: Bool = {
            guard let src = CGImageSourceCreateWithData(png as CFData, nil),
                  let img = CGImageSourceCreateImageAtIndex(src, 0, nil),
                  img.width == 256, img.height == 256 else { return false }
            var out = [UInt8](repeating: 0, count: 256 * 256 * 4)
            let ok = out.withUnsafeMutableBytes { buf -> Bool in
                guard let ctx = CGContext(data: buf.baseAddress, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 256 * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
                ctx.draw(img, in: CGRect(x: 0, y: 0, width: 256, height: 256))
                return true
            }
            guard ok else { return false }
            for i in [0, 1, 255, 1025, 65535] {
                let p = pixels[i]
                let a = UInt8((p >> 24) & 0xFF)
                let er = a == 0 ? 0 : UInt8(p & 0xFF)
                let eg = a == 0 ? 0 : UInt8((p >> 8) & 0xFF)
                let eb = a == 0 ? 0 : UInt8((p >> 16) & 0xFF)
                if out[i * 4] != er || out[i * 4 + 1] != eg || out[i * 4 + 2] != eb || out[i * 4 + 3] != a { return false }
            }
            return true
        }()
        print(String(format: "FastPNG 256x256: %d bytes in %.2f ms (valid=%@)", png.count, pngMs, decodedOK ? "true" : "false"))
        check(decodedOK, "FastPNG round-trip decode")
    }

    print(failures == 0 ? "selftest OK" : "selftest: \(failures) failures")
    exit(failures == 0 ? 0 : 1)
}

switch args.first {
case "selftest":
    selftest(URL(fileURLWithPath: args.dropFirst().first ?? "Tests/Fixtures"))
case "ilmeteo":
    let name = args.dropFirst().joined(separator: " ")
    let sem = DispatchSemaphore(value: 0)
    Task.detached {
        do {
            let s = try await ILMeteo.suggest(name)
            print("suggestions:", s)
            guard let c = ILMeteo.choose(s, name: name, province: nil) else { print("none"); sem.signal(); return }
            let page = try await ILMeteo.pageURL(for: c)
            let f = try await ILMeteo.forecast(comune: c, page: page)
            print(c, page, f.hours.count, "hours")
            for h in f.hours.prefix(30) { print(h.date, h.symbol, h.sky.italian, h.temperature ?? 0, h.windDirection, h.windKmh ?? 0, h.humidity ?? 0, h.visibility, h.precipitation) }
        } catch { print("error:", error) }
        sem.signal()
    }
    sem.wait()
case "bench-outlook":
    let o = Observer(latitude: 45.46, longitude: 9.19, elevation: 120), tz = TimeZone(identifier: "Europe/Rome")!
    let t0 = Date()
    for i in 0..<30 { _ = NightOutlook(date: Date().addingTimeInterval(Double(i) * 86400), observer: o, tz: tz) }
    print(String(format: "NightOutlook: %.1f ms each", Date().timeIntervalSince(t0) * 1000 / 30))
case "parse":
    // parse <page.html>...: the hours ilMeteo pages give (offline check of the parser)
    for f in args.dropFirst() {
        let hours = ILMeteo.parse((try? String(contentsOfFile: f, encoding: .utf8)) ?? "")
        print(f, hours.count, "hours", hours.first.map { "\($0.date)" } ?? "-", hours.last.map { "\($0.date)" } ?? "-")
        let unknown = Set(hours.filter { $0.sky.italian.isEmpty || $0.sky.italian == "?" }.map(\.symbol))
        if !unknown.isEmpty { print("  unknown symbols:", unknown.sorted()) }
        for h in hours.prefix(3) { print("  ", h.date, h.symbol, h.sky.italian, h.temperature ?? .nan, h.windDirection, h.windKmh ?? -1, h.humidity ?? -1, h.visibility, h.precipitation) }
    }
case "night":
    let a = Array(args)
    let obs = Observer(latitude: Double(a[1])!, longitude: Double(a[2])!)
    let catalog = try! Catalog(directory: Catalog.defaultDirectory()!)
    let t = catalog.search(a[3...].joined(separator: " ")).first!
    let v = NightVisibility(target: t, observer: obs, night: Date(), tz: .current)
    print(t.name, v.verdict.italian, "visible", Int(v.visibleDuration / 60), "min", v.best.map { "best \($0.date) alt \($0.pos.alt) az \($0.pos.az)" } ?? "")
    for e in Planner.events(observer: obs, from: Planner.midday(Date(), tz: .current), to: Planner.midday(Date(), tz: .current).addingTimeInterval(86400)) {
        print(e.date, e.title, e.azimuth.map { String(format: "%.0f°", $0) } ?? "")
    }
case "gear":
    let g = DarkroomGear.load()
    for c in g.cameras { print(c, "pitch", c.pixelPitch) }
    for l in g.lenses { print(l) }
default:
    print("usage: zenith-cli selftest|ilmeteo <comune>|night <lat> <lon> <target>|gear")
}
