import Foundation

/// Turns waypoints into a one-point-per-second playback route. Port of `RouteCalculator.kt`.
public enum RouteCalculator {
    private static let cache = RouteCache()

    public static func clearCache() { cache.clear() }

    static func putInCache(_ key: String, _ polyline: RoutePolyline) { cache.put(key, polyline) }

    static func cacheKey(_ start: LatLng, _ end: LatLng, _ mode: RouteMode) -> String {
        func r(_ v: Double) -> String { String(format: "%.5f", locale: Locale(identifier: "en_US_POSIX"), v) }
        return "\(mode.rawValue)_\(r(start.latitude))_\(r(start.longitude))_\(r(end.latitude))_\(r(end.longitude))"
    }

    /// Builds the playback route. Waits are holds (see `SimulatedRoute.holdsAtIndex`), not
    /// repeated points. The last stop's wait is ignored: playback stays at the destination.
    /// Throws `CancellationError` if the surrounding task is cancelled.
    public static func calculateComplexRoute(
        _ waypoints: [Waypoint],
        isSmartDrive: Bool = false,
        random: Rng = Rng()
    ) async throws -> SimulatedRoute {
        if waypoints.count < 2 { return .empty }

        var points: [LatLng] = []
        var holds: [Int: Int] = [:]
        var fallbackLegs = Set<Int>()
        var distance = 0.0
        let legCount = waypoints.count - 1
        func isSmart(_ i: Int) -> Bool { isSmartDrive || waypoints[i].isSmartDrive }
        var carriedSpeed = 0.0

        for legIndex in 0..<legCount {
            try Task.checkCancellation()
            let from = waypoints[legIndex]
            let to = waypoints[legIndex + 1]
            let mode = from.modeToNext

            let leg = await fetchPolyline(from.location, to.location, mode)
            try Task.checkCancellation()
            if leg.isFallback { fallbackLegs.insert(legIndex) }
            distance += Geo.polylineLength(leg.points)

            let sampled: [LatLng]
            if isSmart(legIndex) {
                // Roll through a stop that has no wait when the next leg is travelled the same way.
                let next = legIndex + 1
                let rollThrough = next < legCount && to.waitTimeSeconds == 0 && isSmart(next) &&
                    to.modeToNext == mode && !leg.isFallback
                let endSpeed = rollThrough ? passThroughSpeed(mode) : 0
                let start = legIndex > 0 && from.waitTimeSeconds == 0 ? carriedSpeed : 0
                carriedSpeed = endSpeed
                sampled = sampleSmartLeg(leg, mode, cruiseKmH: from.speedKmHToNext, random, startSpeedMps: start, endSpeedMps: endSpeed)
            } else {
                carriedSpeed = 0
                sampled = samplePolylineDynamically(leg.points, baseSpeedKmH: from.speedKmHToNext, random)
            }
            if sampled.isEmpty { continue }

            if points.isEmpty {
                points.append(contentsOf: sampled)
            } else {
                points.append(contentsOf: sampled.dropFirst())
            }

            if legIndex == 0 && from.waitTimeSeconds > 0 {
                holds[0] = min(from.waitTimeSeconds, Waypoint.maxWaitSeconds)
            }
            let isLastStop = legIndex == waypoints.count - 2
            if !isLastStop && to.waitTimeSeconds > 0 {
                holds[points.count - 1] = min(to.waitTimeSeconds, Waypoint.maxWaitSeconds)
            }
        }
        return SimulatedRoute(points: points, holdsAtIndex: holds, fallbackLegs: fallbackLegs, distanceMeters: distance)
    }

    public static func fetchPolyline(_ start: LatLng, _ end: LatLng, _ mode: RouteMode) async -> RoutePolyline {
        switch mode {
        case .simpleLine:
            return RoutePolyline(points: [start, end])
        case .carRide, .walking:
            return await fetchOsrmPolyline(start, end, mode) ?? RoutePolyline(points: [start, end], isFallback: true)
        }
    }

    static func fetchOsrmPolyline(_ start: LatLng, _ end: LatLng, _ mode: RouteMode) async -> RoutePolyline? {
        if mode == .simpleLine { return RoutePolyline(points: [start, end]) }
        let key = cacheKey(start, end, mode)
        if let cached = cache.get(key), cached.points.count >= 2 { return cached }

        // Always a dot decimal and no scientific notation.
        let coords = String(
            format: "%.6f,%.6f;%.6f,%.6f", locale: Locale(identifier: "en_US_POSIX"),
            start.longitude, start.latitude, end.longitude, end.latitude
        )
        let query = "?overview=full&geometries=polyline&annotations=speed&steps=true"
        let urls: [String] = mode == .walking
            ? ["https://routing.openstreetmap.de/routed-foot/route/v1/foot/\(coords)\(query)",
               "https://router.project-osrm.org/route/v1/foot/\(coords)\(query)"]
            : ["https://router.project-osrm.org/route/v1/driving/\(coords)\(query)",
               "https://routing.openstreetmap.de/routed-car/route/v1/driving/\(coords)\(query)"]

        for string in urls {
            guard let url = URL(string: string) else { continue }
            if case let .ok(body) = await Http.get(url), let parsed = parseOsrmResponse(body) {
                cache.put(key, parsed)
                return parsed
            }
        }
        return nil
    }

    static func parseOsrmResponse(_ data: Data) -> RoutePolyline? {
        guard
            let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            root["code"] as? String == "Ok",
            let routes = root["routes"] as? [[String: Any]],
            let first = routes.first
        else { return nil }

        let points: [LatLng]
        if let encoded = first["geometry"] as? String {
            points = decodePolyline(encoded)
        } else if let geometry = first["geometry"] as? [String: Any],
                  let coordinates = geometry["coordinates"] as? [Any] {
            points = coordinates.compactMap { c in
                guard let c = JSONNumbers.doubles(c), c.count >= 2 else { return nil }
                return LatLng(c[1], c[0])
            }
        } else {
            return nil
        }
        if points.count < 2 { return nil }

        // Per-segment speeds from all legs, if present and consistent with the geometry.
        var speeds: [Double] = []
        var speedsOk = true
        for leg in first["legs"] as? [[String: Any]] ?? [] {
            guard let arr = (leg["annotation"] as? [String: Any])?["speed"] as? [Any] else { continue }
            for value in arr {
                if let d = JSONNumbers.double(value), d.isFinite { speeds.append(d) } else { speedsOk = false }
            }
        }
        let usable = speedsOk && speeds.count == points.count - 1 ? speeds : nil
        return RoutePolyline(points: points, speedsMps: usable, nodes: parseNodes(first))
    }

    /// Junctions from OSRM steps: the manoeuvre at each step, plus every real intersection passed.
    static func parseNodes(_ route: [String: Any]) -> [RouteNode] {
        var out: [RouteNode] = []
        for leg in route["legs"] as? [[String: Any]] ?? [] {
            for step in leg["steps"] as? [[String: Any]] ?? [] {
                let maneuver = step["maneuver"] as? [String: Any]
                let type = maneuver?["type"] as? String ?? ""
                let modifier = maneuver?["modifier"] as? String ?? ""
                let inRoundabout = type == "roundabout" || type == "rotary" || type == "roundabout turn"
                guard let intersections = step["intersections"] as? [[String: Any]] else { continue }
                for (m, node) in intersections.enumerated() {
                    guard let loc = JSONNumbers.doubles(node["location"]), loc.count >= 2 else { continue }
                    let branches = (node["bearings"] as? [Any])?.count ?? 0
                    let kind: NodeKind?
                    if m == 0 {
                        kind = maneuverKind(type, modifier, branches)
                    } else if inRoundabout {
                        kind = nil // exits passed while going round
                    } else if branches >= 3 {
                        kind = .crossing
                    } else {
                        kind = nil
                    }
                    if let kind { out.append(RouteNode(location: LatLng(loc[1], loc[0]), kind: kind, branches: branches)) }
                }
            }
        }
        return out
    }

    private static func maneuverKind(_ type: String, _ modifier: String, _ branches: Int) -> NodeKind? {
        if type == "depart" || type == "arrive" { return nil }
        if type == "roundabout" || type == "rotary" || type == "roundabout turn" { return .roundabout }
        if type.hasPrefix("exit ") { return nil }
        if type == "end of road" { return .endOfRoad }
        if ["merge", "on ramp", "off ramp", "fork"].contains(type) { return .merge }
        if modifier == "uturn" { return .uturn }
        if modifier.hasPrefix("sharp") { return .sharpTurn }
        if modifier == "left" || modifier == "right" { return .turn }
        if branches >= 3 { return .crossing }
        return nil
    }

    /// Google encoded-polyline format, precision 5.
    public static func decodePolyline(_ encoded: String) -> [LatLng] {
        let bytes = Array(encoded.utf8)
        var poly: [LatLng] = []
        var index = 0
        var lat = 0
        var lng = 0

        func nextValue() -> Int {
            var result = 0
            var shift = 0
            var b = 0
            repeat {
                if index >= bytes.count { break }
                b = Int(bytes[index]) - 63
                index += 1
                result |= (b & 0x1F) << shift
                shift += 5
            } while b >= 0x20
            return (result & 1) != 0 ? ~(result >> 1) : (result >> 1)
        }

        while index < bytes.count {
            lat += nextValue()
            lng += nextValue()
            poly.append(LatLng(Double(lat) / 1e5, Double(lng) / 1e5))
        }
        return poly
    }

    /// Constant-speed sampling (with slow-down before sharp turns), one point per second.
    public static func samplePolylineDynamically(_ polyline: [LatLng], baseSpeedKmH: Double, _ random: Rng = Rng()) -> [LatLng] {
        if polyline.count < 2 { return polyline }
        let index = PolylineIndex(polyline)
        let baseSpeedMps = baseSpeedKmH / 3.6
        if index.totalDistance <= 0 || baseSpeedMps <= 0 {
            return [polyline[0], polyline[polyline.count - 1]]
        }
        var sampled = [polyline[0]]
        var distance = 0.0
        while distance < index.totalDistance {
            let nextTurn = index.distanceToNextTurn(distance, threshold: 30)
            let speed = nextTurn < baseSpeedMps * 3
                ? baseSpeedMps * 0.45
                : baseSpeedMps * (1 + (random.nextDouble() * 0.10 - 0.05))
            distance += speed
            if distance >= index.totalDistance {
                sampled.append(polyline[polyline.count - 1])
                break
            }
            sampled.append(index.pointAt(distance))
        }
        return sampled
    }

    /// "Smart" sampling: a physical speed profile with acceleration, braking, curve speeds,
    /// junction behaviour and pauses. See `MotionSimulator`.
    public static func sampleSmartPolyline(_ polyline: [LatLng], mode: RouteMode = .carRide, speedsMps: [Double]? = nil, random: Rng = Rng()) -> [LatLng] {
        sampleSmartLeg(RoutePolyline(points: polyline, speedsMps: speedsMps), mode, cruiseKmH: mode.defaultSpeedKmH, random)
    }

    static func sampleSmartLeg(
        _ leg: RoutePolyline, _ mode: RouteMode, cruiseKmH: Double, _ random: Rng,
        startSpeedMps: Double = 0, endSpeedMps: Double = 0
    ) -> [LatLng] {
        // A failed route is just a straight line: don't invent junctions on it.
        if mode == .simpleLine || leg.isFallback {
            return MotionSimulator.line(
                leg.points, cruiseKmH: leg.isFallback && mode == .walking ? 4.8 : cruiseKmH, random,
                startSpeedMps: startSpeedMps, endSpeedMps: endSpeedMps
            )
        }
        if mode == .walking {
            return MotionSimulator.walk(leg, random, startSpeedMps: startSpeedMps, endSpeedMps: endSpeedMps)
        }
        return MotionSimulator.drive(leg, random, startSpeedMps: startSpeedMps, endSpeedMps: endSpeedMps)
    }

    /// Speed kept through a stop with no wait between two smart legs of the same kind.
    private static func passThroughSpeed(_ mode: RouteMode) -> Double {
        switch mode {
        case .carRide: 5.0
        case .walking: 1.1
        case .simpleLine: 0
        }
    }
}

/// Thread-safe route cache (routes are calculated off the main actor).
final class RouteCache: @unchecked Sendable {
    private var storage: [String: RoutePolyline] = [:]
    private let lock = NSLock()

    func get(_ key: String) -> RoutePolyline? {
        lock.lock(); defer { lock.unlock() }
        return storage[key]
    }

    func put(_ key: String, _ value: RoutePolyline) {
        lock.lock(); defer { lock.unlock() }
        storage[key] = value
    }

    func clear() {
        lock.lock(); defer { lock.unlock() }
        storage.removeAll()
    }
}

/// JSON numbers come back as NSNumber on Apple platforms and as Int/Double elsewhere.
enum JSONNumbers {
    static func double(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        if let n = value as? NSNumber { return n.doubleValue }
        return nil
    }

    static func doubles(_ value: Any?) -> [Double]? {
        guard let array = value as? [Any] else { return nil }
        var out: [Double] = []
        out.reserveCapacity(array.count)
        for element in array {
            guard let d = double(element) else { return nil }
            out.append(d)
        }
        return out
    }
}
