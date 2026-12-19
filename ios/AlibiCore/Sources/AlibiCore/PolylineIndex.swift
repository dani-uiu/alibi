import Foundation

/// Precomputed distances and bearings for a polyline, with O(log n) lookups so sampling long
/// routes doesn't rescan the whole path every second. Port of `PolylineIndex.kt`.
final class PolylineIndex {
    let polyline: [LatLng]
    let segmentDistances: [Double]
    let cumDistances: [Double]
    let bearings: [Double]
    /// Turn angle at each node (0 at the ends).
    let turnAngles: [Double]
    /// Signed turn at each node in degrees (positive = right), so S-bends can cancel out.
    let signedTurns: [Double]
    private var nextTurnCache: [Double: [Int]] = [:]

    init(_ polyline: [LatLng]) {
        precondition(polyline.count >= 2, "PolylineIndex needs at least two points")
        self.polyline = polyline
        let n = polyline.count
        var seg = [Double](repeating: 0, count: n - 1)
        var cum = [Double](repeating: 0, count: n)
        var bear = [Double](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) {
            seg[i] = Geo.distanceMeters(polyline[i], polyline[i + 1])
            cum[i + 1] = cum[i] + seg[i]
            bear[i] = Geo.bearing(polyline[i], polyline[i + 1])
        }
        var turns = [Double](repeating: 0, count: n)
        var signed = [Double](repeating: 0, count: n)
        if n > 2 {
            for i in 1..<(n - 1) {
                // Ignore zero-length segments: their bearing is meaningless.
                if seg[i - 1] < 0.05 || seg[i] < 0.05 { continue }
                var diff = bear[i] - bear[i - 1]
                if diff > 180 { diff -= 360 }
                if diff < -180 { diff += 360 }
                signed[i] = diff
                turns[i] = abs(diff)
            }
        }
        segmentDistances = seg
        cumDistances = cum
        bearings = bear
        turnAngles = turns
        signedTurns = signed
    }

    var totalDistance: Double { cumDistances[cumDistances.count - 1] }

    /// Nearest vertex to `p`, searching forward from `fromIndex` (route features come in order,
    /// so this stays linear overall and can't snap to an earlier pass of a loop).
    func nearestVertex(_ p: LatLng, from fromIndex: Int, window: Int = 600) -> Int {
        let cosLat = cos(Geo.radians(p.latitude))
        let last = polyline.count - 1
        let start = fromIndex.clamped(0, last)
        var best = start
        var bestD = Double.greatestFiniteMagnitude
        let end = min(fromIndex + window, last)
        guard start <= end else { return best }
        for i in start...end {
            let dLat = polyline[i].latitude - p.latitude
            let dLng = (polyline[i].longitude - p.longitude) * cosLat
            let d = dLat * dLat + dLng * dLng
            if d < bestD {
                bestD = d
                best = i
            }
        }
        return best
    }

    /// Index of the segment containing distance `d`.
    func segmentAt(_ d: Double) -> Int {
        if d <= 0 { return 0 }
        var lo = 0
        var hi = segmentDistances.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) >> 1
            if cumDistances[mid] < d { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    func pointAt(_ d: Double) -> LatLng {
        if d <= 0 { return polyline[0] }
        if d >= totalDistance { return polyline[polyline.count - 1] }
        let seg = segmentAt(d)
        let len = segmentDistances[seg]
        let f = len > 0 ? ((d - cumDistances[seg]) / len).clamped(0, 1) : 0
        let p1 = polyline[seg]
        let p2 = polyline[seg + 1]
        return LatLng(
            p1.latitude + (p2.latitude - p1.latitude) * f,
            p1.longitude + (p2.longitude - p1.longitude) * f
        )
    }

    /// Distance from `d` to the next node with a turn sharper than `threshold`, or .greatestFiniteMagnitude.
    func distanceToNextTurn(_ d: Double, threshold: Double) -> Double {
        let next: [Int]
        if let cached = nextTurnCache[threshold] {
            next = cached
        } else {
            // next[i] = first node index >= i whose turn angle exceeds threshold, or -1
            var arr = [Int](repeating: -1, count: polyline.count)
            var upcoming = -1
            for i in stride(from: polyline.count - 1, through: 0, by: -1) {
                if turnAngles[i] > threshold { upcoming = i }
                arr[i] = upcoming
            }
            nextTurnCache[threshold] = arr
            next = arr
        }
        let node = next[segmentAt(d) + 1]
        return node < 0 ? .greatestFiniteMagnitude : cumDistances[node] - d
    }
}
