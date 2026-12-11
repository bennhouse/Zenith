import Foundation

// Artificial sky brightness at zenith from David Lorenz's Light Pollution Atlas 2025
// (Resources/Data/lightpollution, built by scripts/make-lightpollution.py).
// These are modelled zenith values, not the Bortle scale, and are shown as such.

/// How bright the sky is straight up, from artificial light alone added to a natural 22.0 mag/arcsec².
public struct SkyBrightness: Equatable, Sendable {
    /// Light Pollution Index: artificial brightness divided by natural brightness (0 = pristine).
    public let ratio: Double
    /// 0...14, the atlas colour zones 0, 1a, 1b, 2a ... 7b.
    public let zone: Int

    public init(ratio: Double) {
        self.ratio = ratio
        zone = SkyBrightness.limits.firstIndex { ratio < $0 } ?? SkyBrightness.limits.count
    }

    /// Total sky brightness at zenith, mag/arcsec² (larger is darker).
    public var sqm: Double { 22.0 - 2.5 * log10(1 + ratio) }
    public var zoneName: String { SkyBrightness.names[zone] }

    /// Upper limits of the zones, in LPI. Each step is a factor √3.
    public static let limits: [Double] = [0.01, 0.06, 0.11, 0.19, 0.33, 0.58, 1.00, 1.73, 3.00, 5.20, 9.00, 15.59, 27.00, 46.77]
    public static let names = ["0", "1a", "1b", "2a", "2b", "3a", "3b", "4a", "4b", "5a", "5b", "6a", "6b", "7a", "7b"]
    /// The atlas colours (sRGB 0-255), so the map reads like the atlas everyone knows.
    public static let colors: [(UInt8, UInt8, UInt8)] = [
        (0, 0, 0), (34, 34, 34), (66, 66, 66), (20, 47, 114), (33, 84, 216), (15, 87, 20), (31, 161, 42),
        (110, 100, 30), (184, 166, 37), (191, 100, 30), (253, 150, 80), (251, 90, 73), (251, 153, 138),
        (160, 160, 160), (242, 242, 242),
    ]

    /// In words, for a photographer.
    public var verdict: String {
        switch zone {
        case 0...2: return "Cielo buio"
        case 3...4: return "Quasi buio"
        case 5...6: return "Rurale"
        case 7...8: return "Periferia lontana"
        case 9...10: return "Periferia"
        case 11...12: return "Città"
        default: return "Centro città"
        }
    }
}

public final class LightPollutionAtlas: @unchecked Sendable {
    public static let shared = LightPollutionAtlas(directory: Catalog.defaultDirectory()?.appendingPathComponent("lightpollution"))

    /// Atlas cells per degree and per tile side.
    static let perDegree = 120
    static let side = 600

    private let directory: URL?
    private let lock = NSLock()
    /// Decoded tiles (raw compressed values, row 0 = southern edge), most recently used last.
    private var cache: [Int: [Int16]] = [:]
    private var order: [Int] = []
    /// Tiles that are not in the bundle (outside the region): asked once.
    private var missing: Set<Int> = []

    public init(directory: URL?) { self.directory = directory }

    /// Whether the bundle holds any data at all.
    public var isAvailable: Bool {
        guard let directory else { return false }
        return FileManager.default.fileExists(atPath: directory.appendingPathComponent("SOURCE.txt").path)
    }

    /// Zenith brightness at a point, or nil outside the region in the bundle.
    public func brightness(latitude: Double, longitude: Double) -> SkyBrightness? {
        guard let raw = value(latitude: latitude, longitude: longitude) else { return nil }
        return SkyBrightness(ratio: Self.ratio(raw))
    }

    /// The atlas zone (0...14) at a point, or nil: what the map overlay draws.
    public func zone(latitude: Double, longitude: Double) -> Int? {
        guard let raw = value(latitude: latitude, longitude: longitude) else { return nil }
        return Self.zoneTable[max(0, min(Int(raw), Self.zoneTable.count - 1))]
    }

    /// Zones along one row of a map tile (-1 where there is no data): the grid is looked up once per atlas
    /// tile crossed, not once per pixel, so many map tiles can render at once without waiting on the lock.
    public func zones(latitude: Double, longitudes: [Double], into out: inout [Int8]) {
        let lat = latitude + 65
        guard lat >= 0, lat < 140 else { for i in out.indices { out[i] = -1 }; return }
        let ty = Int(lat / 5) + 1
        let iy = min(Self.side - 1, Int((lat - 5 * Double(ty - 1)) * Double(Self.perDegree)))
        var lastTx = Int.min
        var grid: [Int16]?
        for (i, longitude) in longitudes.enumerated() {
            let x = (longitude + 180).truncatingRemainder(dividingBy: 360)
            let lon = x < 0 ? x + 360 : x
            let tx = Int(lon / 5) + 1
            if tx != lastTx { grid = tile(tx, ty); lastTx = tx }
            guard let g = grid else { out[i] = -1; continue }
            let ix = min(Self.side - 1, Int((lon - 5 * Double(tx - 1)) * Double(Self.perDegree)))
            let raw = Int(g[iy * Self.side + ix])
            out[i] = Int8(Self.zoneTable[max(0, min(raw, Self.zoneTable.count - 1))])
        }
    }

    static func ratio(_ raw: Int16) -> Double { (5.0 / 195.0) * (exp(0.0195 * Double(raw)) - 1.0) }

    /// Zone for every raw value: the overlay looks up 65 000 points per map tile.
    private static let zoneTable: [Int] = (0..<1024).map { SkyBrightness(ratio: ratio(Int16($0))).zone }

    private func value(latitude: Double, longitude: Double) -> Int16? {
        let x = (longitude + 180).truncatingRemainder(dividingBy: 360)
        let lon = x < 0 ? x + 360 : x
        let lat = latitude + 65
        guard lat >= 0, lat < 140 else { return nil }
        let tx = Int(lon / 5) + 1, ty = Int(lat / 5) + 1
        let ix = min(Self.side - 1, Int((lon - 5 * Double(tx - 1)) * Double(Self.perDegree)))
        let iy = min(Self.side - 1, Int((lat - 5 * Double(ty - 1)) * Double(Self.perDegree)))
        guard let grid = tile(tx, ty) else { return nil }
        return grid[iy * Self.side + ix]
    }

    private func tile(_ tx: Int, _ ty: Int) -> [Int16]? {
        let key = tx * 100 + ty
        lock.lock()
        if let g = cache[key] {
            if order.last != key { order.removeAll { $0 == key }; order.append(key) }
            lock.unlock()
            return g
        }
        if missing.contains(key) { lock.unlock(); return nil }
        lock.unlock()

        let g = load(tx, ty)
        lock.lock()
        defer { lock.unlock() }
        guard let g else { missing.insert(key); return nil }
        cache[key] = g
        order.append(key)
        // About 720 KB each: keep the tiles of a region, not of a continent.
        while order.count > 24 { cache[order.removeFirst()] = nil }
        return g
    }

    private func load(_ tx: Int, _ ty: Int) -> [Int16]? {
        guard let directory,
              let packed = try? Data(contentsOf: directory.appendingPathComponent("\(tx)_\(ty).deflate")),
              let raw = try? (packed as NSData).decompressed(using: .zlib) as Data,
              raw.count == Self.side * Self.side + 1 else { return nil }
        return Self.decode(raw)
    }

    /// The atlas stores the south-west value in two bytes, then for each row the change from the row
    /// below in its first cell, and the change from the cell to the left in the others.
    static func decode(_ raw: Data) -> [Int16] {
        let n = side
        var out = [Int16](repeating: 0, count: n * n)
        raw.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            let d = b.bindMemory(to: Int8.self)
            var rowStart = 128 * Int(d[0]) + Int(d[1])
            for r in 0..<n {
                if r > 0 { rowStart += Int(d[n * r + 1]) }
                var v = rowStart
                out[r * n] = Int16(v)
                for c in 1..<n {
                    v += Int(d[n * r + 1 + c])
                    out[r * n + c] = Int16(v)
                }
            }
        }
        return out
    }
}
