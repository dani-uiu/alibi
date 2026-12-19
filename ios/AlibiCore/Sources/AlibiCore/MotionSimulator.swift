import Foundation

/// Turns a route's geometry into a believable one-point-per-second track.
/// Port of the Android app's `MotionSimulator.kt`; keep the two in step.
///
/// Each leg gets a speed profile along its length:
///  1. a ceiling every few metres: road speed (with slow drift and traffic), curve speed from
///     road curvature, caps at turns and roundabouts, and full stops at junctions that likely
///     have a red light, stop sign or crossing;
///  2. a backward pass so braking for each ceiling starts early enough, and a forward pass so
///     acceleration is limited (and weaker at high speed, like a real engine);
///  3. time integration along the profile, sampled once per second.
///
/// Every trip draws its own "driver" or "walker", so no two runs of a route look the same.
enum MotionSimulator {
    static let maxSpeed = 70.0 // m/s, a hard ceiling no profile goes above

    // MARK: - Car

    static func drive(_ leg: RoutePolyline, _ random: Rng, startSpeedMps: Double = 0, endSpeedMps: Double = 0) -> [LatLng] {
        let pts = leg.points
        if pts.count < 2 { return pts }
        let index = PolylineIndex(pts)
        let total = index.totalDistance
        if total <= 0.5 { return [pts[0], pts[pts.count - 1]] }

        // Driver personality.
        let speedFactor = 0.96 + random.nextDouble() * 0.10
        let lateralAccel = 2.2 + random.nextDouble() * 1.0
        let accel0 = 2.0 + random.nextDouble() * 0.8
        let decel = 1.8 + random.nextDouble() * 0.8

        let profile = Profile(index, ds: max(2.0, total / 150_000.0))

        // Road speed per segment (m/s).
        var roadSpeed = [Double](repeating: 0, count: pts.count - 1)
        for i in 0..<(pts.count - 1) {
            if let speeds = leg.speedsMps, i < speeds.count, speeds[i] > 0.5 {
                roadSpeed[i] = speeds[i].clamped(10 / 3.6, 130 / 3.6)
            } else {
                let d = index.segmentDistances[i]
                let kmh: Double
                if d > 150 {
                    kmh = 80 + min((d - 150) / 10, 30)
                } else if d < 60 {
                    kmh = 30 + (d / 60) * 15
                } else {
                    kmh = 45 + ((d - 60) / 90) * 35
                }
                roadSpeed[i] = kmh / 3.6
            }
        }
        // OSRM's defaults for small streets (~25 km/h) are cautious; real traffic is a bit quicker.
        func cruiseFor(_ road: Double) -> Double {
            road < 35 / 3.6 ? min(road * 1.25, 35 / 3.6) : road
        }

        // Occasional slow traffic on urban roads.
        var congestion: [(from: Double, to: Double, factor: Double)] = []
        var cd = random.exponential(mean: 2500)
        while cd < total {
            let road = roadSpeed[index.segmentAt(cd)]
            if road < 60 / 3.6 && random.nextDouble() < 0.5 {
                let len = 100 + random.nextDouble() * 250
                congestion.append((cd, cd + len, 0.35 + random.nextDouble() * 0.35))
            }
            cd += random.exponential(mean: 2500)
        }

        profile.fillCruise(random, noiseSigma: 0.03, noiseLength: 300) { d, seg in
            var v = cruiseFor(roadSpeed[seg]) * speedFactor
            for c in congestion where d >= c.from && d <= c.to { v *= c.factor }
            return v
        }

        // Curves: v = sqrt(a_lat · R), with R from the heading change over ±20 m.
        applyCurvature(index, profile, window: 20) { radius in (lateralAccel * radius).squareRoot() }
        // Sharp corners at a single vertex (typical of intersections in OSM geometry).
        if pts.count > 2 {
            for i in 1..<(pts.count - 1) {
                let a = index.turnAngles[i]
                if a < 45 { continue }
                let cap = a <= 90 ? 8.3 - (a - 45) * (3.3 / 45) : max(5.0 - (a - 90) * (2.0 / 45), 3.0)
                profile.capRange(index.cumDistances[i] - 4, index.cumDistances[i] + 4, cap)
            }
        }

        // Junctions: turn caps and probable stops.
        let nodes = locateNodes(index, leg.nodes) ?? fallbackDriveNodes(index, roadSpeed)
        var lastStop = -1000.0
        for (d, node) in nodes {
            if d < 30 || total - d < 30 { continue }
            let road = roadSpeed[index.segmentAt(d)]
            let urban = road < 65 / 3.6
            var stopChance = 0.0
            var signLike = false
            switch node.kind {
            case .uturn:
                profile.cap(d, 10 / 3.6); stopChance = 0.3; signLike = true
            case .sharpTurn:
                profile.cap(d, 13 / 3.6); stopChance = urban ? 0.5 : 0.15
            case .turn:
                profile.cap(d, (17 + random.nextDouble() * 7) / 3.6)
                stopChance = node.branches < 3 ? 0 : (urban ? 0.45 : 0.15)
            case .endOfRoad:
                profile.cap(d, 12 / 3.6); stopChance = 0.85; signLike = road < 40 / 3.6
            case .roundabout:
                profile.cap(d, (22 + random.nextDouble() * 8) / 3.6); stopChance = 0.2; signLike = true
            case .crossing:
                stopChance = !urban ? 0 : (node.branches >= 4 ? 0.28 : 0.08)
            case .merge:
                break
            }
            if stopChance > 0 && d - lastStop >= 120 && random.nextDouble() < stopChance {
                // Stop signs and yields are short; a red light is anywhere in its cycle when we arrive.
                let seconds: Int
                if signLike || (road < 35 / 3.6 && node.branches <= 3 && random.nextBool()) {
                    seconds = 1 + random.nextInt(4)
                } else {
                    seconds = 4 + random.nextInt(52)
                }
                profile.stop(d, seconds)
                lastStop = d
            }
        }

        let speeds = profile.solve(startSpeed: startSpeedMps, endSpeed: endSpeedMps, decel: decel) { v in
            accel0 * (1 - 0.6 * min(v / 30, 1))
        }
        return profile.sample(speeds)
    }

    private static func fallbackDriveNodes(_ index: PolylineIndex, _ roadSpeed: [Double]) -> [(Double, RouteNode)] {
        var out: [(Double, RouteNode)] = []
        let n = index.polyline.count
        guard n > 2 else { return out }
        var urbanSinceLast = 0.0
        for i in 1..<(n - 1) {
            let prev = index.segmentDistances[i - 1]
            if roadSpeed[i - 1] < 50 / 3.6 { urbanSinceLast += prev }
            let d = index.cumDistances[i]
            if index.turnAngles[i] > 50 {
                out.append((d, RouteNode(location: index.polyline[i], kind: .turn, branches: 3)))
                urbanSinceLast = 0
            } else if urbanSinceLast >= 450 {
                out.append((d, RouteNode(location: index.polyline[i], kind: .crossing, branches: 4)))
                urbanSinceLast = 0
            }
        }
        return out
    }

    // MARK: - Walking

    static func walk(_ leg: RoutePolyline, _ random: Rng, startSpeedMps: Double = 0, endSpeedMps: Double = 0) -> [LatLng] {
        let pts = leg.points
        if pts.count < 2 { return pts }
        let index = PolylineIndex(pts)
        let total = index.totalDistance
        if total <= 0.3 { return [pts[0], pts[pts.count - 1]] }

        let pace = (4.3 + random.nextDouble() * 1.1) / 3.6 // this walker's preferred speed, m/s
        let profile = Profile(index, ds: max(0.5, total / 150_000.0))

        // Decide crossings and pauses first: brisk walking after a wait raises the ceiling.
        struct Event { let d: Double; let stopSeconds: Int; let slowCap: Double? }
        var events: [Event] = []
        var brisk: [ClosedRange<Double>] = []

        let nodes = locateNodes(index, leg.nodes) ?? (pts.count > 2 ? (1..<(pts.count - 1)) : 1..<1)
            .filter { index.turnAngles[$0] > 35 }
            .map { (index.cumDistances[$0], RouteNode(location: pts[$0], kind: .crossing, branches: 3)) }
        var lastWait = -1000.0
        for (d, node) in nodes {
            if d < 15 || total - d < 15 { continue }
            if node.branches < 3 || node.kind == .merge { continue }
            if d - lastWait >= 40 && random.nextDouble() < 0.3 {
                // Waiting for the green man, then crossing a little faster.
                events.append(Event(d: d, stopSeconds: 5 + random.nextInt(36), slowCap: nil))
                brisk.append(d...(d + 15))
                lastWait = d
            } else {
                // Glance both ways.
                events.append(Event(d: d, stopSeconds: 0, slowCap: pace * (0.7 + random.nextDouble() * 0.15)))
            }
        }

        // Short pauses: checking the phone, a shop window, tying a lace…
        var pd = 30 + random.exponential(mean: 450)
        while pd < total - 25 {
            let seconds = random.nextDouble() < 0.8 ? 2 + random.nextInt(9) : 15 + random.nextInt(46)
            events.append(Event(d: pd, stopSeconds: seconds, slowCap: nil))
            pd += 30 + random.exponential(mean: 450)
        }

        // Distances only grow while filling, so walk the (ordered) brisk stretches with a cursor.
        var briskIndex = 0
        profile.fillCruise(random, noiseSigma: 0.06, noiseLength: 80) { d, _ in
            while briskIndex < brisk.count && brisk[briskIndex].upperBound < d { briskIndex += 1 }
            return briskIndex < brisk.count && brisk[briskIndex].contains(d) ? pace * 1.15 : pace
        }
        // People round corners a bit slower; they don't brake for gentle bends.
        if pts.count > 2 {
            for i in 1..<(pts.count - 1) {
                let a = index.turnAngles[i]
                if a < 40 { continue }
                profile.capRange(index.cumDistances[i] - 1.5, index.cumDistances[i] + 1.5, pace * (a > 100 ? 0.6 : 0.8))
            }
        }
        for e in events {
            if e.stopSeconds > 0 { profile.stop(e.d, e.stopSeconds) }
            if let cap = e.slowCap { profile.capRange(e.d - 2, e.d + 1, cap) }
        }

        let speeds = profile.solve(startSpeed: startSpeedMps, endSpeed: endSpeedMps, decel: 1.0) { _ in 0.7 }
        let track = profile.sample(speeds)
        return addLateralWander(track, random, sigmaMeters: 0.5, tauSeconds: 20)
    }

    // MARK: - Straight line

    /// Smart pace for "Line" legs: cruise at the chosen speed with smooth starts, stops and drift.
    static func line(_ points: [LatLng], cruiseKmH: Double, _ random: Rng, startSpeedMps: Double = 0, endSpeedMps: Double = 0) -> [LatLng] {
        if points.count < 2 { return points }
        let index = PolylineIndex(points)
        let total = index.totalDistance
        if total <= 0.3 { return [points[0], points[points.count - 1]] }
        let cruise = max(cruiseKmH / 3.6, 0.3)
        let profile = Profile(index, ds: max(cruise < 3 ? 0.5 : 2.0, total / 150_000.0))
        profile.fillCruise(random, noiseSigma: 0.03, noiseLength: 300) { _, _ in cruise }
        applyCurvature(index, profile, window: 20) { radius in (3.0 * radius).squareRoot() }
        let accel = max(min(1.5, cruise / 2), 0.3)
        let speeds = profile.solve(startSpeed: startSpeedMps, endSpeed: endSpeedMps, decel: accel * 1.3) { _ in accel }
        return profile.sample(speeds)
    }

    // MARK: - Shared machinery

    /// Speed ceilings on a regular grid along the leg, then solved into a feasible profile.
    /// Cells are `ds` metres apart; `holds[k]` is a full stop of that many seconds at cell k.
    final class Profile {
        let index: PolylineIndex
        let ds: Double
        let total: Double
        let n: Int
        let s: [Double]
        var vmax: [Double]
        var holds: [Int]

        init(_ index: PolylineIndex, ds: Double) {
            self.index = index
            self.ds = ds
            total = index.totalDistance
            n = max(1, Int(ceil(total / ds)))
            let total = self.total
            s = (0...n).map { min(Double($0) * ds, total) }
            vmax = [Double](repeating: MotionSimulator.maxSpeed, count: n + 1)
            holds = [Int](repeating: 0, count: n + 1)
        }

        func cell(_ d: Double) -> Int {
            let k = (d / ds).rounded()
            if !k.isFinite { return 0 }
            return Int(k.clamped(0, Double(n)))
        }

        func cap(_ d: Double, _ v: Double) {
            let k = cell(d)
            vmax[k] = min(vmax[k], v)
        }

        func capRange(_ from: Double, _ to: Double, _ v: Double) {
            let a = cell(from)
            let b = cell(to)
            guard a <= b else { return }
            for k in a...b { vmax[k] = min(vmax[k], v) }
        }

        func stop(_ d: Double, _ seconds: Int) {
            let k = cell(d)
            vmax[k] = 0
            holds[k] += seconds
        }

        /// Base speed at each cell, times a slowly drifting factor (Ornstein–Uhlenbeck in distance).
        func fillCruise(_ random: Rng, noiseSigma: Double, noiseLength: Double, base: (Double, Int) -> Double) {
            var f = 1.0
            let step = (2 * ds / noiseLength).squareRoot() * noiseSigma
            var seg = 0
            let segCount = index.segmentDistances.count
            for k in 0...n {
                while seg < segCount - 1 && index.cumDistances[seg + 1] < s[k] { seg += 1 }
                f += -(f - 1) * (ds / noiseLength) + step * random.nextGaussian()
                f = f.clamped(1 - 2.5 * noiseSigma, 1 + 2.5 * noiseSigma)
                vmax[k] = min(vmax[k], base(s[k], seg) * f)
            }
        }

        func solve(startSpeed: Double, endSpeed: Double, decel: Double, accel: (Double) -> Double) -> [Double] {
            var v = vmax
            v[0] = min(v[0], startSpeed)
            v[n] = min(v[n], endSpeed)
            for k in stride(from: n - 1, through: 0, by: -1) {
                v[k] = min(v[k], (v[k + 1] * v[k + 1] + 2 * decel * (s[k + 1] - s[k])).squareRoot())
            }
            for k in 1...n {
                v[k] = min(v[k], (v[k - 1] * v[k - 1] + 2 * accel(v[k - 1]) * (s[k] - s[k - 1])).squareRoot())
            }
            return v
        }

        /// Positions once per second. First point is the leg start, last is the leg end.
        func sample(_ v: [Double]) -> [LatLng] {
            var arrive = [Double](repeating: 0, count: n + 1)
            var leave = [Double](repeating: 0, count: n + 1)
            leave[0] = Double(holds[0])
            for k in 1...n {
                let avg = max((v[k - 1] + v[k]) / 2, 0.05)
                arrive[k] = leave[k - 1] + (s[k] - s[k - 1]) / avg
                leave[k] = arrive[k] + Double(holds[k])
            }
            let end = arrive[n]
            var out: [LatLng] = []
            out.reserveCapacity(Int(ceil(end)) + 2)
            out.append(index.polyline[0])
            var k = 0
            var t = 1.0
            while t < end {
                while k < n && arrive[k + 1] <= t { k += 1 }
                let d: Double
                if k >= n || t < leave[k] {
                    d = s[k]
                } else {
                    let span = arrive[k + 1] - leave[k]
                    let f = span > 0 ? ((t - leave[k]) / span).clamped(0, 1) : 1
                    d = s[k] + (s[k + 1] - s[k]) * f
                }
                out.append(index.pointAt(d))
                t += 1
            }
            out.append(index.polyline[index.polyline.count - 1])
            return out
        }
    }

    /// Caps speed where the road curves: R from the net heading change within ±`window` metres.
    private static func applyCurvature(_ index: PolylineIndex, _ profile: Profile, window: Double, speedForRadius: (Double) -> Double) {
        let size = index.polyline.count
        if size < 3 { return }
        var prefix = [Double](repeating: 0, count: size + 1)
        for i in 0..<size { prefix[i + 1] = prefix[i] + Geo.radians(index.signedTurns[i]) }
        var lo = 0
        var hi = 0
        for i in 1..<(size - 1) {
            if index.turnAngles[i] < 1 { continue }
            let c = index.cumDistances[i]
            while index.cumDistances[lo] < c - window { lo += 1 }
            while hi + 1 < size && index.cumDistances[hi + 1] <= c + window { hi += 1 }
            let net = abs(prefix[hi + 1] - prefix[lo])
            if net < 1e-3 { continue }
            let radius = (2 * window) / net
            profile.capRange(c - 6, c + 6, speedForRadius(radius))
        }
    }

    /// Distances along the leg for each OSRM node, or nil if the leg has none.
    private static func locateNodes(_ index: PolylineIndex, _ nodes: [RouteNode]) -> [(Double, RouteNode)]? {
        if nodes.isEmpty { return nil }
        var from = 0
        return nodes.map { node in
            let v = index.nearestVertex(node.location, from: from)
            from = v
            return (index.cumDistances[v], node)
        }
    }

    /// Shifts a walking track sideways by a slowly wandering offset (people don't walk the
    /// centre line of a path). The offset freezes while standing still.
    private static func addLateralWander(_ track: [LatLng], _ random: Rng, sigmaMeters: Double, tauSeconds: Double) -> [LatLng] {
        if track.count < 3 { return track }
        var out: [LatLng] = []
        out.reserveCapacity(track.count)
        out.append(track[0])
        var offset = 0.0
        let step = sigmaMeters * (2 / tauSeconds).squareRoot()
        let lastIndex = track.count - 1
        for i in 1..<lastIndex {
            let prev = track[i - 1]
            if Geo.distanceMeters(prev, track[i]) <= 0.05 {
                out.append(out[out.count - 1]) // standing still
                continue
            }
            offset += -offset / tauSeconds + step * random.nextGaussian()
            // Ease back onto the line over the last few seconds so the leg ends exactly at its stop.
            let taper = min(Double(lastIndex - i) / 5, 1)
            let heading = Geo.radians(Geo.bearing(prev, track[i + 1]))
            out.append(Geo.offset(track[i], headingRad: heading + .pi / 2, meters: offset * taper))
        }
        out.append(track[lastIndex])
        return out
    }
}
