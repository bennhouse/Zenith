import Foundation

// Everything time-based comes from one mechanism: sample altitude and azimuth at a fixed step
// over a window, then interpolate the crossings. It covers circumpolar objects, objects that never
// rise and nights without astronomical darkness without special cases.

public struct Sample: Sendable {
    public let date: Date
    public let pos: Horizontal
}

/// The light of the sky, from the Sun's altitude.
public enum LightPhase: Int, Sendable, CaseIterable, Comparable {
    case night, astronomical, nautical, blue, golden, day

    public static func < (a: LightPhase, b: LightPhase) -> Bool { a.rawValue < b.rawValue }

    public init(sunAltitude h: Double) {
        self = h < -18 ? .night : h < -12 ? .astronomical : h < -6 ? .nautical : h < -4 ? .blue : h < 6 ? .golden : .day
    }

    /// Sun altitudes where the light changes: night | astronomical | nautical | blue | golden | day.
    public static let thresholds: [Double] = [-18, -12, -6, -4, 6]

    /// Stretches of one light, with edges where the Sun crosses a threshold (interpolated between samples,
    /// so an edge is within seconds of the true crossing, not one sample step).
    public static func bands(_ sun: [Sample]) -> [(phase: LightPhase, from: Date, to: Date)] {
        guard let first = sun.first else { return [] }
        var out: [(phase: LightPhase, from: Date, to: Date)] = []
        var phase = LightPhase(sunAltitude: first.pos.alt), from = first.date
        for i in 1..<sun.count {
            let a = sun[i - 1], b = sun[i]
            let next = LightPhase(sunAltitude: b.pos.alt)
            guard next != phase else { continue }
            // Every threshold crossed in this step, in time order (the Sun can cross several in one step).
            let lo = min(a.pos.alt, b.pos.alt), hi = max(a.pos.alt, b.pos.alt)
            var crossings = thresholds.filter { $0 > lo && $0 <= hi }.map { th -> Date in
                let f = (th - a.pos.alt) / (b.pos.alt - a.pos.alt)
                return a.date.addingTimeInterval(b.date.timeIntervalSince(a.date) * f)
            }
            crossings.sort()
            for c in crossings {
                let after = LightPhase(sunAltitude: a.pos.alt + (b.pos.alt - a.pos.alt) * (c.timeIntervalSince(a.date) + 0.001) / b.date.timeIntervalSince(a.date))
                out.append((phase, from, c)); phase = after; from = c
            }
            phase = next
        }
        out.append((phase, from, sun.last!.date))
        return out.filter { $0.to > $0.from }
    }

    public var italian: String {
        switch self {
        case .night: "Notte astronomica"
        case .astronomical: "Crepuscolo astronomico"
        case .nautical: "Crepuscolo nautico"
        case .blue: "Ora blu"
        case .golden: "Ora d'oro"
        case .day: "Giorno"
        }
    }

    public var short: String {
        switch self {
        case .night: "Notte"
        case .astronomical: "Astronomico"
        case .nautical: "Nautico"
        case .blue: "Ora blu"
        case .golden: "Ora d'oro"
        case .day: "Giorno"
        }
    }
}

public struct SkyEvent: Sendable, Identifiable, Hashable {
    public enum Kind: String, Sendable {
        case sunrise, sunset, goldenStart, goldenEnd, blueStart, blueEnd, civilDawn, civilDusk
        case nauticalDawn, nauticalDusk, astroDawn, astroDusk, moonrise, moonset, solarNoon
        case coreRise, coreSet, darkStart, darkEnd
    }
    public var id: String { "\(kind.rawValue)-\(date.timeIntervalSince1970)" }
    public let kind: Kind
    public let date: Date
    public let azimuth: Double?
    public let altitude: Double?

    public var title: String {
        switch kind {
        case .sunrise: "Alba"
        case .sunset: "Tramonto"
        case .goldenStart: "Inizia l'ora d'oro"
        case .goldenEnd: "Finisce l'ora d'oro"
        case .blueStart: "Inizia l'ora blu"
        case .blueEnd: "Finisce l'ora blu"
        case .civilDawn: "Aurora civile"
        case .civilDusk: "Fine crepuscolo civile"
        case .nauticalDawn: "Aurora nautica"
        case .nauticalDusk: "Fine crepuscolo nautico"
        case .astroDawn: "Fine della notte astronomica"
        case .astroDusk: "Inizia la notte astronomica"
        case .moonrise: "Sorge la Luna"
        case .moonset: "Tramonta la Luna"
        case .solarNoon: "Mezzogiorno solare"
        case .coreRise: "Il nucleo della Via Lattea sale sopra 10°"
        case .coreSet: "Il nucleo della Via Lattea scende sotto 10°"
        case .darkStart: "Cielo buio senza Luna"
        case .darkEnd: "Fine del cielo buio"
        }
    }

    public var symbol: String {
        switch kind {
        case .sunrise: "sunrise"
        case .sunset: "sunset"
        case .goldenStart, .goldenEnd: "sun.horizon"
        case .blueStart, .blueEnd: "circle.lefthalf.filled"
        case .civilDawn, .civilDusk, .nauticalDawn, .nauticalDusk: "sun.haze"
        case .astroDawn, .astroDusk: "moon.stars"
        case .moonrise: "moonrise"
        case .moonset: "moonset"
        case .solarNoon: "sun.max"
        case .coreRise, .coreSet: "sparkles"
        case .darkStart, .darkEnd: "circle.dotted"
        }
    }
}

public struct MoonInfo: Sendable {
    public let fraction: Double
    public let waxing: Bool
    public let elongation: Double
    /// Days since new moon.
    public let age: Double

    public var phaseName: String {
        let e = elongation
        switch e {
        case ..<7, 353...: return "Luna nuova"
        case 7..<83: return "Falce crescente"
        case 83..<97: return "Primo quarto"
        case 97..<173: return "Gibbosa crescente"
        case 173..<187: return "Luna piena"
        case 187..<263: return "Gibbosa calante"
        case 263..<277: return "Ultimo quarto"
        default: return "Falce calante"
        }
    }

    public init(jd: Double) {
        let i = Moon.illumination(jd: jd)
        fraction = i.fraction; waxing = i.waxing; elongation = i.elongation
        age = i.elongation / 360 * 29.530589
    }
}

public struct MoonPhaseEvent: Sendable, Identifiable {
    public enum Kind: Int, Sendable { case new, firstQuarter, full, lastQuarter }
    public var id: Double { date.timeIntervalSince1970 }
    public let kind: Kind
    public let date: Date
    public var title: String {
        switch kind {
        case .new: "Luna nuova"
        case .firstQuarter: "Primo quarto"
        case .full: "Luna piena"
        case .lastQuarter: "Ultimo quarto"
        }
    }
}

public enum Planner {
    public static let step: TimeInterval = 120

    /// Altitude/azimuth of a target from `start` to `end`.
    /// For the Moon, `upperLimb` reports the altitude of its top edge (semidiameter from the distance),
    /// so crossings of -0.5667° are moonrise and moonset.
    public static func samples(_ target: Target, observer: Observer, from start: Date, to end: Date, step: TimeInterval = step, upperLimb: Bool = false) -> [Sample] {
        var out: [Sample] = []
        out.reserveCapacity(Int(end.timeIntervalSince(start) / step) + 2)
        // Fixed objects: one precession for the whole window.
        let prec = precessionMatrix(t: AstroTime.t(AstroTime.jd(start)))
        let fixed = target.j2000.map { prec.apply($0) }
        var t = start
        while t <= end {
            let jd = AstroTime.jd(t)
            let pos: Horizontal
            switch target.kind {
            case .sun: pos = Horizontal(observer.horizonMatrix(jd: jd).apply(Sun.position(jd: jd).equatorial))
            case .moon:
                let g = Moon.position(jd: jd).geocentric - observer.geocentric(jd: jd)
                var h = Horizontal(observer.horizonMatrix(jd: jd).apply(g))
                if upperLimb { h.alt += asin(1737.4 / g.length) / deg }
                pos = h
            case .planet(let p): pos = Horizontal(observer.horizonMatrix(jd: jd).apply(prec.apply(p.state(jd: jd).j2000)))
            default: pos = Horizontal(observer.horizonMatrix(jd: jd).apply(fixed!))
            }
            out.append(Sample(date: t, pos: pos))
            t += step
        }
        return out
    }

    /// Times where the altitude crosses `h`: (date, rising?).
    public static func crossings(_ s: [Sample], altitude h: Double) -> [(Date, Bool, Double)] {
        var out: [(Date, Bool, Double)] = []
        guard s.count > 1 else { return out }
        for i in 1..<s.count {
            let a = s[i - 1].pos.alt - h, b = s[i].pos.alt - h
            if (a < 0) != (b < 0) {
                let f = a / (a - b)
                let d = s[i - 1].date.addingTimeInterval(f * s[i].date.timeIntervalSince(s[i - 1].date))
                var az = s[i - 1].pos.az + f * angleDiff(s[i].pos.az, s[i - 1].pos.az)
                az = norm360(az)
                out.append((d, b > a, az))
            }
        }
        return out
    }

    static func angleDiff(_ a: Double, _ b: Double) -> Double {
        var d = (a - b).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 }
        if d < -180 { d += 360 }
        return d
    }

    /// Standard rise/set altitude of the Moon's centre, topocentric: refraction plus semidiameter.
    public static let moonHorizon = -(0.5667 + 0.259)
    public static let sunHorizon = -0.8333

    // MARK: Day and night

    /// Local midday of the day containing `date`, in `tz`.
    public static func midday(_ date: Date, tz: TimeZone) -> Date {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        return cal.date(bySettingHour: 12, minute: 0, second: 0, of: date) ?? date
    }

    public static func startOfDay(_ date: Date, tz: TimeZone) -> Date {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        return cal.startOfDay(for: date)
    }

    /// Sun and Moon events from `start` to `end`, in order.
    public static func events(observer: Observer, from start: Date, to end: Date, catalog: Catalog? = nil) -> [SkyEvent] {
        let sun = samples(Target.sun, observer: observer, from: start, to: end)
        let moon = samples(Target.moon, observer: observer, from: start, to: end)
        var ev: [SkyEvent] = []
        func add(_ h: Double, _ up: SkyEvent.Kind, _ down: SkyEvent.Kind, _ s: [Sample]) {
            for (d, rising, az) in crossings(s, altitude: h) {
                ev.append(SkyEvent(kind: rising ? up : down, date: d, azimuth: az, altitude: h))
            }
        }
        add(sunHorizon, .sunrise, .sunset, sun)
        add(6, .goldenEnd, .goldenStart, sun)
        add(-4, .goldenStart, .blueStart, sun)
        add(-6, .blueStart, .blueEnd, sun)
        add(-12, .nauticalDawn, .nauticalDusk, sun)
        add(-18, .astroDawn, .astroDusk, sun)
        add(-0.5667, .moonrise, .moonset, samples(Target.moon, observer: observer, from: start, to: end, upperLimb: true))
        // Solar noon: the highest sample (refined by a parabola through the neighbours).
        if let i = sun.indices.dropFirst().dropLast().first(where: { sun[$0].pos.alt >= sun[$0 - 1].pos.alt && sun[$0].pos.alt > sun[$0 + 1].pos.alt && sun[$0].pos.alt > 0 }) {
            ev.append(SkyEvent(kind: .solarNoon, date: sun[i].date, azimuth: sun[i].pos.az, altitude: sun[i].pos.alt))
        }
        // Milky Way core above 10°.
        let core = samples(Target.core, observer: observer, from: start, to: end, step: 300)
        add(10, .coreRise, .coreSet, core)
        // Dark sky without the Moon: Sun below -18° and Moon below the horizon.
        var wasDark: Bool? = nil
        for (s, m) in zip(sun, moon) {
            let dark = s.pos.alt < -18 && m.pos.alt < moonHorizon
            if let w = wasDark, w != dark { ev.append(SkyEvent(kind: dark ? .darkStart : .darkEnd, date: s.date, azimuth: nil, altitude: nil)) }
            wasDark = dark
        }
        return ev.sorted { $0.date < $1.date }
    }

    // MARK: Moon phases

    /// The next principal phases after `date`.
    public static func moonPhases(after date: Date, count: Int = 8) -> [MoonPhaseEvent] {
        var out: [MoonPhaseEvent] = []
        var t = date
        func elong(_ d: Date) -> Double { Moon.illumination(jd: AstroTime.jd(d)).elongation }
        var prev = elong(t)
        while out.count < count {
            let next = t.addingTimeInterval(6 * 3600)
            let e = elong(next)
            for (k, target) in [(MoonPhaseEvent.Kind.new, 0.0), (.firstQuarter, 90), (.full, 180), (.lastQuarter, 270)] {
                let a = angleDiff(prev, target), b = angleDiff(e, target)
                if a < 0 && b >= 0 && abs(a - b) < 90 {
                    var lo = t, hi = next
                    for _ in 0..<20 {
                        let mid = lo.addingTimeInterval(hi.timeIntervalSince(lo) / 2)
                        if angleDiff(elong(mid), target) < 0 { lo = mid } else { hi = mid }
                    }
                    out.append(MoonPhaseEvent(kind: k, date: hi))
                }
            }
            prev = e; t = next
        }
        return out
    }
}

public extension Target {
    static let sun = Target(id: "sun", kind: .sun, name: "Sole", detail: "", mag: -26.7, j2000: nil, keys: [])
    static let moon = Target(id: "moon", kind: .moon, name: "Luna", detail: "", mag: -12, j2000: nil, keys: [])
    static let core = Target(id: "gc", kind: .galacticCenter, name: "Nucleo della Via Lattea", detail: "", mag: nil, j2000: Catalog.galacticCenter, keys: [])
}

// MARK: Visibility of one target through one night

public struct NightVisibility: Sendable {
    public enum Verdict: Sendable {
        case excellent, good, low, onlyTwilight, neverDark, belowHorizon
        public var italian: String {
            switch self {
            case .excellent: "Ottima"
            case .good: "Buona"
            case .low: "Bassa sull'orizzonte"
            case .onlyTwilight: "Solo nel crepuscolo"
            case .neverDark: "Nessun buio astronomico"
            case .belowHorizon: "Non sorge di notte"
            }
        }
    }

    public let target: Target
    /// Local noon to local noon, sampled.
    public let samples: [Sample]
    public let sun: [Sample]
    public let moon: [Sample]
    public let minAltitude: Double
    public let rise: (Date, Double)?
    public let set: (Date, Double)?
    /// Highest point of the night window (sunset to sunrise).
    public let best: Sample?
    public let culmination: Sample?
    /// Periods with the target above `minAltitude` and the Sun below -18° (-12° if the night never gets darker).
    public let visible: [ClosedRange<Date>]
    public let visibleWithoutMoon: TimeInterval
    public let darkThreshold: Double
    public let verdict: Verdict
    public let moonSeparation: Double?
    public let moonAtBest: MoonInfo?

    public var visibleDuration: TimeInterval { visible.reduce(0) { $0 + $1.upperBound.timeIntervalSince($1.lowerBound) } }

    /// The samples inside the visible periods (for the compass arc).
    public var visibleSamples: [Sample] { samples.filter { s in visible.contains { $0.contains(s.date) } } }

    public init(target: Target, observer: Observer, night: Date, tz: TimeZone, minAltitude: Double = 20) {
        self.target = target
        self.minAltitude = minAltitude
        let start = Planner.midday(night, tz: tz)
        let end = start.addingTimeInterval(86400)
        let samples = Planner.samples(target, observer: observer, from: start, to: end)
        let sun = Planner.samples(.sun, observer: observer, from: start, to: end)
        let moon = Planner.samples(.moon, observer: observer, from: start, to: end)
        self.samples = samples; self.sun = sun; self.moon = moon
        let minSun = sun.map(\.pos.alt).min() ?? 0
        let thr: Double = minSun < -18 ? -18 : -12
        darkThreshold = thr
        let horizon: Double = target.kind == .moon ? Planner.moonHorizon : target.kind == .sun ? Planner.sunHorizon : 0
        let cross = Planner.crossings(samples, altitude: horizon)
        rise = cross.first { $0.1 }.map { ($0.0, $0.2) }
        set = cross.first { !$0.1 }.map { ($0.0, $0.2) }
        culmination = samples.max { $0.pos.alt < $1.pos.alt }

        var periods: [ClosedRange<Date>] = []
        var open: Date? = nil
        var noMoon: TimeInterval = 0
        for (i, s) in samples.enumerated() {
            let ok = s.pos.alt >= minAltitude && sun[i].pos.alt < thr
            if ok && moon[i].pos.alt < Planner.moonHorizon { noMoon += Planner.step }
            if ok, open == nil { open = s.date }
            if !ok, let o = open { periods.append(o...s.date); open = nil }
        }
        if let o = open, let last = samples.last { periods.append(o...last.date) }
        visible = periods
        visibleWithoutMoon = noMoon

        let nightIdx = samples.indices.filter { sun[$0].pos.alt < -6 }
        let bestDark = samples.indices.filter { sun[$0].pos.alt < thr }.max { samples[$0].pos.alt < samples[$1].pos.alt }
        let bestI = bestDark ?? nightIdx.max { samples[$0].pos.alt < samples[$1].pos.alt }
        best = bestI.map { samples[$0] }

        if let i = bestI {
            let m = moon[i]
            moonSeparation = acos(max(-1, min(1, samples[i].pos.vector.dot(m.pos.vector)))) / deg
            moonAtBest = MoonInfo(jd: AstroTime.jd(samples[i].date))
        } else {
            moonSeparation = nil; moonAtBest = nil
        }

        let maxDarkAlt = bestDark.map { samples[$0].pos.alt } ?? -90
        let maxNightAlt = nightIdx.map { samples[$0].pos.alt }.max() ?? -90
        if minSun > -12 && target.kind != .sun { verdict = maxNightAlt > 0 ? .neverDark : .belowHorizon }
        else if maxDarkAlt >= 45 && periods.reduce(0, { $0 + $1.upperBound.timeIntervalSince($1.lowerBound) }) > 3600 { verdict = .excellent }
        else if maxDarkAlt >= minAltitude { verdict = .good }
        else if maxDarkAlt > 0 { verdict = .low }
        else if maxNightAlt > 0 { verdict = .onlyTwilight }
        else { verdict = .belowHorizon }
    }
}

// MARK: The year at a glance

public struct YearNight: Sendable, Identifiable {
    public var id: Date { date }
    public let date: Date
    /// Hours with the target high enough in a dark sky.
    public let darkHours: Double
    /// Of those, hours with the Moon down.
    public let moonlessHours: Double
    public let moonFraction: Double
}

public enum YearPlanner {
    /// One value per night for `days` nights from `start`, 10-minute steps from 17:00 to 07:00 local... in practice
    /// from local noon to noon, sampled where the Sun is below -18°.
    public static func nights(_ target: Target, observer: Observer, from start: Date, days: Int = 365, tz: TimeZone, minAltitude: Double = 20) -> [YearNight] {
        var out: [YearNight] = []
        let step: TimeInterval = 900
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        let fixed = target.j2000
        for n in 0..<days {
            guard let day = cal.date(byAdding: .day, value: n, to: start) else { continue }
            let noon = Planner.midday(day, tz: tz)
            var dark = 0.0, moonless = 0.0
            var t = noon.addingTimeInterval(3 * 3600)
            let end = noon.addingTimeInterval(21 * 3600)
            let prec = precessionMatrix(t: AstroTime.t(AstroTime.jd(noon)))
            let fv = fixed.map { prec.apply($0) }
            while t < end {
                let jd = AstroTime.jd(t)
                let h = observer.horizonMatrix(jd: jd)
                let sunAlt = Horizontal(h.apply(Sun.position(jd: jd).equatorial)).alt
                if sunAlt < -18 {
                    let alt: Double
                    if let fv { alt = Horizontal(h.apply(fv)).alt }
                    else {
                        switch target.kind {
                        case .planet(let p): alt = Horizontal(h.apply(prec.apply(p.state(jd: jd).j2000))).alt
                        case .moon: alt = Horizontal(h.apply(Moon.position(jd: jd).geocentric - observer.geocentric(jd: jd))).alt
                        default: alt = -90
                        }
                    }
                    if alt >= minAltitude {
                        dark += step / 3600
                        let m = Horizontal(h.apply(Moon.position(jd: jd).geocentric - observer.geocentric(jd: jd))).alt
                        if m < Planner.moonHorizon { moonless += step / 3600 }
                    }
                }
                t += step
            }
            let mf = Moon.illumination(jd: AstroTime.jd(noon.addingTimeInterval(12 * 3600))).fraction
            out.append(YearNight(date: day, darkHours: dark, moonlessHours: moonless, moonFraction: mf))
        }
        return out
    }
}

// MARK: The coming nights

public struct NightOutlook: Sendable, Identifiable {
    public var id: Date { date }
    public let date: Date
    /// Sun below -18°.
    public let astroDark: TimeInterval
    /// Sun below -18° and Moon down.
    public let moonlessDark: TimeInterval
    public let moon: MoonInfo
    public let darkStart: Date?
    public let darkEnd: Date?

    public init(date: Date, observer: Observer, tz: TimeZone) {
        self.date = date
        let start = Planner.midday(date, tz: tz)
        let end = start.addingTimeInterval(86400)
        let step: TimeInterval = 300
        let sun = Planner.samples(.sun, observer: observer, from: start, to: end, step: step)
        let moon = Planner.samples(.moon, observer: observer, from: start, to: end, step: step)
        var dark = 0.0, moonless = 0.0
        var first: Date?, last: Date?
        for (s, m) in zip(sun, moon) where s.pos.alt < -18 {
            dark += step
            if m.pos.alt < Planner.moonHorizon { moonless += step }
            if first == nil { first = s.date }
            last = s.date
        }
        astroDark = dark; moonlessDark = moonless
        darkStart = first; darkEnd = last
        self.moon = MoonInfo(jd: AstroTime.jd(start.addingTimeInterval(12 * 3600)))
    }
}

// MARK: Tonight's best targets

public struct Recommendation: Sendable, Identifiable {
    public var id: String { target.id }
    public let target: Target
    public let bestAltitude: Double
    public let bestTime: Date
    public let bestAzimuth: Double
    public let hours: Double
}

public enum Recommender {
    /// Deep-sky objects and planets well placed in tonight's dark window, highest and brightest first.
    public static func tonight(catalog: Catalog, observer: Observer, night: Date, tz: TimeZone, minAltitude: Double = 30, limit: Int = 30) -> [Recommendation] {
        let start = Planner.midday(night, tz: tz)
        let end = start.addingTimeInterval(86400)
        let step: TimeInterval = 900
        let sun = Planner.samples(.sun, observer: observer, from: start, to: end, step: step)
        var darkTimes = sun.filter { $0.pos.alt < -18 }.map(\.date)
        if darkTimes.isEmpty { darkTimes = sun.filter { $0.pos.alt < -12 }.map(\.date) }
        guard !darkTimes.isEmpty else { return [] }
        let mats = darkTimes.map { SkyMoment(date: $0, observer: observer) }
        var out: [Recommendation] = []
        for t in catalog.targets {
            switch t.kind {
            case .dso(let id):
                guard let d = catalog.dsos.first(where: { $0.id == id }), d.messier != nil || !d.italian.isEmpty || (d.mag ?? 99) <= 7.5 else { continue }
            case .planet(let p) where p != .neptune && p != .uranus: break
            case .galacticCenter: break
            default: continue
            }
            var bestAlt = -90.0, bestI = 0, count = 0
            for (i, m) in mats.enumerated() {
                let h = t.horizontal(m)
                if h.alt > bestAlt { bestAlt = h.alt; bestI = i }
                if h.alt >= minAltitude { count += 1 }
            }
            guard bestAlt >= minAltitude else { continue }
            let az = t.horizontal(mats[bestI]).az
            out.append(Recommendation(target: t, bestAltitude: bestAlt, bestTime: darkTimes[bestI], bestAzimuth: az, hours: Double(count) * step / 3600))
        }
        func score(_ r: Recommendation) -> Double {
            let mag = r.target.mag ?? 6
            return r.bestAltitude / 90 * 2 + min(r.hours, 6) / 6 - mag / 6 + (r.target.isSolarSystem ? 1 : 0)
        }
        return out.sorted { score($0) > score($1) }.prefix(limit).map { $0 }
    }
}

// MARK: Formatting helpers

public enum Compass {
    public static let points16 = ["N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE", "S", "SSO", "SO", "OSO", "O", "ONO", "NO", "NNO"]
    public static func name(_ az: Double) -> String { points16[Int((norm360(az) + 11.25) / 22.5) % 16] }
}
