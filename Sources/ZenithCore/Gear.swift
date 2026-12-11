import Foundation

// Cameras and lenses from Darkroom (read only): its library and the JuzaPhoto sheets it caches.
// They give the framing rectangle in the sky view and the longest exposure without star trails.

public struct Camera: Sendable, Hashable, Identifiable, Codable {
    public var id: String { name }
    public var name: String
    /// Sensor width and height, mm.
    public var width: Double
    public var height: Double
    public var megapixels: Double
    public init(name: String, width: Double, height: Double, megapixels: Double) {
        self.name = name; self.width = width; self.height = height; self.megapixels = megapixels
    }

    public var crop: Double { 43.27 / (width * width + height * height).squareRoot() }
    /// Pixel pitch, µm.
    public var pixelPitch: Double { width / (megapixels * 1e6 * width / height).squareRoot() * 1000 }

    public static let fullFrame = Camera(name: "Pieno formato 24 MP", width: 35.9, height: 24, megapixels: 24)
}

public struct Lens: Sendable, Hashable, Identifiable, Codable {
    public var id: String { name }
    public var name: String
    public var minFocal: Double
    public var maxFocal: Double
    public var maxAperture: Double
    public init(name: String, minFocal: Double, maxFocal: Double, maxAperture: Double) {
        self.name = name; self.minFocal = minFocal; self.maxFocal = maxFocal; self.maxAperture = maxAperture
    }
}

public enum Exposure {
    /// The "NPF rule" (Frédéric Michaud, Société Astronomique de France), simple form: the longest
    /// exposure in seconds before stars trail visibly at the pixel level. `declination` widens it
    /// away from the celestial equator.
    public static func npf(focal: Double, aperture: Double, pitch: Double, declination: Double = 0) -> Double {
        (35 * aperture + 30 * pitch) / focal / max(0.2, cos(declination * deg))
    }

    /// The old "500 rule", for comparison (prints at screen size).
    public static func rule500(focal: Double, crop: Double) -> Double { 500 / (focal * crop) }

    /// Field of view (degrees) of a sensor dimension at a focal length.
    public static func fov(_ size: Double, focal: Double) -> Double { 2 * atan(size / (2 * focal)) / deg }
}

public enum DarkroomGear {
    public static var libraryURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Darkroom/library.json")
    }
    static var sheets: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/local.darkroom.Darkroom/juza/sheets")
    }

    /// Cameras and lenses in Darkroom; empty if Darkroom isn't there.
    public static func load() -> (cameras: [Camera], lenses: [Lens]) {
        struct Lib: Decodable { struct G: Decodable { let kind: String; let name: String; let juzaSlug: String? }; let gear: [G] }
        guard let d = try? Data(contentsOf: libraryURL), let lib = try? JSONDecoder().decode(Lib.self, from: d) else { return ([], []) }
        var cams: [Camera] = [], lenses: [Lens] = []
        for g in lib.gear {
            let intro = g.juzaSlug.flatMap { sheetIntro($0) } ?? ""
            if g.kind == "body" {
                cams.append(camera(name: g.name, intro: intro))
            } else if g.kind == "lens", let l = lens(name: g.name) {
                lenses.append(l)
            }
        }
        return (cams, lenses)
    }

    static func sheetIntro(_ slug: String) -> String? {
        guard let d = try? Data(contentsOf: sheets.appendingPathComponent(slug + ".json")),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        return o["intro"] as? String
    }

    /// "sensore FF (1.0x) da 33 megapixels" -> full frame, 33 MP. APS-C 1.5x/1.6x and Micro 4/3 too.
    public static func camera(name: String, intro: String) -> Camera {
        let crop = firstNumber(intro, after: "(", before: "x)") ?? 1
        let mp = firstNumber(intro, after: "da ", before: " megapixel") ?? 24
        // Micro 4/3 is 4:3, the others 3:2.
        if crop >= 1.9 { return Camera(name: name, width: 17.3, height: 13, megapixels: mp) }
        return Camera(name: name, width: 35.9 / crop, height: 24 / crop, megapixels: mp)
    }

    /// Focal range and maximum aperture from a lens name: "Tamron 28-75mm f/2.8", "Viltrox AF 16mm f/1.8".
    public static func lens(name: String) -> Lens? {
        let s = name.replacingOccurrences(of: ",", with: ".")
        guard let mm = s.range(of: #"(\d+(\.\d+)?)(-(\d+(\.\d+)?))?\s?mm"#, options: .regularExpression) else { return nil }
        let parts = s[mm].replacingOccurrences(of: "mm", with: "").trimmingCharacters(in: .whitespaces).split(separator: "-").compactMap { Double($0) }
        guard let lo = parts.first else { return nil }
        var f = 2.8
        if let ap = s.range(of: #"[fF]/\s?\d+(\.\d+)?"#, options: .regularExpression) ?? s.range(of: #"\b[fF]\d+(\.\d+)?\b"#, options: .regularExpression) {
            f = Double(s[ap].filter { "0123456789.".contains($0) }) ?? 2.8
        }
        return Lens(name: name, minFocal: lo, maxFocal: parts.last ?? lo, maxAperture: f)
    }

    static func firstNumber(_ s: String, after: String, before: String) -> Double? {
        guard let b = s.range(of: before) else { return nil }
        let head = s[..<b.lowerBound]
        guard let a = head.range(of: after, options: .backwards) else { return nil }
        return Double(head[a.upperBound...].trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
    }
}
