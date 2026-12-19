import Foundation

/// A coordinate. Kept separate from CoreLocation so the core builds everywhere.
public struct LatLng: Hashable, Codable, Sendable {
    public var latitude: Double
    public var longitude: Double

    public init(_ latitude: Double, _ longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    public var isValid: Bool { Geo.isValid(latitude, longitude) }
}

public enum Geo {
    static let earthRadiusMeters = 6_371_000.0
    static let metersPerDegree = 111_320.0

    public static func isValid(_ lat: Double, _ lng: Double) -> Bool {
        lat.isFinite && lng.isFinite && (-90.0...90.0).contains(lat) && (-180.0...180.0).contains(lng)
    }

    /// Haversine distance in metres.
    public static func distanceMeters(_ start: LatLng, _ end: LatLng) -> Double {
        let dLat = radians(end.latitude - start.latitude)
        let dLng = radians(end.longitude - start.longitude)
        let a = sin(dLat / 2) * sin(dLat / 2) +
            cos(radians(start.latitude)) * cos(radians(end.latitude)) * sin(dLng / 2) * sin(dLng / 2)
        return earthRadiusMeters * 2 * atan2(a.squareRoot(), (1 - a).squareRoot())
    }

    /// Initial compass bearing, 0..<360.
    public static func bearing(_ start: LatLng, _ end: LatLng) -> Double {
        let lat1 = radians(start.latitude)
        let lat2 = radians(end.latitude)
        let dLng = radians(end.longitude - start.longitude)
        let y = sin(dLng) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLng)
        return (degrees(atan2(y, x)) + 360).truncatingRemainder(dividingBy: 360)
    }

    /// Point `meters` away from `p` along compass heading `headingRad`.
    public static func offset(_ p: LatLng, headingRad: Double, meters: Double) -> LatLng {
        if meters == 0 { return p }
        let dLat = meters * cos(headingRad) / metersPerDegree
        let dLng = meters * sin(headingRad) / (metersPerDegree * max(cos(radians(p.latitude)), 1e-6))
        return LatLng(p.latitude + dLat, p.longitude + dLng)
    }

    public static func polylineLength(_ points: [LatLng]) -> Double {
        guard points.count >= 2 else { return 0 }
        var total = 0.0
        for i in 1..<points.count { total += distanceMeters(points[i - 1], points[i]) }
        return total
    }

    @inline(__always) public static func radians(_ deg: Double) -> Double { deg * .pi / 180 }
    @inline(__always) public static func degrees(_ rad: Double) -> Double { rad * 180 / .pi }
}

extension Comparable {
    @inline(__always) func clamped(_ lo: Self, _ hi: Self) -> Self { min(max(self, lo), hi) }
}
