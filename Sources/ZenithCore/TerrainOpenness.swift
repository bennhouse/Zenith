import CoreGraphics
import Foundation
import ImageIO

// Topographic 360° horizon openness (peaks, ridges, unobstructed hills vs sunken valleys)
// computed from AWS Open Data Mapzen Terrarium DEM tiles (global Web Mercator PNG, no API key).
// Formula: elevation_m = (R * 256 + G + B / 256) - 32768.

/// Exposure / horizon openness sample at a geographic point.
public struct TerrainExposure: Equatable, Sendable {
    /// Ground elevation in metres.
    public let elevation: Double
    /// Effective mean horizon elevation angle across 16 azimuths (degrees; negative = unobstructed drop-off, positive = obstructed).
    public let horizonAngle: Double
    /// Normalized 0...1 score: 0 = sunken/obstructed (white), 0.5 = moderately exposed (yellow), 1 = unobstructed 360° peak (red).
    public let score: Double

    public init(elevation: Double, horizonAngle: Double) {
        self.elevation = elevation
        self.horizonAngle = horizonAngle
        self.score = Self.score(from: horizonAngle)
    }

    /// Maps effective mean horizon angle (degrees) to 0...1.
    /// +6° or more -> 0.0 (infossato), 0° -> 0.18 (pianura), -2.5° -> 0.50 (leggermente esposto),
    /// -6° -> 0.80 (crinale/collina esposta), -11° or less -> 1.0 (picco a 360°).
    public static func score(from effDeg: Double) -> Double {
        if effDeg >= 6 { return 0 }
        if effDeg >= 0 { return 0.18 * (1 - effDeg / 6) }
        if effDeg >= -2.5 { return 0.18 + 0.32 * (-effDeg / 2.5) }
        if effDeg >= -6.0 { return 0.50 + 0.30 * ((-effDeg - 2.5) / 3.5) }
        if effDeg >= -11.0 { return 0.80 + 0.20 * ((-effDeg - 6.0) / 5.0) }
        return 1.0
    }

    /// sRGB (0-255) gradient from neutral white (0) -> warm yellow (0.5) -> vivid red (1.0).
    public static func rgb(for score: Double) -> (UInt8, UInt8, UInt8) {
        let s = min(max(score, 0), 1)
        let stops: [(Double, Double, Double, Double)] = [
            (0.00, 242, 242, 240), // bianco neutro (infossato)
            (0.25, 250, 245, 222), // bianco caldo (pianura)
            (0.50, 248, 212,  58), // giallo (leggermente esposto)
            (0.75, 238, 122,  36), // arancio intenso (crinale / collina esposta)
            (1.00, 214,  38,  34), // rosso (picco / vista a 360°)
        ]
        var i = 0
        while i < stops.count - 2 && s > stops[i + 1].0 { i += 1 }
        let a = stops[i], b = stops[i + 1]
        let t = (s - a.0) / (b.0 - a.0)
        func lerp(_ x: Double, _ y: Double) -> UInt8 { UInt8((x + (y - x) * t).rounded()) }
        return (lerp(a.1, b.1), lerp(a.2, b.2), lerp(a.3, b.3))
    }

    public var verdict: String {
        switch score {
        case ..<0.14: return "Punto infossato"
        case ..<0.30: return "Pianura / aperto"
        case ..<0.55: return "Leggermente esposto"
        case ..<0.80: return "Rilievo esposto"
        default: return "Picco · vista a 360°"
        }
    }
}

/// Computed 129×129 openness tile (covering normalized [0, 1] inclusive so adjacent tiles share identical
/// boundary samples and interpolate seamlessly at any zoom level).
public struct OpennessTile: Sendable {
    public static let intervals = 128
    public static let side = 129
    public let scores: [Float]
    public let angles: [Float]
    public init(scores: [Float], angles: [Float]) { self.scores = scores; self.angles = angles }
}

/// Computes 360° topographic horizon openness on a 256×256 elevation tile padded with its 8 neighbours.
public enum TerrainOpenness {
    public static let tileSide = 256
    public static let maxDEMZoom = 12
    public static let minDEMZoom = 5

    /// 16 azimuth unit vectors around 360° (every 22.5°).
    private static let rays: [(dx: Float, dy: Float)] = (0..<16).map { i in
        let a = Float(i) * (.pi / 8)
        return (cos(a), sin(a))
    }

    /// Radial step distances (pixels) along each ray: dense nearby, log-spaced farther out.
    /// Starts at r = 2 to suppress single-pixel DEM noise/buildings on flat plains.
    private static func radialSteps(maxRadius: Int) -> [Float] {
        let all: [Int] = [2, 3, 4, 5, 6, 8, 10, 13, 16, 20, 25, 31, 38, 46]
        return all.filter { $0 <= maxRadius }.map(Float.init)
    }

    /// Search radius in pixels for a given DEM zoom level (covers ~1.3 km at z12 up to ~15 km at z8).
    public static func searchRadius(forZoom z: Int) -> Int {
        switch z {
        case ...8: return 30
        case 9: return 34
        case 10: return 38
        case 11: return 42
        default: return 46
        }
    }

    /// Precomputed 16×N integer ray-step offsets for fast zero-float-rounding ray marching.
    private static func precomputeOffsets(steps: [Float], fullW: Int) -> [[Int]] {
        rays.map { ray in
            steps.map { r in
                let dx = Int((ray.dx * r).rounded())
                let dy = Int((ray.dy * r).rounded())
                return dy * fullW + dx
            }
        }
    }

    /// Computes normalized openness scores (0...1, or -1 for open sea) and horizon angles on a `129×129` grid
    /// spanning `px = 0...256`, `py = 0...256` (so adjacent tiles share exact boundary samples).
    /// `padded` must be `(256 + 2*pad) × (256 + 2*pad)` elevation values in metres (row-major, north = row 0).
    /// Provide either a constant `metersPerPixel` (for synthetic tests) or `(z, y)` for exact per-row Mercator scale.
    public static func computeGrid(padded: [Float], pad: Int, metersPerPixel: Double, maxRadius: Int,
                                   tileZ: Int? = nil, tileY: Int? = nil) -> OpennessTile {
        let fullW = tileSide + 2 * pad
        let steps = radialSteps(maxRadius: min(maxRadius, pad - 2))
        let stepCount = steps.count
        let rayOffsets = precomputeOffsets(steps: steps, fullW: fullW)
        let outSide = OpennessTile.side // 129×129 (step 2 px from 0 through 256 inclusive)
        var scores = [Float](repeating: -1, count: outSide * outSide)
        var angles = [Float](repeating: 0, count: outSide * outSide)
        let radToDeg: Float = 180 / .pi
        let invStepCount = 1.0 / Float(stepCount)
        var invDist = [Float](repeating: 0, count: stepCount)
        var curvDrop = [Float](repeating: 0, count: stepCount)

        padded.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            for oy in 0..<outSide {
                let localY = oy * 2
                let py = localY + pad
                let rowMpp: Float
                if let z = tileZ, let ty = tileY {
                    rowMpp = Float(max(Self.metersPerPixel(z: z, y: Double(ty) + Double(localY) / Double(tileSide)), 1))
                } else {
                    rowMpp = Float(max(metersPerPixel, 1))
                }
                for si in 0..<stepCount {
                    let d = steps[si] * rowMpp
                    invDist[si] = 1 / d
                    curvDrop[si] = (d * d) / 12_742_000.0
                }
                let rowBase = py * fullW
                for ox in 0..<outSide {
                    let px = ox * 2 + pad
                    let centerIdx = rowBase + px
                    // Light 3×3 smoothed centre elevation so 1-pixel DEM jitter doesn't create false peaks.
                    let rowAbove = centerIdx - fullW
                    let rowBelow = centerIdx + fullW
                    let z0 = (base[centerIdx] * 4
                              + base[centerIdx - 1] + base[centerIdx + 1]
                              + base[rowAbove] + base[rowBelow]
                              + (base[rowAbove - 1] + base[rowAbove + 1] + base[rowBelow - 1] + base[rowBelow + 1]) * 0.5) * 0.1

                    var posAngleSum: Float = 0
                    var downAngleSum: Float = 0
                    var minSample: Float = z0
                    var maxSample: Float = z0

                    for rIdx in 0..<16 {
                        let offs = rayOffsets[rIdx]
                        var maxPosSlope: Float = 0
                        var downSlopeSum: Float = 0
                        for si in 0..<stepCount {
                            let zs = base[centerIdx + offs[si]]
                            if zs < minSample { minSample = zs }
                            if zs > maxSample { maxSample = zs }
                            let slope = (zs - z0 - curvDrop[si]) * invDist[si]
                            if slope > maxPosSlope { maxPosSlope = slope }
                            if slope < 0 { downSlopeSum -= slope }
                        }
                        if maxPosSlope > 0 { posAngleSum += atan(maxPosSlope) * radToDeg }
                        if downSlopeSum > 0 { downAngleSum += atan(downSlopeSum * invStepCount) * radToDeg }
                    }

                    let idx = oy * outSide + ox
                    // Flat open sea (elevation ~ 0 m and flat surroundings): transparent.
                    if z0 <= 0.3 && (maxSample - minSample) < 0.8 {
                        scores[idx] = -1
                        angles[idx] = 0
                        continue
                    }

                    // Positive horizon obstructions are weighted heavier than downward drop-offs so
                    // half-blocked slopes and valley-floor knolls never masquerade as 360° peaks.
                    let effDeg = Double((posAngleSum * 1.8 - downAngleSum) / 16.0)
                    angles[idx] = Float(effDeg)
                    scores[idx] = Float(TerrainExposure.score(from: effDeg))
                }
            }
        }
        return OpennessTile(scores: scores, angles: angles)
    }

    /// Evaluates exact `TerrainExposure` at one padded pixel `(px, py)` inside `padded`.
    public static func evaluatePoint(padded: [Float], pad: Int, px: Int, py: Int, metersPerPixel: Double, maxRadius: Int) -> TerrainExposure {
        let fullW = tileSide + 2 * pad
        let cx = px + pad, cy = py + pad
        let steps = radialSteps(maxRadius: min(maxRadius, pad - 1))
        let mpp = Float(max(metersPerPixel, 1))
        let radToDeg: Float = 180 / .pi
        let invStepCount = 1.0 / Float(steps.count)
        let z0 = padded[cy * fullW + cx]
        var posAngleSum: Float = 0
        var downAngleSum: Float = 0
        for ray in rays {
            var maxPosSlope: Float = 0
            var downSlopeSum: Float = 0
            for r in steps {
                let d = r * mpp
                let sx = Int((Float(cx) + ray.dx * r).rounded())
                let sy = Int((Float(cy) + ray.dy * r).rounded())
                let zs = padded[sy * fullW + sx]
                let slope = (zs - z0 - (d * d) / 12_742_000.0) / d
                if slope > maxPosSlope { maxPosSlope = slope }
                if slope < 0 { downSlopeSum += -slope }
            }
            posAngleSum += atan(maxPosSlope) * radToDeg
            downAngleSum += atan(downSlopeSum * invStepCount) * radToDeg
        }
        return TerrainExposure(elevation: Double(z0), horizonAngle: Double((posAngleSum * 1.8 - downAngleSum) / 16.0))
    }

    /// Ground resolution in metres per pixel at a fractional Web Mercator tile y coordinate.
    public static func metersPerPixel(z: Int, y: Double) -> Double {
        let n = Double(1 << z)
        let fy = y / n
        let latRad = atan(sinh(Double.pi * (1 - 2 * fy)))
        return 156_543.03392 * cos(latRad) / n
    }

    public static func metersPerPixel(z: Int, y: Int) -> Double {
        metersPerPixel(z: z, y: Double(y) + 0.5)
    }

    /// Decodes a 256×256 Terrarium PNG into 65,536 elevation floats (metres).
    public static func decodeTerrariumPNG(_ data: Data) -> [Float]? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let w = img.width, h = img.height
        guard w == tileSide, h == tileSide else { return nil }
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let ok = rgba.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        var elev = [Float](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            let r = Float(rgba[i * 4])
            let g = Float(rgba[i * 4 + 1])
            let b = Float(rgba[i * 4 + 2])
            elev[i] = (r * 256.0 + g + b / 256.0) - 32768.0
        }
        return elev
    }
}

/// Fetches, decodes, coalesces, and caches Terrarium elevation tiles (memory + disk cache).
public final class TerrainTileStore: @unchecked Sendable {
    public static let shared = TerrainTileStore()

    public struct TileKey: Hashable, Sendable {
        public let z: Int, x: Int, y: Int
        public init(z: Int, x: Int, y: Int) { self.z = z; self.x = x; self.y = y }
    }

    private final class ElevBox: NSObject {
        let values: [Float]
        init(_ values: [Float]) { self.values = values }
    }

    private final class OpennessBox: NSObject {
        let tile: OpennessTile
        init(_ tile: OpennessTile) { self.tile = tile }
    }

    private let lock = NSLock()
    private let demCache: NSCache<NSString, ElevBox> = { let c = NSCache<NSString, ElevBox>(); c.countLimit = 600; return c }()
    private let opennessCache: NSCache<NSString, OpennessBox> = { let c = NSCache<NSString, OpennessBox>(); c.countLimit = 400; return c }()
    private var inFlightDEM: [TileKey: [([Float]?) -> Void]] = [:]
    private var inFlightOpenness: [TileKey: [(OpennessTile?, Bool) -> Void]] = [:]
    private var notifyPending = false
    private let diskDir: URL
    private let session: URLSession
    /// Bounded worker queue so DEM decode & ray-marching never starve the main thread / MapKit Metal renderer.
    private let workQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "zenith.terrain.work"
        q.qualityOfService = .userInitiated
        q.maxConcurrentOperationCount = max(2, min(4, ProcessInfo.processInfo.activeProcessorCount - 2))
        return q
    }()

    /// Posted on the main thread (throttled) when new DEM/openness tiles arrive, so hover readouts refresh live.
    public static let didUpdateNotification = Notification.Name("ZenithTerrainTileDidUpdate")

    private func scheduleUpdateNotification() {
        lock.lock()
        if notifyPending { lock.unlock(); return }
        notifyPending = true
        lock.unlock()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.notifyPending = false
            self.lock.unlock()
            NotificationCenter.default.post(name: Self.didUpdateNotification, object: nil)
        }
    }

    private init() {
        if let custom = ProcessInfo.processInfo.environment["ZENITH_DEM_DIR"] {
            diskDir = URL(fileURLWithPath: custom)
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            diskDir = caches.appendingPathComponent("Zenith/terrarium", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: diskDir, withIntermediateDirectories: true)
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 12
        cfg.httpMaximumConnectionsPerHost = 12
        cfg.requestCachePolicy = .returnCacheDataElseLoad
        session = URLSession(configuration: cfg)
    }

    /// Fetches one 256×256 elevation tile (from RAM, disk cache, or AWS S3), coalescing concurrent requests.
    public func demTile(_ key: TileKey, completion: @escaping @Sendable ([Float]?) -> Void) {
        let n = 1 << key.z
        guard key.y >= 0 && key.y < n else { completion(nil); return }
        let wx = ((key.x % n) + n) % n
        let normKey = TileKey(z: key.z, x: wx, y: key.y)
        let keyStr = "\(normKey.z)/\(normKey.x)/\(normKey.y)"

        if let box = demCache.object(forKey: keyStr as NSString) {
            completion(box.values)
            return
        }

        lock.lock()
        if inFlightDEM[normKey] != nil {
            inFlightDEM[normKey]?.append(completion)
            lock.unlock()
            return
        }
        inFlightDEM[normKey] = [completion]
        lock.unlock()

        let finish: @Sendable ([Float]?) -> Void = { [weak self] values in
            guard let self else { return }
            if let values {
                self.demCache.setObject(ElevBox(values), forKey: keyStr as NSString)
                self.scheduleUpdateNotification()
            }
            self.lock.lock()
            let callbacks = self.inFlightDEM.removeValue(forKey: normKey) ?? []
            self.lock.unlock()
            for cb in callbacks { cb(values) }
        }

        let fileURL = diskDir.appendingPathComponent("\(normKey.z)_\(normKey.x)_\(normKey.y).png")
        // Always perform disk I/O and PNG decode off the calling thread (never stall main thread or MapKit).
        workQueue.addOperation { [weak self] in
            guard let self else { finish(nil); return }
            if let local = try? Data(contentsOf: fileURL), let elev = TerrainOpenness.decodeTerrariumPNG(local) {
                finish(elev)
                return
            }
            guard let url = URL(string: "https://s3.amazonaws.com/elevation-tiles-prod/terrarium/\(normKey.z)/\(normKey.x)/\(normKey.y).png") else {
                finish(nil); return
            }
            self.downloadTile(url: url, saveTo: fileURL, attemptsLeft: 2, completion: finish)
        }
    }

    private func downloadTile(url: URL, saveTo fileURL: URL, attemptsLeft: Int, completion: @escaping @Sendable ([Float]?) -> Void) {
        session.dataTask(with: url) { [weak self] data, resp, _ in
            guard let self else { completion(nil); return }
            if let data, let http = resp as? HTTPURLResponse, http.statusCode == 200 {
                self.workQueue.addOperation {
                    if let elev = TerrainOpenness.decodeTerrariumPNG(data) {
                        try? data.write(to: fileURL, options: .atomic)
                        completion(elev)
                    } else {
                        completion(nil)
                    }
                }
                return
            }
            if attemptsLeft > 1 {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.25) {
                    self.downloadTile(url: url, saveTo: fileURL, attemptsLeft: attemptsLeft - 1, completion: completion)
                }
            } else {
                completion(nil)
            }
        }.resume()
    }

    /// Computes (or returns cached) 129×129 openness tile for a DEM tile `(z, x, y)` using its 3×3 neighbourhood.
    /// Concurrent requests for the same DEM tile (e.g. 16/64 sub-tiles at z14/z15) are coalesced into a single compute.
    public func opennessGrid(z: Int, x: Int, y: Int, completion: @escaping @Sendable (OpennessTile?, Bool) -> Void) {
        let key = TileKey(z: z, x: x, y: y)
        let keyStr = "\(z)/\(x)/\(y)"
        if let box = opennessCache.object(forKey: keyStr as NSString) {
            completion(box.tile, true)
            return
        }

        lock.lock()
        if inFlightOpenness[key] != nil {
            inFlightOpenness[key]?.append(completion)
            lock.unlock()
            return
        }
        inFlightOpenness[key] = [completion]
        lock.unlock()

        let finish: @Sendable (OpennessTile?, Bool) -> Void = { [weak self] tile, complete in
            guard let self else { return }
            if complete, let tile {
                self.opennessCache.setObject(OpennessBox(tile), forKey: keyStr as NSString)
                self.scheduleUpdateNotification()
            }
            self.lock.lock()
            let callbacks = self.inFlightOpenness.removeValue(forKey: key) ?? []
            self.lock.unlock()
            for cb in callbacks { cb(tile, complete) }
        }

        fetchPadded(z: z, x: x, y: y) { [weak self] padded, pad, complete in
            guard let self, let padded else { finish(nil, false); return }
            self.workQueue.addOperation {
                let mpp = TerrainOpenness.metersPerPixel(z: z, y: y)
                let radius = TerrainOpenness.searchRadius(forZoom: z)
                let tile = TerrainOpenness.computeGrid(padded: padded, pad: pad, metersPerPixel: mpp, maxRadius: radius, tileZ: z, tileY: y)
                finish(tile, complete)
            }
        }
    }

    /// Non-blocking O(1) RAM lookup for elevation; if missing, triggers a background load (disk/network) without stalling the main thread.
    public func elevation(latitude: Double, longitude: Double, fetchIfMissing: Bool = false, fetchZoom: Int = 11) -> Double? {
        for z in stride(from: TerrainOpenness.maxDEMZoom, through: TerrainOpenness.minDEMZoom, by: -1) {
            let (tx, ty, px, py) = Self.pixelCoords(latitude: latitude, longitude: longitude, z: z)
            if let dem = demCache.object(forKey: "\(z)/\(tx)/\(ty)" as NSString)?.values {
                return Double(dem[py * TerrainOpenness.tileSide + px])
            }
        }
        if fetchIfMissing {
            let (tx, ty, _, _) = Self.pixelCoords(latitude: latitude, longitude: longitude, z: fetchZoom)
            demTile(TileKey(z: fetchZoom, x: tx, y: ty)) { _ in }
        }
        return nil
    }

    /// Non-blocking O(1) RAM lookup for hover readout (zero disk I/O on the main thread).
    public func cachedExposure(latitude: Double, longitude: Double) -> TerrainExposure? {
        for z in stride(from: TerrainOpenness.maxDEMZoom, through: TerrainOpenness.minDEMZoom, by: -1) {
            let (tx, ty, px, py) = Self.pixelCoords(latitude: latitude, longitude: longitude, z: z)
            let key = "\(z)/\(tx)/\(ty)" as NSString
            guard let open = opennessCache.object(forKey: key)?.tile,
                  let dem = demCache.object(forKey: key)?.values else { continue }
            let elev = Double(dem[py * TerrainOpenness.tileSide + px])
            let ox = min(OpennessTile.side - 1, max(0, (px + 1) / 2))
            let oy = min(OpennessTile.side - 1, max(0, (py + 1) / 2))
            let idx = oy * OpennessTile.side + ox
            let ang = open.scores[idx] < 0 ? 0.0 : Double(open.angles[idx])
            return TerrainExposure(elevation: elev, horizonAngle: ang)
        }
        return nil
    }

    private static func pixelCoords(latitude: Double, longitude: Double, z: Int) -> (tx: Int, ty: Int, px: Int, py: Int) {
        let n = Double(1 << z)
        let fx = (longitude + 180) / 360 * n
        let latRad = max(-85.05, min(85.05, latitude)) * .pi / 180
        let fy = (1 - log(tan(latRad) + 1 / cos(latRad)) / .pi) / 2 * n
        let tx = ((Int(floor(fx)) % (1 << z)) + (1 << z)) % (1 << z)
        let ty = max(0, min((1 << z) - 1, Int(floor(fy))))
        let px = min(TerrainOpenness.tileSide - 1, max(0, Int((fx - floor(fx)) * Double(TerrainOpenness.tileSide))))
        let py = min(TerrainOpenness.tileSide - 1, max(0, Int((fy - floor(fy)) * Double(TerrainOpenness.tileSide))))
        return (tx, ty, px, py)
    }

    private final class TileGrid: @unchecked Sendable {
        private let lock = NSLock()
        var tiles = [[Float]?](repeating: nil, count: 9)
        func set(_ idx: Int, _ vals: [Float]?) { lock.lock(); tiles[idx] = vals; lock.unlock() }
    }

    /// Fetches center tile + 8 neighbours concurrently and stitches a seamless `(256 + 2*pad)²` buffer.
    private func fetchPadded(z: Int, x: Int, y: Int, completion: @escaping @Sendable ([Float]?, Int, Bool) -> Void) {
        let pad = TerrainOpenness.searchRadius(forZoom: z) + 3
        let n = 1 << z
        let group = DispatchGroup()
        let grid = TileGrid()

        for dy in -1...1 {
            for dx in -1...1 {
                let idx = (dy + 1) * 3 + (dx + 1)
                group.enter()
                demTile(TileKey(z: z, x: x + dx, y: y + dy)) { vals in
                    grid.set(idx, vals)
                    group.leave()
                }
            }
        }

        group.notify(queue: DispatchQueue.global(qos: .userInitiated)) { [weak self] in
            guard let self, let center = grid.tiles[4] else { completion(nil, pad, false); return }
            var complete = true
            for dy in -1...1 {
                for dx in -1...1 {
                    let ny = y + dy
                    if ny >= 0 && ny < n && grid.tiles[(dy + 1) * 3 + (dx + 1)] == nil { complete = false }
                }
            }
            let padded = self.stitch(center: center, z: z, x: x, y: y, pad: pad) { nx, ny in
                let dx = nx - x, dy = ny - y
                return grid.tiles[(dy + 1) * 3 + (dx + 1)]
            }
            completion(padded, pad, complete)
        }
    }

    private func stitch(center: [Float], z: Int, x: Int, y: Int, pad: Int, neighbour: (Int, Int) -> [Float]?) -> [Float] {
        let s = TerrainOpenness.tileSide
        let fullW = s + 2 * pad
        var out = [Float](repeating: 0, count: fullW * fullW)

        // Copy centre tile.
        for row in 0..<s {
            let dst = (row + pad) * fullW + pad
            let src = row * s
            for col in 0..<s { out[dst + col] = center[src + col] }
        }

        // Fill the 8 border strips from neighbours, falling back to edge clamping if a neighbour is missing.
        for fy in 0..<fullW {
            let ly = fy - pad
            let dy = ly < 0 ? -1 : ly >= s ? 1 : 0
            let sy = dy < 0 ? (ly + s) : dy > 0 ? (ly - s) : ly
            let clampY = min(max(ly, 0), s - 1)
            for fx in 0..<fullW {
                let lx = fx - pad
                if lx >= 0 && lx < s && ly >= 0 && ly < s { continue }
                let dx = lx < 0 ? -1 : lx >= s ? 1 : 0
                let sx = dx < 0 ? (lx + s) : dx > 0 ? (lx - s) : lx
                if let nb = neighbour(x + dx, y + dy) {
                    out[fy * fullW + fx] = nb[sy * s + sx]
                } else {
                    let clampX = min(max(lx, 0), s - 1)
                    out[fy * fullW + fx] = center[clampY * s + clampX]
                }
            }
        }
        return out
    }
}

/// Ultra-fast uncompressed (zlib-stored) RGBA PNG encoder (~0.2 ms per 256×256 tile vs ~20 ms for NSBitmapImageRep PNG).
/// Produces 100% standard RFC 2083 / RFC 1950 PNG data decoded natively by MapKit and ImageIO.
public enum FastPNG {
    private static let crcTable: [UInt32] = (0..<256).map { n in
        var c = UInt32(n)
        for _ in 0..<8 { c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1) }
        return c
    }

    private static func crc32(_ bytes: UnsafeBufferPointer<UInt8>) -> UInt32 {
        var c: UInt32 = 0xFFFFFFFF
        for b in bytes { c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFFFFFF
    }

    /// Encodes a little-endian RGBA `UInt32` pixel buffer (`r | g<<8 | b<<16 | a<<24`) into a standard PNG.
    public static func encode(rgba: [UInt32], width: Int, height: Int) -> Data {
        let rowBytes = width * 4
        let scanlineBytes = rowBytes + 1
        let rawLen = scanlineBytes * height
        let maxBlock = 65_535
        let numBlocks = (rawLen + maxBlock - 1) / maxBlock
        let zlibLen = 2 + rawLen + numBlocks * 5 + 4
        let totalLen = 8 + (12 + 13) + (12 + zlibLen) + 12

        var out = Data(capacity: totalLen)
        func appendBE(_ v: UInt32) {
            var b = v.bigEndian
            withUnsafeBytes(of: &b) { out.append(contentsOf: $0) }
        }

        // PNG signature
        out.append(contentsOf: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

        // IHDR chunk
        var ihdr = [UInt8](repeating: 0, count: 17)
        ihdr[0] = 0x49; ihdr[1] = 0x48; ihdr[2] = 0x44; ihdr[3] = 0x52 // "IHDR"
        let wBE = UInt32(width).bigEndian, hBE = UInt32(height).bigEndian
        withUnsafeBytes(of: wBE) { for i in 0..<4 { ihdr[4 + i] = $0[i] } }
        withUnsafeBytes(of: hBE) { for i in 0..<4 { ihdr[8 + i] = $0[i] } }
        ihdr[12] = 8 // bit depth
        ihdr[13] = 6 // RGBA
        appendBE(13)
        out.append(contentsOf: ihdr)
        appendBE(ihdr.withUnsafeBufferPointer { crc32($0) })

        // Build raw scanlines (filter byte 0 + RGBA pixels per row) and compute Adler-32 in one pass.
        var raw = [UInt8](repeating: 0, count: rawLen)
        rgba.withUnsafeBytes { src in
            guard let srcBase = src.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            raw.withUnsafeMutableBufferPointer { dst in
                guard let dstBase = dst.baseAddress else { return }
                for y in 0..<height {
                    let d = dstBase.advanced(by: y * scanlineBytes)
                    d[0] = 0
                    memcpy(d.advanced(by: 1), srcBase.advanced(by: y * rowBytes), rowBytes)
                }
            }
        }
        var s1: UInt32 = 1, s2: UInt32 = 0
        raw.withUnsafeBufferPointer { buf in
            var i = 0
            let n = buf.count
            while i < n {
                let end = min(i + 5552, n)
                while i < end {
                    s1 &+= UInt32(buf[i])
                    s2 &+= s1
                    i += 1
                }
                s1 %= 65521
                s2 %= 65521
            }
        }
        let adler = (s2 << 16) | s1

        // IDAT chunk: "IDAT" + zlib header + stored deflate blocks + Adler-32.
        var idat = [UInt8](repeating: 0, count: 4 + zlibLen)
        idat[0] = 0x49; idat[1] = 0x44; idat[2] = 0x41; idat[3] = 0x54 // "IDAT"
        idat[4] = 0x78; idat[5] = 0x01 // zlib stored header
        var pos = 6
        var offset = 0
        raw.withUnsafeBufferPointer { src in
            guard let srcBase = src.baseAddress else { return }
            idat.withUnsafeMutableBufferPointer { dst in
                guard let dstBase = dst.baseAddress else { return }
                while offset < rawLen {
                    let len = min(maxBlock, rawLen - offset)
                    let isFinal: UInt8 = (offset + len == rawLen) ? 1 : 0
                    let l16 = UInt16(len)
                    let nl16 = ~l16
                    dstBase[pos] = isFinal
                    dstBase[pos + 1] = UInt8(l16 & 0xFF)
                    dstBase[pos + 2] = UInt8(l16 >> 8)
                    dstBase[pos + 3] = UInt8(nl16 & 0xFF)
                    dstBase[pos + 4] = UInt8(nl16 >> 8)
                    memcpy(dstBase.advanced(by: pos + 5), srcBase.advanced(by: offset), len)
                    pos += 5 + len
                    offset += len
                }
            }
        }
        let adlerBE = adler.bigEndian
        withUnsafeBytes(of: adlerBE) { for i in 0..<4 { idat[pos + i] = $0[i] } }
        appendBE(UInt32(zlibLen))
        out.append(contentsOf: idat)
        appendBE(idat.withUnsafeBufferPointer { crc32($0) })

        // IEND chunk
        out.append(contentsOf: [0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82])
        return out
    }
}
