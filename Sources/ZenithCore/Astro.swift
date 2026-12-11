import Foundation

// Positional astronomy for Zenith: time scales, Sun, Moon, planets, precession, the observer's
// horizon. Formulas from Meeus, "Astronomical Algorithms" (2nd ed.), and Standish's approximate
// planetary elements (JPL). Accuracy is checked against Skyfield + DE421 by `zenith-cli selftest`:
// Sun and Moon within a few hundredths of a degree, planets within about a tenth.

public let deg = Double.pi / 180

@inline(__always) func norm360(_ x: Double) -> Double { let r = x.truncatingRemainder(dividingBy: 360); return r < 0 ? r + 360 : r }
@inline(__always) func sind(_ x: Double) -> Double { sin(x * deg) }
@inline(__always) func cosd(_ x: Double) -> Double { cos(x * deg) }

// MARK: Vectors

public struct Vec3: Sendable, Hashable {
    public var x, y, z: Double
    public init(_ x: Double, _ y: Double, _ z: Double) { self.x = x; self.y = y; self.z = z }
    /// Unit vector from right ascension / declination (or longitude / latitude), degrees.
    public init(ra: Double, dec: Double) {
        let c = cosd(dec)
        self.init(c * cosd(ra), c * sind(ra), sind(dec))
    }
    public var length: Double { (x * x + y * y + z * z).squareRoot() }
    public var unit: Vec3 { let l = length; return Vec3(x / l, y / l, z / l) }
    public static func - (a: Vec3, b: Vec3) -> Vec3 { Vec3(a.x - b.x, a.y - b.y, a.z - b.z) }
    public static func + (a: Vec3, b: Vec3) -> Vec3 { Vec3(a.x + b.x, a.y + b.y, a.z + b.z) }
    public static func * (a: Vec3, k: Double) -> Vec3 { Vec3(a.x * k, a.y * k, a.z * k) }
    public func dot(_ b: Vec3) -> Double { x * b.x + y * b.y + z * b.z }
    /// (ra, dec) or (lon, lat) in degrees, ra in 0..<360.
    public var spherical: (Double, Double) {
        let r = length
        return (norm360(atan2(y, x) / deg), asin(max(-1, min(1, z / r))) / deg)
    }
}

public struct Mat3: Sendable {
    public var r0, r1, r2: Vec3
    public init(_ r0: Vec3, _ r1: Vec3, _ r2: Vec3) { self.r0 = r0; self.r1 = r1; self.r2 = r2 }
    public static let identity = Mat3(Vec3(1, 0, 0), Vec3(0, 1, 0), Vec3(0, 0, 1))
    @inline(__always) public func apply(_ v: Vec3) -> Vec3 { Vec3(r0.dot(v), r1.dot(v), r2.dot(v)) }
    public static func * (a: Mat3, b: Mat3) -> Mat3 {
        let c0 = Vec3(b.r0.x, b.r1.x, b.r2.x), c1 = Vec3(b.r0.y, b.r1.y, b.r2.y), c2 = Vec3(b.r0.z, b.r1.z, b.r2.z)
        func row(_ r: Vec3) -> Vec3 { Vec3(r.dot(c0), r.dot(c1), r.dot(c2)) }
        return Mat3(row(a.r0), row(a.r1), row(a.r2))
    }
    public var transposed: Mat3 { Mat3(Vec3(r0.x, r1.x, r2.x), Vec3(r0.y, r1.y, r2.y), Vec3(r0.z, r1.z, r2.z)) }
}

// MARK: Time

public enum AstroTime {
    /// Julian Day (UT) of a date.
    public static func jd(_ d: Date) -> Double { d.timeIntervalSince1970 / 86400 + 2440587.5 }
    public static func date(jd: Double) -> Date { Date(timeIntervalSince1970: (jd - 2440587.5) * 86400) }
    /// TT - UT in seconds: about 69 s in the 2020s, growing slowly.
    public static func deltaT(_ jd: Double) -> Double {
        let y = 2000 + (jd - 2451545) / 365.25
        return 69.2 + 0.25 * max(0, y - 2026)
    }
    /// Julian centuries of TT since J2000.
    public static func t(_ jd: Double) -> Double { (jd + deltaT(jd) / 86400 - 2451545) / 36525 }

    /// Greenwich mean sidereal time, degrees (Meeus 12.4).
    public static func gmst(_ jd: Double) -> Double {
        let t = (jd - 2451545) / 36525
        return norm360(280.46061837 + 360.98564736629 * (jd - 2451545) + 0.000387933 * t * t - t * t * t / 38710000)
    }
}

/// Nutation and obliquity (Meeus ch. 22, the low-precision terms, about 0.5").
public struct Nutation: Sendable {
    public let dPsi: Double   // degrees
    public let dEps: Double   // degrees
    public let epsMean: Double
    public var eps: Double { epsMean + dEps }
    public init(t: Double) {
        let om = 125.04452 - 1934.136261 * t
        let l = 280.4665 + 36000.7698 * t
        let lm = 218.3165 + 481267.8813 * t
        dPsi = (-17.20 * sind(om) - 1.32 * sind(2 * l) - 0.23 * sind(2 * lm) + 0.21 * sind(2 * om)) / 3600
        dEps = (9.20 * cosd(om) + 0.57 * cosd(2 * l) + 0.10 * cosd(2 * lm) - 0.09 * cosd(2 * om)) / 3600
        epsMean = 23.439291111 - (46.8150 * t + 0.00059 * t * t - 0.001813 * t * t * t) / 3600
    }
}

/// Ecliptic (longitude, latitude, degrees) to equatorial unit vector for obliquity `eps`.
func eclipticToEquatorial(lon: Double, lat: Double, eps: Double) -> Vec3 {
    let v = Vec3(ra: lon, dec: lat)
    let c = cosd(eps), s = sind(eps)
    return Vec3(v.x, c * v.y - s * v.z, s * v.y + c * v.z)
}

/// Precession from J2000 to the mean equator of date (IAU 1976, Meeus 21.2/21.4) as a matrix.
public func precessionMatrix(t: Double) -> Mat3 {
    let zeta = (2306.2181 * t + 0.30188 * t * t + 0.017998 * t * t * t) / 3600
    let z = (2306.2181 * t + 1.09468 * t * t + 0.018203 * t * t * t) / 3600
    let theta = (2004.3109 * t - 0.42665 * t * t - 0.041833 * t * t * t) / 3600
    func precess(_ v: Vec3) -> Vec3 {
        let (a0, d0) = v.spherical
        let a = cosd(d0) * sind(a0 + zeta)
        let b = cosd(theta) * cosd(d0) * cosd(a0 + zeta) - sind(theta) * sind(d0)
        let c = sind(theta) * cosd(d0) * cosd(a0 + zeta) + cosd(theta) * sind(d0)
        let ra = atan2(a, b) / deg + z
        return Vec3(ra: ra, dec: asin(max(-1, min(1, c))) / deg)
    }
    // Columns are the images of the basis vectors.
    let cx = precess(Vec3(1, 0, 0)), cy = precess(Vec3(0, 1, 0)), cz = precess(Vec3(0, 0, 1))
    return Mat3(Vec3(cx.x, cy.x, cz.x), Vec3(cx.y, cy.y, cz.y), Vec3(cx.z, cy.z, cz.z))
}

// MARK: Sun

public struct SunPosition: Sendable {
    /// Apparent geocentric equatorial direction of date (unit).
    public let equatorial: Vec3
    public let longitude: Double   // apparent ecliptic longitude
    public let distanceAU: Double
}

public enum Sun {
    /// Meeus ch. 25, about 0.01°.
    public static func position(jd: Double) -> SunPosition {
        let t = AstroTime.t(jd)
        let l0 = 280.46646 + 36000.76983 * t + 0.0003032 * t * t
        let m = 357.52911 + 35999.05029 * t - 0.0001537 * t * t
        let e = 0.016708634 - 0.000042037 * t
        let c = (1.914602 - 0.004817 * t - 0.000014 * t * t) * sind(m) + (0.019993 - 0.000101 * t) * sind(2 * m) + 0.000289 * sind(3 * m)
        let trueLon = l0 + c
        let nu = m + c
        let r = 1.000001018 * (1 - e * e) / (1 + e * cosd(nu))
        let nut = Nutation(t: t)
        let lambda = norm360(trueLon - 0.00569 + nut.dPsi)
        return SunPosition(equatorial: eclipticToEquatorial(lon: lambda, lat: 0, eps: nut.eps), longitude: lambda, distanceAU: r)
    }
}

// MARK: Moon

public struct MoonPosition: Sendable {
    /// Apparent geocentric equatorial position of date, km.
    public let geocentric: Vec3
    public let longitude: Double
    public let latitude: Double
    public let distanceKm: Double
}

public enum Moon {
    // Meeus table 47.A (longitude and distance) and 47.B (latitude), the larger terms.
    // (D, M, M', F, Σl [1e-6 °], Σr [1e-3 km])
    private static let lr: [(Double, Double, Double, Double, Double, Double)] = [
        (0, 0, 1, 0, 6288774, -20905355), (2, 0, -1, 0, 1274027, -3699111), (2, 0, 0, 0, 658314, -2955968),
        (0, 0, 2, 0, 213618, -569925), (0, 1, 0, 0, -185116, 48888), (0, 0, 0, 2, -114332, -3149),
        (2, 0, -2, 0, 58793, 246158), (2, -1, -1, 0, 57066, -152138), (2, 0, 1, 0, 53322, -170733),
        (2, -1, 0, 0, 45758, -204586), (0, 1, -1, 0, -40923, -129620), (1, 0, 0, 0, -34720, 108743),
        (0, 1, 1, 0, -30383, 104755), (2, 0, 0, -2, 15327, 10321), (0, 0, 1, 2, -12528, 0),
        (0, 0, 1, -2, 10980, 79661), (4, 0, -1, 0, 10675, -34782), (0, 0, 3, 0, 10034, -23210),
        (4, 0, -2, 0, 8548, -21636), (2, 1, -1, 0, -7888, 24208), (2, 1, 0, 0, -6766, 30824),
        (1, 0, -1, 0, -5163, -8379), (1, 1, 0, 0, 4987, -16675), (2, -1, 1, 0, 4036, -12831),
        (2, 0, 2, 0, 3994, -10445), (4, 0, 0, 0, 3861, -11650), (2, 0, -3, 0, 3665, 14403),
        (0, 1, -2, 0, -2689, -7003), (2, 0, -1, 2, -2602, 0), (2, -1, -2, 0, 2390, 10056),
        (1, 0, 1, 0, -2348, 6322), (2, -2, 0, 0, 2236, -9884), (0, 1, 2, 0, -2120, 5751),
        (0, 2, 0, 0, -2069, 0), (2, -2, -1, 0, 2048, -4950), (2, 0, 1, -2, -1773, 4130),
        (2, 0, 0, 2, -1595, 0), (4, -1, -1, 0, 1215, -3958), (0, 0, 2, 2, -1110, 0),
        (3, 0, -1, 0, -892, 3258), (2, 1, 1, 0, -810, 2616), (4, -1, -2, 0, 759, -1897),
        (0, 2, -1, 0, -713, -2117), (2, 2, -1, 0, -700, 2354), (2, 1, -2, 0, 691, 0),
        (2, -1, 0, -2, 596, 0), (4, 0, 1, 0, 549, -1423), (0, 0, 4, 0, 537, -1117),
        (4, -1, 0, 0, 520, -1571), (1, 0, -2, 0, -487, -1739), (2, 1, 0, -2, -399, 0),
        (0, 0, 2, -2, -381, -4421), (1, 1, 1, 0, 351, 0), (3, 0, -2, 0, -340, 0),
        (4, 0, -3, 0, 330, 0), (2, -1, 2, 0, 327, 0), (0, 2, 1, 0, -323, 1165),
        (1, 1, -1, 0, 299, 0), (2, 0, 3, 0, 294, 0), (2, 0, -1, -2, 0, 8752),
    ]
    // (D, M, M', F, Σb [1e-6 °])
    private static let b: [(Double, Double, Double, Double, Double)] = [
        (0, 0, 0, 1, 5128122), (0, 0, 1, 1, 280602), (0, 0, 1, -1, 277693), (2, 0, 0, -1, 173237),
        (2, 0, -1, 1, 55413), (2, 0, -1, -1, 46271), (2, 0, 0, 1, 32573), (0, 0, 2, 1, 17198),
        (2, 0, 1, -1, 9266), (0, 0, 2, -1, 8822), (2, -1, 0, -1, 8216), (2, 0, -2, -1, 4324),
        (2, 0, 1, 1, 4200), (2, 1, 0, -1, -3359), (2, -1, -1, 1, 2463), (2, -1, 0, 1, 2211),
        (2, -1, -1, -1, 2065), (0, 1, -1, -1, -1870), (4, 0, -1, -1, 1828), (0, 1, 0, 1, -1794),
        (0, 0, 0, 3, -1749), (0, 1, -1, 1, -1565), (1, 0, 0, 1, -1491), (0, 1, 1, 1, -1475),
        (0, 1, 1, -1, -1410), (0, 1, 0, -1, -1344), (1, 0, 0, -1, -1335), (0, 0, 3, 1, 1107),
        (4, 0, 0, -1, 1021), (4, 0, -1, 1, 833),
    ]

    public static func position(jd: Double) -> MoonPosition {
        let t = AstroTime.t(jd)
        let lp = 218.3164477 + 481267.88123421 * t - 0.0015786 * t * t
        let d = 297.8501921 + 445267.1114034 * t - 0.0018819 * t * t
        let m = 357.5291092 + 35999.0502909 * t - 0.0001536 * t * t
        let mp = 134.9633964 + 477198.8675055 * t + 0.0087414 * t * t
        let f = 93.2720950 + 483202.0175233 * t - 0.0036539 * t * t
        let e = 1 - 0.002516 * t - 0.0000074 * t * t
        let a1 = 119.75 + 131.849 * t, a2 = 53.09 + 479264.290 * t, a3 = 313.45 + 481266.484 * t
        var sl = 0.0, sr = 0.0, sb = 0.0
        for (cd, cm, cmp, cf, l, r) in lr {
            let arg = cd * d + cm * m + cmp * mp + cf * f
            let k = abs(cm) == 1 ? e : abs(cm) == 2 ? e * e : 1
            sl += l * k * sind(arg)
            sr += r * k * cosd(arg)
        }
        for (cd, cm, cmp, cf, v) in b {
            let k = abs(cm) == 1 ? e : abs(cm) == 2 ? e * e : 1
            sb += v * k * sind(cd * d + cm * m + cmp * mp + cf * f)
        }
        sl += 3958 * sind(a1) + 1962 * sind(lp - f) + 318 * sind(a2)
        sb += -2235 * sind(lp) + 382 * sind(a3) + 175 * sind(a1 - f) + 175 * sind(a1 + f) + 127 * sind(lp - mp) - 115 * sind(lp + mp)
        let nut = Nutation(t: t)
        let lambda = norm360(lp + sl / 1e6 + nut.dPsi)
        let beta = sb / 1e6
        let dist = 385000.56 + sr / 1000
        let v = eclipticToEquatorial(lon: lambda, lat: beta, eps: nut.eps) * dist
        return MoonPosition(geocentric: v, longitude: lambda, latitude: beta, distanceKm: dist)
    }

    /// Illuminated fraction (0...1), phase angle and whether it is waxing.
    public static func illumination(jd: Double) -> (fraction: Double, phaseAngle: Double, waxing: Bool, elongation: Double) {
        let s = Sun.position(jd: jd), mo = position(jd: jd)
        let cosPsi = cosd(mo.latitude) * cosd(mo.longitude - s.longitude)
        let psi = acos(max(-1, min(1, cosPsi)))
        let r = s.distanceAU * 149_597_870.7
        let i = atan2(r * sin(psi), mo.distanceKm - r * cos(psi))
        let elong = norm360(mo.longitude - s.longitude)
        return ((1 + cos(i)) / 2, i / deg, elong < 180, elong)
    }
}

// MARK: Planets

public enum Planet: String, CaseIterable, Sendable, Codable {
    case mercury, venus, mars, jupiter, saturn, uranus, neptune

    public var italian: String {
        switch self {
        case .mercury: "Mercurio"
        case .venus: "Venere"
        case .mars: "Marte"
        case .jupiter: "Giove"
        case .saturn: "Saturno"
        case .uranus: "Urano"
        case .neptune: "Nettuno"
        }
    }

    // Standish, "Keplerian elements for approximate positions of the major planets", 1800-2050 AD:
    // a (AU), e, I, L, long. perihelion, long. node (deg) and their rates per century. J2000 ecliptic.
    fileprivate var elements: [Double] {
        switch self {
        case .mercury: [0.38709927, 0.00000037, 0.20563593, 0.00001906, 7.00497902, -0.00594749, 252.25032350, 149472.67411175, 77.45779628, 0.16047689, 48.33076593, -0.12534081]
        case .venus: [0.72333566, 0.00000390, 0.00677672, -0.00004107, 3.39467605, -0.00078890, 181.97909950, 58517.81538729, 131.60246718, 0.00268329, 76.67984255, -0.27769418]
        case .mars: [1.52371034, 0.00001847, 0.09339410, 0.00007882, 1.84969142, -0.00813131, -4.55343205, 19140.30268499, -23.94362959, 0.44441088, 49.55953891, -0.29257343]
        case .jupiter: [5.20288700, -0.00011607, 0.04838624, -0.00013253, 1.30439695, -0.00183714, 34.39644051, 3034.74612775, 14.72847983, 0.21252668, 100.47390909, 0.20469106]
        case .saturn: [9.53667594, -0.00125060, 0.05386179, -0.00050991, 2.48599187, 0.00193609, 49.95424423, 1222.49362201, 92.59887831, -0.41897216, 113.66242448, -0.28867794]
        case .uranus: [19.18916464, -0.00196176, 0.04725744, -0.00004397, 0.77263783, -0.00242939, 313.23810451, 428.48202785, 170.95427630, 0.40805281, 74.01692503, 0.04240589]
        case .neptune: [30.06992276, 0.00026291, 0.00859048, 0.00005105, 1.77004347, 0.00035372, -55.12002969, 218.45945325, 44.96476227, -0.32241464, 131.78422574, -0.00508664]
        }
    }

    fileprivate static let earth: [Double] = [1.00000261, 0.00000562, 0.01671123, -0.00004392, -0.00001531, -0.01294668, 100.46457166, 35999.37244981, 102.93768193, 0.32327364, 0, 0]

    /// Heliocentric J2000 ecliptic position (AU).
    fileprivate static func heliocentric(_ el: [Double], t: Double) -> Vec3 {
        let a = el[0] + el[1] * t, e = el[2] + el[3] * t, i = el[4] + el[5] * t
        let l = el[6] + el[7] * t, w = el[8] + el[9] * t, node = el[10] + el[11] * t
        let omega = w - node
        var mAnom = norm360(l - w); if mAnom > 180 { mAnom -= 360 }
        let m = mAnom * deg
        var ea = m + e * sin(m)
        for _ in 0..<8 { ea -= (ea - e * sin(ea) - m) / (1 - e * cos(ea)) }
        let xp = a * (cos(ea) - e), yp = a * (1 - e * e).squareRoot() * sin(ea)
        let co = cosd(omega), so = sind(omega), cn = cosd(node), sn = sind(node), ci = cosd(i), si = sind(i)
        return Vec3((co * cn - so * sn * ci) * xp + (-so * cn - co * sn * ci) * yp,
                    (co * sn + so * cn * ci) * xp + (-so * sn + co * cn * ci) * yp,
                    (so * si) * xp + (co * si) * yp)
    }

    public struct State: Sendable {
        /// Geocentric J2000 equatorial direction (unit), corrected for light time.
        public let j2000: Vec3
        public let distanceAU: Double
        public let sunDistanceAU: Double
        public let magnitude: Double
        public let phaseAngle: Double
    }

    public func state(jd: Double) -> State {
        let t = AstroTime.t(jd)
        let earth = Planet.heliocentric(Planet.earth, t: t)
        var p = Planet.heliocentric(elements, t: t)
        var g = p - earth
        // Light time: one iteration is plenty.
        let tau = g.length * 0.0057755183 / 36525
        p = Planet.heliocentric(elements, t: t - tau)
        g = p - earth
        let eps = 23.4392911
        let eq = Vec3(g.x, cosd(eps) * g.y - sind(eps) * g.z, sind(eps) * g.y + cosd(eps) * g.z)
        let r = p.length, d = g.length, re = earth.length
        let i = acos(max(-1, min(1, (r * r + d * d - re * re) / (2 * r * d)))) / deg
        let base = 5 * log10(r * d)
        let mag: Double = switch self {
        case .mercury: -0.613 + base + 0.06328 * i - 0.0016336 * i * i + 0.000033644 * i * i * i
        case .venus: -4.384 + base - 0.001044 * i + 0.0003687 * i * i
        case .mars: -1.601 + base + 0.02267 * i - 0.0001302 * i * i
        case .jupiter: -9.395 + base - 0.00037 * i + 0.000616 * i * i
        case .saturn: -8.914 + base + 0.026 * i
        case .uranus: -7.110 + base
        case .neptune: -7.00 + base
        }
        return State(j2000: eq.unit, distanceAU: d, sunDistanceAU: r, magnitude: mag, phaseAngle: i)
    }
}

// MARK: Observer

/// A place on Earth and the transforms to its horizon.
public struct Observer: Sendable, Hashable, Codable {
    public var latitude: Double
    public var longitude: Double   // east positive
    public var elevation: Double   // metres

    public init(latitude: Double, longitude: Double, elevation: Double = 0) {
        self.latitude = latitude; self.longitude = longitude; self.elevation = elevation
    }

    public func lst(jd: Double) -> Double { norm360(AstroTime.gmst(jd) + longitude) }

    /// Equatorial-of-date to horizon (north, east, up) for this place and time.
    public func horizonMatrix(jd: Double) -> Mat3 {
        let l = lst(jd: jd), sp = sind(latitude), cp = cosd(latitude), sl = sind(l), cl = cosd(l)
        return Mat3(Vec3(-sp * cl, -sp * sl, cp), Vec3(-sl, cl, 0), Vec3(cp * cl, cp * sl, sp))
    }

    /// Geocentric position of the observer in the equatorial frame of date, km.
    public func geocentric(jd: Double) -> Vec3 {
        let u = atan(0.99664719 * tan(latitude * deg))
        let h = elevation / 6_378_140
        let rs = 0.99664719 * sin(u) + h * sind(latitude)
        let rc = cos(u) + h * cosd(latitude)
        let l = lst(jd: jd)
        return Vec3(rc * cosd(l), rc * sind(l), rs) * 6378.14
    }
}

/// Altitude and azimuth (degrees, azimuth from north through east).
public struct Horizontal: Sendable, Hashable {
    public var alt: Double
    public var az: Double
    public init(alt: Double, az: Double) { self.alt = alt; self.az = az }
    public init(_ v: Vec3) {
        alt = asin(max(-1, min(1, v.z / v.length))) / deg
        az = norm360(atan2(v.y, v.x) / deg)
    }
    /// The direction as a unit vector (north, east, up).
    public var vector: Vec3 { Vec3(cosd(alt) * cosd(az), cosd(alt) * sind(az), sind(alt)) }
}

/// Atmospheric refraction to add to a true altitude (Saemundsson, as in Stellarium), degrees.
public func refraction(trueAltitude h: Double) -> Double {
    let a = max(h, -1.9)
    let r = 1.02 / tan((a + 10.3 / (a + 5.11)) * deg) + 0.0019279
    return max(0, r / 60)
}

/// One point in time at one place, with the per-instant quantities cached.
public struct SkyMoment: Sendable {
    public let jd: Double
    public let observer: Observer
    public let horizon: Mat3        // equatorial of date -> horizon
    public let precession: Mat3     // J2000 -> date
    /// J2000 direction -> horizon (precession then horizon).
    public let j2000ToHorizon: Mat3

    public init(date: Date, observer: Observer) {
        jd = AstroTime.jd(date)
        self.observer = observer
        horizon = observer.horizonMatrix(jd: jd)
        precession = precessionMatrix(t: AstroTime.t(jd))
        j2000ToHorizon = horizon * precession
    }

    public var date: Date { AstroTime.date(jd: jd) }

    public func horizontal(j2000 v: Vec3) -> Horizontal { Horizontal(j2000ToHorizon.apply(v)) }

    public var sun: Horizontal { Horizontal(horizon.apply(Sun.position(jd: jd).equatorial)) }

    /// Topocentric Moon (parallax included) and its distance from the observer, km.
    public var moon: (Horizontal, Double) {
        let g = Moon.position(jd: jd).geocentric - observer.geocentric(jd: jd)
        return (Horizontal(horizon.apply(g)), g.length)
    }

    public func planet(_ p: Planet) -> Horizontal { Horizontal(j2000ToHorizon.apply(p.state(jd: jd).j2000)) }
}
