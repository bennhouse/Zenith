import SwiftUI
import ZenithCore

// MARK: Data colours (Studio Matte allows colour where it is data: the light of the sky).

extension LightPhase {
    var color: Color {
        switch self {
        case .night: Color(red: 0.055, green: 0.065, blue: 0.10)
        case .astronomical: Color(red: 0.10, green: 0.13, blue: 0.21)
        case .nautical: Color(red: 0.16, green: 0.23, blue: 0.37)
        case .blue: Color(red: 0.26, green: 0.38, blue: 0.62)
        case .golden: Color(red: 0.79, green: 0.60, blue: 0.33)
        case .day: Color(red: 0.42, green: 0.47, blue: 0.52)
        }
    }
}

extension Color {
    static let sunLine = Color(red: 0.93, green: 0.76, blue: 0.42)
    static let moonLine = Color(white: 0.82)
    static let targetLine = Color(red: 0.55, green: 0.78, blue: 0.95)
    static let coreLine = Color(red: 0.78, green: 0.62, blue: 0.86)
}

// MARK: Moon

/// The Moon as seen from the northern hemisphere: lit on the right when waxing.
struct MoonGlyph: View {
    let fraction: Double
    let waxing: Bool
    var size: CGFloat = 28
    /// Degrees; turns the terminator (for the sky view, where the lit side faces the Sun).
    var rotation: Double = 0

    var body: some View {
        Canvas { ctx, sz in
            let r = min(sz.width, sz.height) / 2
            let c = CGPoint(x: sz.width / 2, y: sz.height / 2)
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(Color(white: 0.16)))
            ctx.translateBy(x: c.x, y: c.y)
            ctx.rotate(by: .degrees(rotation))
            ctx.fill(MoonGlyph.litPath(r: r, fraction: fraction, waxing: waxing), with: .color(Color(white: 0.86)))
            ctx.stroke(Path(ellipseIn: CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r)), with: .color(Color.white.opacity(0.10)), lineWidth: 0.75)
        }
        .frame(width: size, height: size)
        .accessibilityLabel("Luna illuminata al \(Fmt.percent(fraction))")
    }

    /// Lit part of a disc of radius `r` centred at the origin.
    static func litPath(r: CGFloat, fraction k: Double, waxing: Bool) -> Path {
        let s: CGFloat = waxing ? 1 : -1
        var p = Path()
        let n = 48
        for i in 0...n {
            let t = Double(i) / Double(n) * .pi
            let pt = CGPoint(x: s * r * CGFloat(sin(t)), y: -r * CGFloat(cos(t)))
            i == 0 ? p.move(to: pt) : p.addLine(to: pt)
        }
        for i in 0...n {
            let t = .pi - Double(i) / Double(n) * .pi
            p.addLine(to: CGPoint(x: s * r * CGFloat((1 - 2 * k) * sin(t)), y: -r * CGFloat(cos(t))))
        }
        p.closeSubpath()
        return p
    }
}

// MARK: Dome compass

/// The sky seen from above: the horizon is the circle, the zenith the centre, North up.
/// Each track is a path across the sky; the part in `bright` ranges is drawn strong.
struct DomeTrack: Identifiable {
    let id: String
    let samples: [Sample]
    let color: Color
    var bright: [ClosedRange<Date>] = []
    var dashed = false
    var label: String? = nil
}

struct DomeMarker: Identifiable {
    var id: String { "\(label)-\(az)" }
    let az: Double
    let alt: Double
    let label: String
    let color: Color
    var filled = true
}

struct DomeCompass: View {
    var tracks: [DomeTrack]
    var markers: [DomeMarker] = []
    /// Rays on the horizon (sunrise/sunset directions).
    var rays: [(Double, Color)] = []
    var minAltitude: Double? = nil
    /// Where the object is at the moment under the pointer in the altitude chart.
    var cursor: (az: Double, alt: Double, color: Color)? = nil

    var body: some View {
        Canvas { ctx, sz in
            let r = min(sz.width, sz.height) / 2 - 18
            let c = CGPoint(x: sz.width / 2, y: sz.height / 2)
            func point(_ az: Double, _ alt: Double) -> CGPoint {
                let rr = r * CGFloat((90 - max(alt, -4)) / 90)
                return CGPoint(x: c.x + rr * CGFloat(sin(az * deg)), y: c.y - rr * CGFloat(cos(az * deg)))
            }
            // Rings: horizon, 30°, 60°; and the minimum altitude.
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(Color.well))
            for a in [30.0, 60.0] {
                let rr = r * CGFloat((90 - a) / 90)
                ctx.stroke(Path(ellipseIn: CGRect(x: c.x - rr, y: c.y - rr, width: 2 * rr, height: 2 * rr)), with: .color(Color.white.opacity(0.06)), lineWidth: 1)
            }
            if let m = minAltitude {
                let rr = r * CGFloat((90 - m) / 90)
                ctx.stroke(Path(ellipseIn: CGRect(x: c.x - rr, y: c.y - rr, width: 2 * rr, height: 2 * rr)), with: .color(Color.white.opacity(0.10)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(Color.white.opacity(0.22)), lineWidth: 1)
            // Ticks every 10°, cardinal letters.
            for a in stride(from: 0.0, to: 360, by: 10) {
                let long = a.truncatingRemainder(dividingBy: 45) == 0
                var p = Path()
                p.move(to: CGPoint(x: c.x + (r - (long ? 7 : 3)) * CGFloat(sin(a * deg)), y: c.y - (r - (long ? 7 : 3)) * CGFloat(cos(a * deg))))
                p.addLine(to: CGPoint(x: c.x + r * CGFloat(sin(a * deg)), y: c.y - r * CGFloat(cos(a * deg))))
                ctx.stroke(p, with: .color(Color.white.opacity(long ? 0.35 : 0.15)), lineWidth: 1)
            }
            // Rectangles already taken by text: marker labels go where they overlap nothing.
            var taken: [CGRect] = []
            for (a, s) in [(0.0, "N"), (90, "E"), (180, "S"), (270, "O")] {
                let pt = CGPoint(x: c.x + (r + 10) * CGFloat(sin(a * deg)), y: c.y - (r + 10) * CGFloat(cos(a * deg)))
                let t = ctx.resolve(Text(s).font(.system(size: 10, weight: .semibold)).foregroundStyle(a == 0 ? Color.strong : Color.soft))
                let size = t.measure(in: CGSize(width: 100, height: 20))
                taken.append(CGRect(x: pt.x - size.width / 2 - 2, y: pt.y - size.height / 2 - 1, width: size.width + 4, height: size.height + 2))
                ctx.draw(t, at: pt)
            }
            for (az, col) in rays {
                var p = Path()
                p.move(to: c)
                p.addLine(to: point(az, 0))
                ctx.stroke(p, with: .color(col.opacity(0.55)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            }
            // Tracks.
            for t in tracks {
                var dim = Path(), lit = Path()
                var lastDim = false, lastLit = false
                for s in t.samples {
                    let up = s.pos.alt > -1
                    let isLit = up && t.bright.contains { $0.contains(s.date) }
                    let pt = point(s.pos.az, s.pos.alt)
                    if up && !isLit { lastDim ? dim.addLine(to: pt) : dim.move(to: pt) }
                    if isLit { lastLit ? lit.addLine(to: pt) : lit.move(to: pt) }
                    lastDim = up && !isLit
                    lastLit = isLit
                }
                let style = StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round, dash: t.dashed ? [3, 3] : [])
                ctx.stroke(dim, with: .color(t.color.opacity(0.35)), style: style)
                ctx.stroke(lit, with: .color(t.color), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            }
            // The tracks too are kept clear of labels, so no time is written across a line.
            var lineSpots: [CGRect] = []
            for t in tracks {
                for s in t.samples where s.pos.alt > -1 {
                    let pt = point(s.pos.az, s.pos.alt)
                    lineSpots.append(CGRect(x: pt.x - 2, y: pt.y - 2, width: 4, height: 4))
                }
            }
            let shown = markers.filter { $0.alt > -2 }
            for m in shown {
                let pt = point(m.az, m.alt)
                let rect = CGRect(x: pt.x - 4, y: pt.y - 4, width: 8, height: 8)
                if m.filled { ctx.fill(Path(ellipseIn: rect), with: .color(m.color)) }
                ctx.stroke(Path(ellipseIn: rect), with: .color(m.color), lineWidth: 1.2)
                taken.append(rect.insetBy(dx: -1, dy: -1))
            }
            for m in shown where !m.label.isEmpty {
                let pt = point(m.az, m.alt)
                let t = ctx.resolve(Text(m.label).font(.system(size: 10, weight: .medium)).foregroundStyle(Color.soft).monospacedDigit())
                let size = t.measure(in: CGSize(width: 200, height: 20))
                // Candidates: towards the centre first, above then below, then outwards, then further away.
                let inward: CGFloat = pt.x > c.x ? -1 : 1
                var candidates: [CGRect] = []
                for dist in [CGFloat(10), 22, 34] {
                    for side in [inward, -inward] {
                        for dy in [-dist, dist - 2] {
                            let x = side > 0 ? pt.x + 6 : pt.x - 6 - size.width
                            candidates.append(CGRect(x: x, y: pt.y + dy - size.height / 2, width: size.width, height: size.height))
                        }
                    }
                }
                let inside = CGRect(origin: .zero, size: sz)
                let free = { (r: CGRect, lines: Bool) in inside.contains(r) && !taken.contains { $0.intersects(r) } && (!lines || !lineSpots.contains { $0.intersects(r) }) }
                let spot = candidates.first { free($0, true) } ?? candidates.first { free($0, false) } ?? candidates[0]
                taken.append(spot.insetBy(dx: -2, dy: -1))
                ctx.draw(t, in: spot)
            }
            // Zenith.
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - 1.5, y: c.y - 1.5, width: 3, height: 3)), with: .color(Color.white.opacity(0.3)))
            if let k = cursor, k.alt > -2 {
                let pt = point(k.az, k.alt)
                ctx.fill(Path(ellipseIn: CGRect(x: pt.x - 9, y: pt.y - 9, width: 18, height: 18)), with: .color(k.color.opacity(0.25)))
                let dot = CGRect(x: pt.x - 5, y: pt.y - 5, width: 10, height: 10)
                ctx.fill(Path(ellipseIn: dot), with: .color(k.color))
                ctx.stroke(Path(ellipseIn: dot), with: .color(Color.white.opacity(0.9)), lineWidth: 1.5)
            }
        }
    }
}

// MARK: Altitude through the night

/// Altitude from local noon to local noon over the light of the sky; hover gives the time.
struct AltitudeChart: View {
    let sun: [Sample]
    var moon: [Sample] = []
    var target: [Sample] = []
    var targetColor: Color = .targetLine
    var minAltitude: Double? = nil
    var tz: TimeZone
    var hover: Binding<Date?>? = nil
    var showSun = true
    var lowest: Double = -30
    /// Time and altitude in large type beside the pointer (the Plan page has its own readout).
    var callout = false

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let t0 = sun.first?.date ?? Date(), t1 = sun.last?.date ?? Date()
            let span = max(t1.timeIntervalSince(t0), 1)
            let top = 90.0, bottom = lowest
            let x: (Date) -> CGFloat = { CGFloat($0.timeIntervalSince(t0) / span) * w }
            let y: (Double) -> CGFloat = { CGFloat((top - $0) / (top - bottom)) * h }
            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    // Light of the sky, sample by sample.
                    for band in LightPhase.bands(sun) {
                        let r = CGRect(x: x(band.from), y: 0, width: x(band.to) - x(band.from) + 0.6, height: h)
                        ctx.fill(Path(r), with: .color(band.phase.color.opacity(0.55)))
                    }
                    // Ground below the horizon.
                    ctx.fill(Path(CGRect(x: 0, y: y(0), width: w, height: h - y(0))), with: .color(Color.black.opacity(0.45)))
                    for a in [30.0, 60.0] {
                        var p = Path(); p.move(to: CGPoint(x: 0, y: y(a))); p.addLine(to: CGPoint(x: w, y: y(a)))
                        ctx.stroke(p, with: .color(Color.white.opacity(0.06)), lineWidth: 1)
                    }
                    var hz = Path(); hz.move(to: CGPoint(x: 0, y: y(0))); hz.addLine(to: CGPoint(x: w, y: y(0)))
                    ctx.stroke(hz, with: .color(Color.white.opacity(0.25)), lineWidth: 1)
                    if let m = minAltitude {
                        var p = Path(); p.move(to: CGPoint(x: 0, y: y(m))); p.addLine(to: CGPoint(x: w, y: y(m)))
                        ctx.stroke(p, with: .color(Color.white.opacity(0.14)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    }
                    // The darkest night (Sun below -18°, no sunlight), named with its exact times: its colour
                    // is close to the astronomical twilight around it.
                    for band in LightPhase.bands(sun) where band.phase == .night {
                        let x0 = x(band.from), x1 = x(band.to)
                        for edge in [x0, x1] {
                            var p = Path(); p.move(to: CGPoint(x: edge, y: 0)); p.addLine(to: CGPoint(x: edge, y: h - 16))
                            ctx.stroke(p, with: .color(Color.white.opacity(0.10)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                        }
                        let label = Text("Notte \(Fmt.time(band.from, tz)) - \(Fmt.time(band.to, tz))")
                            .font(.system(size: TypeScale.small, weight: .medium)).monospacedDigit().foregroundStyle(Color.white.opacity(0.55))
                        let r = ctx.resolve(label)
                        if r.measure(in: CGSize(width: 400, height: 20)).width + 12 < x1 - x0 {
                            ctx.draw(r, at: CGPoint(x: (x0 + x1) / 2, y: 12))
                        }
                    }
                    // Hours.
                    var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
                    var t = cal.nextDate(after: t0, matching: DateComponents(minute: 0), matchingPolicy: .nextTime) ?? t0
                    while t < t1 {
                        let hr = cal.component(.hour, from: t)
                        if hr % 3 == 0 {
                            ctx.draw(Text(String(format: "%02d", hr)).font(.system(size: 10)).foregroundStyle(Color.quiet).monospacedDigit(),
                                     at: CGPoint(x: x(t), y: h - 7))
                        }
                        var p = Path(); p.move(to: CGPoint(x: x(t), y: h - 16)); p.addLine(to: CGPoint(x: x(t), y: h - (hr % 3 == 0 ? 20 : 17)))
                        ctx.stroke(p, with: .color(Color.white.opacity(0.2)), lineWidth: 1)
                        t = t.addingTimeInterval(3600)
                    }
                    func curve(_ s: [Sample], _ col: Color, width: CGFloat, dash: [CGFloat] = []) {
                        var p = Path()
                        for (i, smp) in s.enumerated() {
                            let pt = CGPoint(x: x(smp.date), y: y(max(smp.pos.alt, bottom)))
                            i == 0 ? p.move(to: pt) : p.addLine(to: pt)
                        }
                        ctx.stroke(p, with: .color(col), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round, dash: dash))
                    }
                    if showSun { curve(sun, Color.sunLine.opacity(0.8), width: 1.2) }
                    if !moon.isEmpty { curve(moon, Color.moonLine.opacity(0.75), width: 1.2, dash: [4, 3]) }
                    if !target.isEmpty { curve(target, targetColor, width: 2) }
                    if let d = hover?.wrappedValue, d >= t0, d <= t1 {
                        var p = Path(); p.move(to: CGPoint(x: x(d), y: 0)); p.addLine(to: CGPoint(x: x(d), y: h))
                        ctx.stroke(p, with: .color(Color.white.opacity(0.5)), lineWidth: 1)
                        // The object at that moment: a dot on its curve and, next to it, time and altitude in large type.
                        let s = target.isEmpty ? nil : sample(target, at: d)
                        let dotY = s.map { y(max($0.pos.alt, bottom)) } ?? h / 2
                        if s != nil {
                            let dot = CGRect(x: x(d) - 4.5, y: dotY - 4.5, width: 9, height: 9)
                            ctx.fill(Path(ellipseIn: dot), with: .color(targetColor))
                            ctx.stroke(Path(ellipseIn: dot), with: .color(Color.white.opacity(0.9)), lineWidth: 1.5)
                        }
                        if callout {
                            var line = Text(Fmt.time(d, tz)).font(.system(size: 15, weight: .semibold)).foregroundColor(Color.strong)
                            if let s {
                                line = line + Text("   \(Fmt.deg(s.pos.alt, digits: 1))").font(.system(size: 15, weight: .semibold)).foregroundColor(Color.strong)
                                    + Text("  \(Compass.name(s.pos.az))").font(.system(size: 12, weight: .medium)).foregroundColor(Color.soft)
                            }
                            let label = ctx.resolve(line.monospacedDigit())
                            let size = label.measure(in: CGSize(width: 300, height: 30))
                            let box = CGSize(width: size.width + 18, height: size.height + 10)
                            // Beside the dot, on the side with room; above it when there is space.
                            let right = x(d) + 12 + box.width < w
                            let bx = right ? x(d) + 12 : x(d) - 12 - box.width
                            let by = min(max(dotY - box.height - 8, 2), h - 20 - box.height)
                            let rect = CGRect(x: bx, y: by, width: box.width, height: box.height)
                            ctx.fill(Path(roundedRect: rect, cornerRadius: 7, style: .continuous), with: .color(Color(white: 0.08).opacity(0.92)))
                            ctx.stroke(Path(roundedRect: rect, cornerRadius: 7, style: .continuous), with: .color(Color.white.opacity(0.14)), lineWidth: 1)
                            ctx.draw(label, at: CGPoint(x: rect.midX, y: rect.midY))
                        }
                    }
                }
                ForEach([0.0, 30, 60], id: \.self) { a in
                    Text("\(Int(a))°").font(.system(size: 9)).foregroundStyle(Color.quiet).monospacedDigit()
                        .position(x: 12, y: y(a) - 7)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                guard let hover else { return }
                switch phase {
                case .active(let p): hover.wrappedValue = t0.addingTimeInterval(Double(p.x / w) * span)
                case .ended: hover.wrappedValue = nil
                }
            }
        }
    }
}

/// The sample nearest to a date.
func sample(_ s: [Sample], at d: Date) -> Sample? {
    guard let f = s.first, s.count > 1 else { return s.first }
    let step = s[1].date.timeIntervalSince(f.date)
    let i = Int((d.timeIntervalSince(f.date) / step).rounded())
    return s.indices.contains(i) ? s[i] : nil
}
