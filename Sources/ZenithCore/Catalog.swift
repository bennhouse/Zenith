import Foundation

// The sky catalogues (Resources/Data, built by scripts/make-data.py) and the targets Zenith can
// search for: the Sun, the Moon, the planets, the core of the Milky Way, stars, deep-sky objects
// and constellations.

public struct Star: Sendable, Identifiable {
    public let id: Int          // index in the catalogue
    public let hip: Int
    public let ra: Double, dec: Double
    public let mag: Double
    public let bv: Double
    public let name: String     // proper name, may be empty
    public let bayer: String    // "α And", may be empty
    public let con: String
    public let vector: Vec3     // J2000 unit vector

    public var label: String { !name.isEmpty ? name : !bayer.isEmpty ? bayer : "HIP \(hip)" }
}

public enum DSOType: String, Sendable, Codable {
    case galaxy, open, globular, planetary, nebula, snr, dark, double, other

    public var italian: String {
        switch self {
        case .galaxy: "Galassia"
        case .open: "Ammasso aperto"
        case .globular: "Ammasso globulare"
        case .planetary: "Nebulosa planetaria"
        case .nebula: "Nebulosa"
        case .snr: "Resto di supernova"
        case .dark: "Nebulosa oscura"
        case .double: "Stella doppia"
        case .other: "Oggetto"
        }
    }
}

public struct DSO: Sendable, Identifiable {
    public let id: String       // "M31" or "NGC 7000"
    public let messier: Int?
    public let ngc: String
    public let type: DSOType
    public let ra: Double, dec: Double
    public let major: Double?, minor: Double?, angle: Double?   // arcmin, degrees
    public let mag: Double?
    public let con: String
    public let italian: String
    public let english: String
    public let vector: Vec3

    public var name: String { !italian.isEmpty ? italian : !english.isEmpty ? english : id }
}

public struct Constellation: Sendable, Identifiable {
    public var id: String { abbr }
    public let abbr: String
    public let italian: String
    public let latin: String
    /// Line segments as pairs of J2000 unit vectors.
    public let segments: [(Vec3, Vec3)]
    /// Where the name goes: the mean of the line stars.
    public let center: Vec3
}

/// Anything Zenith can find and follow through a night.
public struct Target: Sendable, Identifiable, Hashable {
    public enum Kind: Sendable, Hashable {
        case sun, moon, planet(Planet), galacticCenter, star(Int), dso(String), constellation(String)
    }
    public let id: String
    public let kind: Kind
    public let name: String
    public let detail: String
    public let mag: Double?
    /// Fixed J2000 direction (nil for Sun, Moon, planets).
    public let j2000: Vec3?
    public let keys: [String]

    public static func == (a: Target, b: Target) -> Bool { a.id == b.id }
    public func hash(into h: inout Hasher) { h.combine(id) }

    public var isSolarSystem: Bool {
        switch kind { case .sun, .moon, .planet: true; default: false }
    }

    /// Where it is at one moment, with the topocentric Moon.
    public func horizontal(_ m: SkyMoment) -> Horizontal {
        switch kind {
        case .sun: m.sun
        case .moon: m.moon.0
        case .planet(let p): m.planet(p)
        default: m.horizontal(j2000: j2000 ?? Vec3(1, 0, 0))
        }
    }

    /// J2000 direction now (for planets, Sun and Moon it changes).
    public func direction(jd: Double) -> Vec3 {
        switch kind {
        case .sun: return precessionMatrix(t: AstroTime.t(jd)).transposed.apply(Sun.position(jd: jd).equatorial)
        case .moon: return precessionMatrix(t: AstroTime.t(jd)).transposed.apply(Moon.position(jd: jd).geocentric.unit)
        case .planet(let p): return p.state(jd: jd).j2000
        default: return j2000 ?? Vec3(1, 0, 0)
        }
    }
}

public final class Catalog: @unchecked Sendable {
    public let stars: [Star]
    public let dsos: [DSO]
    public let constellations: [Constellation]
    public let targets: [Target]
    public let byHip: [Int: Int]

    /// The galactic centre (Sgr A*), J2000.
    public static let galacticCenter = Vec3(ra: 266.4168, dec: -29.0078)
    /// North galactic pole, J2000 (for drawing the Milky Way).
    public static let galacticPole = Vec3(ra: 192.8595, dec: 27.1283)

    public static func defaultDirectory() -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let e = ProcessInfo.processInfo.environment["ZENITH_DATA"] { candidates.append(URL(fileURLWithPath: e)) }
        if let r = Bundle.main.resourceURL { candidates.append(r.appendingPathComponent("Data")) }
        // Command line: the package's Resources/Data next to the working directory or the binary.
        candidates.append(URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("Resources/Data"))
        var dir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        for _ in 0..<6 {
            candidates.append(dir.appendingPathComponent("Resources/Data"))
            dir.deleteLastPathComponent()
        }
        return candidates.first { fm.fileExists(atPath: $0.appendingPathComponent("stars.json").path) }
    }

    public init(directory: URL) throws {
        // Stars: [hip, ra, dec, mag, bv, name, bayer, con]
        let rawStars = try JSONSerialization.jsonObject(with: Data(contentsOf: directory.appendingPathComponent("stars.json"))) as? [[Any]] ?? []
        var stars: [Star] = []
        stars.reserveCapacity(rawStars.count)
        var byHip: [Int: Int] = [:]
        for (i, r) in rawStars.enumerated() {
            guard r.count >= 8 else { continue }
            let hip = (r[0] as? NSNumber)?.intValue ?? 0
            let ra = (r[1] as? NSNumber)?.doubleValue ?? 0, dec = (r[2] as? NSNumber)?.doubleValue ?? 0
            let s = Star(id: i, hip: hip, ra: ra, dec: dec, mag: (r[3] as? NSNumber)?.doubleValue ?? 6,
                         bv: (r[4] as? NSNumber)?.doubleValue ?? 0.6, name: r[5] as? String ?? "",
                         bayer: Catalog.greek(r[6] as? String ?? ""), con: r[7] as? String ?? "", vector: Vec3(ra: ra, dec: dec))
            if hip > 0 { byHip[hip] = stars.count }
            stars.append(s)
        }
        self.stars = stars
        self.byHip = byHip

        struct RawDSO: Decodable {
            let id: String; let m: Int?; let ngc: String; let type: String; let ra: Double; let dec: Double
            let maj: Double?; let min: Double?; let pa: Double?; let mag: Double?; let con: String; let it: String; let en: String
        }
        let raw = try JSONDecoder().decode([RawDSO].self, from: Data(contentsOf: directory.appendingPathComponent("dso.json")))
        dsos = raw.map {
            DSO(id: $0.id, messier: $0.m, ngc: $0.ngc, type: DSOType(rawValue: $0.type) ?? .other, ra: $0.ra, dec: $0.dec,
                major: $0.maj, minor: $0.min, angle: $0.pa, mag: $0.mag, con: $0.con, italian: $0.it, english: $0.en,
                vector: Vec3(ra: $0.ra, dec: $0.dec))
        }

        struct RawCon: Decodable { let abbr: String; let it: String; let latin: String; let lines: [[Int]] }
        let rc = try JSONDecoder().decode([RawCon].self, from: Data(contentsOf: directory.appendingPathComponent("constellations.json")))
        constellations = rc.map { c in
            var segs: [(Vec3, Vec3)] = []
            var sum = Vec3(0, 0, 0)
            var n = 0
            for line in c.lines {
                let vs = line.compactMap { byHip[$0].map { stars[$0].vector } }
                for v in vs { sum = sum + v; n += 1 }
                if vs.count > 1 { for k in 1..<vs.count { segs.append((vs[k - 1], vs[k])) } }
            }
            return Constellation(abbr: c.abbr, italian: c.it, latin: c.latin, segments: segs, center: n > 0 ? sum.unit : Vec3(1, 0, 0))
        }
        targets = Catalog.buildTargets(stars: stars, dsos: dsos, constellations: constellations)
    }

    public func constellationName(_ abbr: String) -> String {
        constellations.first { $0.abbr == abbr }?.italian ?? abbr
    }

    public func target(id: String) -> Target? { targets.first { $0.id == id } }

    // MARK: Search

    static func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "it_IT"))
            .replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "-", with: "")
    }

    /// Best matches first: exact, then prefix of a word, then contained; brighter first.
    public func search(_ query: String, limit: Int = 40) -> [Target] {
        let q = Catalog.fold(query)
        guard !q.isEmpty else { return [] }
        var scored: [(Int, Double, Target)] = []
        for t in targets {
            var best = Int.max
            for k in t.keys {
                if k == q { best = 0; break }
                if k.hasPrefix(q) { best = min(best, 1) } else if k.contains(q) { best = min(best, 2) }
            }
            if best < Int.max { scored.append((best, t.mag ?? 20, t)) }
        }
        scored.sort { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }
        return scored.prefix(limit).map(\.2)
    }

    /// The international names of the stars that carry an Italian one (see make-data.py), so both are found.
    static let starAliases: [String: [String]] = [
        "Stella Polare": ["Polaris", "Polare"], "Polluce": ["Pollux"], "Castore": ["Castor"],
        "Regolo": ["Regulus"], "Procione": ["Procyon"],
    ]

    static func buildTargets(stars: [Star], dsos: [DSO], constellations: [Constellation]) -> [Target] {
        func keys(_ s: [String]) -> [String] { Array(Set(s.filter { !$0.isEmpty }.map(fold))) }
        var out: [Target] = [
            Target(id: "sun", kind: .sun, name: "Sole", detail: "Stella", mag: -26.7, j2000: nil, keys: keys(["Sole", "Sun"])),
            Target(id: "moon", kind: .moon, name: "Luna", detail: "Satellite", mag: -12, j2000: nil, keys: keys(["Luna", "Moon"])),
        ]
        for p in Planet.allCases {
            out.append(Target(id: p.rawValue, kind: .planet(p), name: p.italian, detail: "Pianeta", mag: 0, j2000: nil, keys: keys([p.italian, p.rawValue])))
        }
        out.append(Target(id: "gc", kind: .galacticCenter, name: "Nucleo della Via Lattea", detail: "Centro galattico, Sagittario",
                          mag: nil, j2000: galacticCenter,
                          keys: keys(["Nucleo della Via Lattea", "Via Lattea", "Centro galattico", "Milky Way", "core", "Sgr A*"])))
        for c in constellations {
            out.append(Target(id: "con-\(c.abbr)", kind: .constellation(c.abbr), name: c.italian, detail: "Costellazione · \(c.latin)",
                              mag: nil, j2000: c.center, keys: keys([c.italian, c.latin, c.abbr, "costellazione " + c.italian])))
        }
        let conName = Dictionary(uniqueKeysWithValues: constellations.map { ($0.abbr, $0.italian) })
        for d in dsos {
            var k = [d.id, d.ngc, d.italian, d.english, d.name]
            if let m = d.messier { k += ["M\(m)", "Messier \(m)"] }
            // "Galassia di Andromeda" is also found as "Andromeda" (brighter than the constellation's nil, so it ranks first).
            for name in [d.italian, d.english] {
                for sep in [" di ", " del ", " della ", " dello ", " dell'"] {
                    if let r = name.range(of: sep) { k.append(String(name[r.upperBound...])) }
                }
            }
            let size = d.major.map { $0 >= 60 ? String(format: "%.1f°", $0 / 60) : String(format: "%.0f′", $0) }
            let detail = [d.type.italian, conName[d.con] ?? d.con, size].compactMap { $0 }.joined(separator: " · ")
            let title = d.messier != nil && !d.italian.isEmpty ? "\(d.id) · \(d.italian)" : d.messier != nil && !d.english.isEmpty ? "\(d.id) · \(d.english)" : d.name == d.id ? d.id : "\(d.id) · \(d.name)"
            out.append(Target(id: "dso-\(d.id)", kind: .dso(d.id), name: title, detail: detail, mag: d.mag, j2000: d.vector, keys: keys(k)))
        }
        for s in stars where !s.name.isEmpty || (s.mag < 4.5 && !s.bayer.isEmpty) {
            let detail = ["Stella", s.bayer.isEmpty ? nil : s.bayer, conName[s.con] ?? s.con].compactMap { $0 }.joined(separator: " · ")
            out.append(Target(id: "star-\(s.id)", kind: .star(s.id), name: s.label, detail: detail, mag: s.mag, j2000: s.vector,
                              keys: keys([s.name, s.bayer, s.bayer.replacingOccurrences(of: " ", with: ""), "HIP\(s.hip)"] + (starAliases[s.name] ?? []))))
        }
        return out
    }

    static let greekLetters: [String: String] = [
        "Alp": "α", "Bet": "β", "Gam": "γ", "Del": "δ", "Eps": "ε", "Zet": "ζ", "Eta": "η", "The": "θ", "Iot": "ι", "Kap": "κ",
        "Lam": "λ", "Mu": "μ", "Nu": "ν", "Xi": "ξ", "Omi": "ο", "Pi": "π", "Rho": "ρ", "Sig": "σ", "Tau": "τ", "Ups": "υ",
        "Phi": "φ", "Chi": "χ", "Psi": "ψ", "Ome": "ω",
    ]

    static func greek(_ bayer: String) -> String {
        // "Alp-1 Cen" -> "α¹ Cen"
        let parts = bayer.split(separator: " ")
        guard let first = parts.first else { return bayer }
        let pieces = first.split(separator: "-")
        guard let letter = greekLetters[String(pieces[0])] else { return bayer }
        let sup = ["1": "¹", "2": "²", "3": "³"]
        let index = pieces.count > 1 ? (sup[String(pieces[1])] ?? "") : ""
        return ([letter + index] + parts.dropFirst().map(String.init)).joined(separator: " ")
    }
}
