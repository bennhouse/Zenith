import Foundation

// MARK: ilMeteo.it

/// One hour of an ilMeteo forecast, as the site's hourly table gives it.
public struct ILMeteoHour: Sendable, Codable, Hashable {
    /// Start of the hour.
    public let date: Date
    public let symbol: Int
    public let temperature: Double?
    public let precipitation: String
    public let windDirection: String
    public let windKmh: Int?
    public let gustKmh: Int?
    public let visibility: String
    public let humidity: Int?
    public let pressure: Int?

    /// ilMeteo's weather symbols; 100 more is the night version of the same sky.
    public var sky: Sky { Sky(code: symbol % 100) }
    public var isNight: Bool { symbol >= 100 }

    public enum Sky: Int, Sendable, Codable {
        case clear, fewClouds, scattered, cloudy, overcast, lightRain, rain, snow, sleet, storm, fog, haze, hail, unknown

        init(code: Int) {
            switch code {
            case 1: self = .clear
            case 2: self = .fewClouds
            case 3: self = .scattered
            case 4, 5, 6, 7: self = .cloudy
            case 8: self = .overcast
            case 9: self = .lightRain
            case 10, 16: self = .rain
            case 11, 18: self = .snow
            case 12: self = .sleet
            case 13: self = .storm
            case 14: self = .fog
            case 15: self = .haze
            case 17: self = .hail
            default: self = .unknown
            }
        }

        public var italian: String {
            switch self {
            case .clear: "Sereno"
            case .fewClouds: "Poco nuvoloso"
            case .scattered: "Nubi sparse"
            case .cloudy: "Nuvoloso"
            case .overcast: "Coperto"
            case .lightRain: "Pioggia debole"
            case .rain: "Pioggia"
            case .snow: "Neve"
            case .sleet: "Pioggia mista a neve"
            case .storm: "Temporale"
            case .fog: "Nebbia"
            case .haze: "Foschia"
            case .hail: "Grandine"
            case .unknown: "-"
            }
        }

        public func symbol(night: Bool) -> String {
            switch self {
            case .clear: night ? "moon.stars.fill" : "sun.max.fill"
            case .fewClouds: night ? "cloud.moon.fill" : "cloud.sun.fill"
            case .scattered: night ? "cloud.moon.fill" : "cloud.sun.fill"
            case .cloudy: "cloud.fill"
            case .overcast: "smoke.fill"
            case .lightRain: "cloud.drizzle.fill"
            case .rain: "cloud.rain.fill"
            case .snow: "cloud.snow.fill"
            case .sleet: "cloud.sleet.fill"
            case .storm: "cloud.bolt.rain.fill"
            case .fog: "cloud.fog.fill"
            case .haze: "sun.haze.fill"
            case .hail: "cloud.hail.fill"
            case .unknown: "questionmark"
            }
        }

        /// 0 (clear) ... 1 (no chance) for the night outlook.
        public var badness: Double {
            switch self {
            case .clear: 0
            case .fewClouds: 0.2
            case .scattered: 0.45
            case .haze: 0.4
            case .cloudy: 0.75
            case .overcast, .lightRain, .rain, .snow, .sleet, .storm, .fog, .hail: 1
            case .unknown: 0.5
            }
        }
    }
}

public struct ILMeteoForecast: Sendable, Codable {
    /// "Sant'Anna di Valdieri (CN)"
    public let place: String
    public let pageURL: URL
    public let fetched: Date
    public let hours: [ILMeteoHour]
    public init(place: String, pageURL: URL, fetched: Date, hours: [ILMeteoHour]) {
        self.place = place; self.pageURL = pageURL; self.fetched = fetched; self.hours = hours
    }
}

public enum ILMeteo {
    static let ua = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    public static let base = URL(string: "https://www.ilmeteo.it")!
    /// Today, tomorrow, the day after, then days 3 to 6.
    public static let dayPaths = ["", "/domani", "/dopodomani", "/3", "/4", "/5", "/6"]

    static func get(_ url: URL) async throws -> (Data, URL) {
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        r.setValue(ua, forHTTPHeaderField: "User-Agent")
        r.setValue("it-IT,it;q=0.9", forHTTPHeaderField: "Accept-Language")
        let (d, resp) = try await URLSession.shared.data(for: r)
        guard let h = resp as? HTTPURLResponse, (200..<300).contains(h.statusCode) else { throw URLError(.badServerResponse) }
        return (d, h.url ?? url)
    }

    /// The comuni ilMeteo knows by that name: "Courmayeur (AO)".
    public static func suggest(_ name: String) async throws -> [String] {
        var c = URLComponents(url: base.appendingPathComponent("portale/ac_amp.php"), resolvingAgainstBaseURL: false)!
        c.percentEncodedQuery = "q=" + formEncode(name)
        let (d, _) = try await get(c.url!)
        struct R: Decodable { struct Item: Decodable { let results: [String] }; let items: [Item] }
        return (try? JSONDecoder().decode(R.self, from: d))?.items.first?.results ?? []
    }

    /// Picks the comune: same name (and province, if known), else the first suggestion.
    public static func choose(_ results: [String], name: String, province: String?) -> String? {
        let f = { (s: String) in s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        let n = f(name)
        func split(_ r: String) -> (String, String) {
            guard let o = r.lastIndex(of: "(") else { return (f(r), "") }
            return (f(String(r[..<o]).trimmingCharacters(in: .whitespaces)), String(r[r.index(after: o)...]).replacingOccurrences(of: ")", with: ""))
        }
        if let p = province?.uppercased(), let hit = results.first(where: { split($0).0 == n && split($0).1 == p }) { return hit }
        if let hit = results.first(where: { split($0).0 == n }) { return hit }
        return results.first
    }

    /// The forecast page of a comune ("Name (PR)"): ilMeteo's own search redirects to it.
    public static func pageURL(for comune: String) async throws -> URL {
        var c = URLComponents(url: base.appendingPathComponent("meteo/cerca"), resolvingAgainstBaseURL: false)!
        c.percentEncodedQuery = "citta=" + formEncode(comune)
        let (d, final) = try await get(c.url!)
        guard final.path.hasPrefix("/meteo/"), final.path != "/meteo/cerca",
              String(decoding: d, as: UTF8.self).contains("data-import_ts") else { throw URLError(.cannotFindHost) }
        return final
    }

    /// Every hour of the seven day pages.
    public static func forecast(comune: String, page: URL) async throws -> ILMeteoForecast {
        let pages = await withTaskGroup(of: (Int, Data?).self) { g in
            for (i, p) in dayPaths.enumerated() {
                g.addTask {
                    let u = URL(string: page.absoluteString + p)!
                    return (i, try? await get(u).0)
                }
            }
            var out: [(Int, Data?)] = []
            for await r in g { out.append(r) }
            return out.sorted { $0.0 < $1.0 }
        }
        var hours: [Date: ILMeteoHour] = [:]
        for (_, d) in pages {
            guard let d else { continue }
            for h in parse(String(decoding: d, as: UTF8.self)) where hours[h.date] == nil { hours[h.date] = h }
        }
        guard !hours.isEmpty else { throw URLError(.cannotParseResponse) }
        return ILMeteoForecast(place: comune, pageURL: page, fetched: Date(), hours: hours.values.sorted { $0.date < $1.date })
    }

    // MARK: Parsing

    /// The hourly rows of one day page. Three-hour rows are skipped when the hour has its own row.
    public static func parse(_ html: String) -> [ILMeteoHour] {
        guard let thead = html.range(of: "<thead>"), let theadEnd = html.range(of: "</thead>", range: thead.upperBound..<html.endIndex) else { return [] }
        let heads = html[thead.upperBound..<theadEnd.lowerBound].components(separatedBy: "<th").dropFirst().map { strip(String($0.drop { $0 != ">" }.dropFirst())) }
        func col(_ key: String) -> Int? { heads.firstIndex { $0.lowercased().hasPrefix(key.lowercased()) } }
        let iTemp = col("°C"), iRain = col("Precipitazioni"), iWind = col("Vento"), iVis = col("Visibilit"), iPress = col("Pressione"), iHum = col("UR")

        var rows: [(ILMeteoHour, Bool)] = []
        var search = html.startIndex..<html.endIndex
        while let tr = html.range(of: "<tr class=\"", range: search) {
            guard let close = html.range(of: "</tr>", range: tr.upperBound..<html.endIndex) else { break }
            search = close.upperBound..<html.endIndex
            let row = String(html[tr.lowerBound..<close.lowerBound])
            guard let tsS = attr(row, "data-import_ts"), let ts = Double(tsS) else { continue }
            let threeHour = row.hasPrefix("<tr class=\"forecast-dialog-open forecast_3h") || row.contains("forecast_3h ")
            let tds = row.components(separatedBy: "<td").dropFirst().map { String($0.drop { $0 != ">" }.dropFirst()) }
            func td(_ i: Int?) -> String { i.flatMap { tds.indices.contains($0) ? tds[$0] : nil } ?? "" }
            let symbol = attr(row, "data-simbolo").flatMap(Int.init) ?? 0
            let temp = Double(strip(td(iTemp)).replacingOccurrences(of: ",", with: "."))
            let wind = td(iWind)
            let windText = strip(wind)
            let dir = windText.split(separator: " ").first.map(String.init) ?? ""
            let nums = windText.split(separator: " ").compactMap { Int($0) }
            let h = ILMeteoHour(date: Date(timeIntervalSince1970: ts), symbol: symbol, temperature: temp,
                                precipitation: strip(td(iRain)).replacingOccurrences(of: "- assenti -", with: "assenti"),
                                windDirection: dir, windKmh: nums.first, gustKmh: nums.count > 1 ? nums[1] : nil,
                                visibility: strip(td(iVis)), humidity: Int(strip(td(iHum))), pressure: Int(strip(td(iPress))))
            rows.append((h, threeHour))
        }
        let hourly = Set(rows.filter { !$0.1 }.map { $0.0.date })
        return rows.filter { !$0.1 || !hourly.contains($0.0.date) }.map(\.0)
    }

    static func formEncode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    static func attr(_ s: String, _ name: String) -> String? {
        guard let r = s.range(of: name + "=\"") else { return nil }
        let rest = s[r.upperBound...]
        return rest.firstIndex(of: "\"").map { String(rest[..<$0]) }
    }

    static func strip(_ s: String) -> String {
        var out = ""
        var inTag = false
        for c in s {
            if c == "<" { inTag = true; out.append(" ") } else if c == ">" { inTag = false } else if !inTag { out.append(c) }
        }
        return out.replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&deg;", with: "°").replacingOccurrences(of: "&agrave;", with: "à")
            .split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).joined(separator: " ")
    }
}

// MARK: Open-Meteo (cloud layers, dew point)

/// Clouds by height and the dew point, which ilMeteo's table doesn't give.
public struct CloudHour: Sendable, Codable, Hashable {
    public let date: Date
    public let low: Int, mid: Int, high: Int, total: Int
    public let temperature: Double?
    public let dewPoint: Double?
    public let humidity: Int?
    public let wind: Double?

    /// Lens fogging: within 2 °C of the dew point.
    public var dewRisk: Bool {
        guard let t = temperature, let d = dewPoint else { return false }
        return t - d < 2
    }
}

public enum OpenMeteo {
    public static func clouds(latitude: Double, longitude: Double) async throws -> [CloudHour] {
        var c = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        c.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.4f", latitude)),
            URLQueryItem(name: "longitude", value: String(format: "%.4f", longitude)),
            URLQueryItem(name: "hourly", value: "cloud_cover,cloud_cover_low,cloud_cover_mid,cloud_cover_high,temperature_2m,dew_point_2m,relative_humidity_2m,wind_speed_10m"),
            URLQueryItem(name: "timeformat", value: "unixtime"),
            URLQueryItem(name: "forecast_days", value: "8"),
        ]
        let (d, _) = try await URLSession.shared.data(from: c.url!)
        struct R: Decodable {
            struct H: Decodable {
                let time: [Double]
                let cloud_cover: [Int?], cloud_cover_low: [Int?], cloud_cover_mid: [Int?], cloud_cover_high: [Int?]
                let temperature_2m: [Double?], dew_point_2m: [Double?], relative_humidity_2m: [Int?], wind_speed_10m: [Double?]
            }
            let hourly: H
        }
        let h = try JSONDecoder().decode(R.self, from: d).hourly
        return h.time.indices.map { i in
            CloudHour(date: Date(timeIntervalSince1970: h.time[i]), low: h.cloud_cover_low[i] ?? 0, mid: h.cloud_cover_mid[i] ?? 0,
                      high: h.cloud_cover_high[i] ?? 0, total: h.cloud_cover[i] ?? 0, temperature: h.temperature_2m[i],
                      dewPoint: h.dew_point_2m[i], humidity: h.relative_humidity_2m[i], wind: h.wind_speed_10m[i])
        }
    }

    /// Ground elevation in metres.
    public static func elevation(latitude: Double, longitude: Double) async -> Double? {
        let u = URL(string: String(format: "https://api.open-meteo.com/v1/elevation?latitude=%.5f&longitude=%.5f", latitude, longitude))!
        guard let (d, _) = try? await URLSession.shared.data(from: u) else { return nil }
        struct R: Decodable { let elevation: [Double] }
        return (try? JSONDecoder().decode(R.self, from: d))?.elevation.first
    }
}
