import Foundation

public enum PlaceKind: Sendable { case coordinate, address, street, city, region, poi }

public struct PlaceResult: Identifiable, Hashable, Sendable {
    public var id: String { "\(primaryText)|\(latLng.latitude)|\(latLng.longitude)" }
    public var primaryText: String
    public var secondaryText: String
    public var latLng: LatLng
    public var kind: PlaceKind

    public init(primaryText: String, secondaryText: String, latLng: LatLng, kind: PlaceKind = .poi) {
        self.primaryText = primaryText
        self.secondaryText = secondaryText
        self.latLng = latLng
        self.kind = kind
    }
}

public enum SearchOutcome: Sendable {
    case results([PlaceResult])
    case failed(NetworkError)
}

/// Place search on two OpenStreetMap geocoders. Port of `PlaceSearch.kt`.
///
///  - **Photon** for search-as-you-type: designed for autocomplete, matches partial words and
///    takes a location bias so nearby places rank first.
///  - **Nominatim** only on explicit submit, as its usage policy forbids autocomplete; at most
///    one request per second.
///
/// Typed coordinates and map links are recognised locally with no network call.
public enum PlaceSearch {
    public static let minQueryLength = 3

    /// Quick, as-you-type search. `near` biases results toward the map's current view.
    public static func autocomplete(_ query: String, near: LatLng?) async -> SearchOutcome {
        if let c = coordinateResult(query) { return .results([c]) }
        if query.trimmingCharacters(in: .whitespaces).count < minQueryLength { return .results([]) }
        return await photon(query, near: near)
    }

    /// Full search after pressing "search": Photon + Nominatim, de-duplicated.
    public static func search(_ query: String, near: LatLng?) async -> SearchOutcome {
        if let c = coordinateResult(query) { return .results([c]) }
        if query.trimmingCharacters(in: .whitespaces).isEmpty { return .results([]) }

        async let photonResult = photon(query, near: near)
        async let nominatimResult = nominatim(query, near: near)
        let (p, n) = await (photonResult, nominatimResult)

        var merged: [PlaceResult] = []
        var seen = Set<String>()
        for outcome in [p, n] {
            guard case let .results(places) = outcome else { continue }
            for place in places {
                let key = "\(place.primaryText.lowercased())_\(Int(place.latLng.latitude * 1000))_\(Int(place.latLng.longitude * 1000))"
                if seen.insert(key).inserted { merged.append(place) }
            }
        }
        if !merged.isEmpty { return .results(rankByDistance(merged, near: near)) }
        if case .failed = p, case .failed = n { return p }
        return .results([])
    }

    static func coordinateResult(_ query: String) -> PlaceResult? {
        guard let c = CoordinateParser.parse(query) else { return nil }
        return PlaceResult(primaryText: Format.coordinate(c), secondaryText: "", latLng: c, kind: .coordinate)
    }

    private static func photon(_ query: String, near: LatLng?) async -> SearchOutcome {
        var components = URLComponents(string: "https://photon.komoot.io/api/")!
        var items = [
            URLQueryItem(name: "limit", value: "10"),
            URLQueryItem(name: "q", value: query.trimmingCharacters(in: .whitespaces)),
        ]
        if let lang = photonLanguage() { items.append(URLQueryItem(name: "lang", value: lang)) }
        if let near {
            items.append(URLQueryItem(name: "lat", value: Format.fixed(near.latitude, 5)))
            items.append(URLQueryItem(name: "lon", value: Format.fixed(near.longitude, 5)))
            items.append(URLQueryItem(name: "location_bias_scale", value: "0.3"))
        }
        components.queryItems = items
        switch await Http.get(components.url!) {
        case let .failed(error): return .failed(error)
        case let .ok(body):
            if let places = parsePhoton(body) { return .results(places) }
            return .failed(.badResponse)
        }
    }

    private static func nominatim(_ query: String, near: LatLng?) async -> SearchOutcome {
        await NominatimGate.shared.waitForSlot()
        var components = URLComponents(string: "https://nominatim.openstreetmap.org/search")!
        var items = [
            URLQueryItem(name: "format", value: "jsonv2"),
            URLQueryItem(name: "addressdetails", value: "1"),
            URLQueryItem(name: "limit", value: "10"),
            URLQueryItem(name: "q", value: query.trimmingCharacters(in: .whitespaces)),
        ]
        if let near {
            // Prefer (but don't restrict to) a ~1° box around the map view.
            let box = [near.longitude - 1, near.latitude + 1, near.longitude + 1, near.latitude - 1]
                .map { Format.fixed($0, 4) }.joined(separator: ",")
            items.append(URLQueryItem(name: "viewbox", value: box))
            items.append(URLQueryItem(name: "bounded", value: "0"))
        }
        components.queryItems = items
        let language = Locale.preferredLanguages.first ?? "en"
        switch await Http.get(components.url!, acceptLanguage: language) {
        case let .failed(error): return .failed(error)
        case let .ok(body):
            if let places = parseNominatim(body) { return .results(places) }
            return .failed(.badResponse)
        }
    }

    /// Photon only supports a few result languages; otherwise let it return local names.
    private static func photonLanguage() -> String? {
        let code = Locale.preferredLanguages.first.map { String($0.prefix(2)) } ?? "en"
        return ["en", "de", "fr"].contains(code) ? code : nil
    }

    private static func rankByDistance(_ places: [PlaceResult], near: LatLng?) -> [PlaceResult] {
        guard let near else { return places }
        // Keep the geocoders' relevance order, but pull clearly-local results up a little.
        return places.enumerated().map { (i, p) -> (Double, PlaceResult) in
            let km = Geo.distanceMeters(near, p.latLng) / 1000
            let bonus: Double = km < 25 ? -3 : (km < 200 ? -1 : 0)
            return (Double(i) + bonus, p)
        }
        .sorted { $0.0 < $1.0 }
        .map(\.1)
    }

    // MARK: - Parsing (internal for tests)

    static func parsePhoton(_ data: Data) -> [PlaceResult]? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let features = root["features"] as? [[String: Any]] ?? []
        return features.compactMap { f in
            guard
                let coords = JSONNumbers.doubles((f["geometry"] as? [String: Any])?["coordinates"]),
                coords.count >= 2, Geo.isValid(coords[1], coords[0])
            else { return nil }
            let p = f["properties"] as? [String: Any] ?? [:]
            let street = [str(p, "street"), str(p, "housenumber")].compactMap { $0 }.joined(separator: " ").nilIfBlank
            let city = str(p, "city") ?? str(p, "town") ?? str(p, "village") ?? str(p, "locality") ?? str(p, "district")
            guard let name = str(p, "name") ?? street ?? city else { return nil }
            let secondary = unique([
                street.flatMap { $0 != name ? $0 : nil },
                city.flatMap { $0 != name ? $0 : nil },
                str(p, "state").flatMap { $0 != name ? $0 : nil },
                str(p, "country").flatMap { $0 != name ? $0 : nil },
            ]).joined(separator: ", ")
            return PlaceResult(primaryText: name, secondaryText: secondary, latLng: LatLng(coords[1], coords[0]), kind: photonKind(p))
        }
    }

    static func parseNominatim(_ data: Data) -> [PlaceResult]? {
        guard let array = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return nil }
        return array.compactMap { o in
            guard
                let lat = (o["lat"] as? String).flatMap(Double.init),
                let lng = (o["lon"] as? String).flatMap(Double.init),
                Geo.isValid(lat, lng)
            else { return nil }
            let a = o["address"] as? [String: Any] ?? [:]
            let street = [str(a, "road") ?? str(a, "pedestrian") ?? str(a, "footway"), str(a, "house_number")]
                .compactMap { $0 }.joined(separator: " ").nilIfBlank
            let city = str(a, "city") ?? str(a, "town") ?? str(a, "village") ?? str(a, "suburb") ?? str(a, "municipality")
            let displayFirst = (o["display_name"] as? String)?
                .split(separator: ",", maxSplits: 1).first
                .map { String($0).trimmingCharacters(in: .whitespaces) }?.nilIfBlank
            guard let name = str(o, "name") ?? street ?? displayFirst else { return nil }
            let secondary = unique([
                street.flatMap { $0 != name ? $0 : nil },
                city.flatMap { $0 != name ? $0 : nil },
                (str(a, "state") ?? str(a, "county")).flatMap { $0 != name ? $0 : nil },
                str(a, "country").flatMap { $0 != name ? $0 : nil },
            ]).joined(separator: ", ")
            let kind: PlaceKind
            switch o["addresstype"] as? String ?? "" {
            case "house", "building": kind = .address
            case "road": kind = .street
            case "city", "town", "village", "suburb", "neighbourhood", "municipality": kind = .city
            case "state", "country", "county", "region": kind = .region
            default: kind = .poi
            }
            return PlaceResult(primaryText: name, secondaryText: secondary, latLng: LatLng(lat, lng), kind: kind)
        }
    }

    private static func photonKind(_ p: [String: Any]) -> PlaceKind {
        switch p["type"] as? String ?? "" {
        case "house": return p["housenumber"] != nil && p["name"] == nil ? .address : .poi
        case "street": return .street
        case "city", "district", "locality": return .city
        case "county", "state", "country": return .region
        default: return .poi
        }
    }

    private static func str(_ object: [String: Any], _ key: String) -> String? {
        (object[key] as? String)?.trimmingCharacters(in: .whitespaces).nilIfBlank
    }

    private static func unique(_ values: [String?]) -> [String] {
        var seen = Set<String>()
        return values.compactMap { $0 }.filter { seen.insert($0).inserted }
    }
}

/// Nominatim allows at most one request per second per application.
actor NominatimGate {
    static let shared = NominatimGate()
    private var nextSlot = Date.distantPast

    func waitForSlot() async {
        let now = Date()
        let slot = max(now, nextSlot)
        nextSlot = slot.addingTimeInterval(1.1)
        let wait = slot.timeIntervalSince(now)
        if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
    }
}

extension String {
    var nilIfBlank: String? { trimmingCharacters(in: .whitespaces).isEmpty ? nil : self }
}
