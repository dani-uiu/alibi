package com.alibi.spoofer.util

import java.util.Random
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt

/** What happens at a route node, taken from OSRM's turn-by-turn steps. */
enum class NodeKind { TURN, SHARP_TURN, UTURN, ROUNDABOUT, END_OF_ROAD, CROSSING, MERGE }

/** A junction or manoeuvre on a routed leg. [branches] = roads meeting there (3+ = real intersection). */
data class RouteNode(val location: LatLng, val kind: NodeKind, val branches: Int)

/**
 * Turns a route's geometry into a believable one-point-per-second track.
 *
 * Instead of nudging the speed up and down second by second, each leg gets a
 * proper speed profile along its length:
 *  1. a ceiling at every few metres: road speed (with slow drift and traffic),
 *     curve speed from road curvature, caps at turns and roundabouts, and full stops
 *     at junctions that likely have a red light, stop sign or crossing;
 *  2. a backward pass so braking for each ceiling starts early enough, and a forward
 *     pass so acceleration is limited (and weaker at high speed, like a real engine);
 *  3. time integration along the profile, sampled once per second.
 *
 * Every trip draws its own "driver" or "walker" (preferred pace, how hard they brake
 * and accelerate), so no two runs of the same route look identical.
 */
internal object MotionSimulator {

    // ------------------------------------------------------------------ car

    fun drive(
        leg: RoutePolyline,
        random: Random,
        startSpeedMps: Double = 0.0,
        endSpeedMps: Double = 0.0
    ): List<LatLng> {
        val pts = leg.points
        if (pts.size < 2) return pts
        val index = PolylineIndex(pts)
        val total = index.totalDistance
        if (total <= 0.5) return listOf(pts.first(), pts.last())

        // Driver personality.
        val speedFactor = 0.96 + random.nextDouble() * 0.10
        val lateralAccel = 2.2 + random.nextDouble() * 1.0 // m/s² they're happy to take in a curve
        val accel0 = 2.0 + random.nextDouble() * 0.8       // m/s² pulling away
        val decel = 1.8 + random.nextDouble() * 0.8        // m/s² comfortable braking

        val profile = Profile(index, max(2.0, total / 150_000.0))

        // Road speed per segment (m/s).
        val roadSpeed = DoubleArray(pts.size - 1) { i ->
            val routed = leg.speedsMps?.getOrNull(i)
            if (routed != null && routed > 0.5) {
                routed.coerceIn(10.0 / 3.6, 130.0 / 3.6)
            } else {
                val d = index.segmentDistances[i]
                val kmh = when {
                    d > 150.0 -> 80.0 + ((d - 150.0) / 10.0).coerceAtMost(30.0)
                    d < 60.0 -> 30.0 + (d / 60.0) * 15.0
                    else -> 45.0 + ((d - 60.0) / 90.0) * 35.0
                }
                kmh / 3.6
            }
        }
        // OSRM's defaults for small streets (~25 km/h) are cautious; real traffic is a bit quicker there.
        fun cruiseFor(road: Double): Double =
            if (road < 35 / 3.6) min(road * 1.25, 35 / 3.6) else road

        // Occasional slow traffic on urban roads.
        val congestion = ArrayList<Triple<Double, Double, Double>>() // from, to, factor
        run {
            var d = exponential(random, 2500.0)
            while (d < total) {
                val road = roadSpeed[index.segmentAt(d)]
                if (road < 60 / 3.6 && random.nextDouble() < 0.5) {
                    val len = 100.0 + random.nextDouble() * 250.0
                    congestion += Triple(d, d + len, 0.35 + random.nextDouble() * 0.35)
                }
                d += exponential(random, 2500.0)
            }
        }

        profile.fillCruise(random, noiseSigma = 0.03, noiseLength = 300.0) { d, seg ->
            var v = cruiseFor(roadSpeed[seg]) * speedFactor
            for ((from, to, f) in congestion) if (d in from..to) v *= f
            v
        }

        // Curves: v = sqrt(a_lat · R), with R from the heading change over ±20 m.
        applyCurvature(index, profile, window = 20.0) { radius -> sqrt(lateralAccel * radius) }
        // Sharp corners at a single vertex (typical of intersections in OSM geometry).
        for (i in 1 until pts.size - 1) {
            val a = index.turnAngles[i]
            if (a < 45f) continue
            val cap = when {
                a <= 90f -> 8.3 - (a - 45f) * (3.3 / 45.0)
                else -> (5.0 - (a - 90f) * (2.0 / 45.0)).coerceAtLeast(3.0)
            }
            profile.capRange(index.cumDistances[i] - 4.0, index.cumDistances[i] + 4.0, cap)
        }

        // Junctions: turn caps and probable stops.
        val nodes = locateNodes(index, leg.nodes) ?: fallbackDriveNodes(index, roadSpeed)
        var lastStop = -1000.0
        for ((d, node) in nodes) {
            if (d < 30.0 || total - d < 30.0) continue
            val road = roadSpeed[index.segmentAt(d)]
            val urban = road < 65 / 3.6
            var stopChance = 0.0
            var signLike = false
            when (node.kind) {
                NodeKind.UTURN -> { profile.cap(d, 10 / 3.6); stopChance = 0.3; signLike = true }
                NodeKind.SHARP_TURN -> { profile.cap(d, 13 / 3.6); stopChance = if (urban) 0.5 else 0.15 }
                NodeKind.TURN -> {
                    profile.cap(d, (17 + random.nextDouble() * 7) / 3.6)
                    stopChance = when {
                        node.branches < 3 -> 0.0
                        urban -> 0.45
                        else -> 0.15
                    }
                }
                NodeKind.END_OF_ROAD -> { profile.cap(d, 12 / 3.6); stopChance = 0.85; signLike = road < 40 / 3.6 }
                NodeKind.ROUNDABOUT -> { profile.cap(d, (22 + random.nextDouble() * 8) / 3.6); stopChance = 0.2; signLike = true }
                NodeKind.CROSSING -> stopChance = when {
                    !urban -> 0.0
                    node.branches >= 4 -> 0.28
                    else -> 0.08
                }
                NodeKind.MERGE -> Unit
            }
            if (stopChance > 0 && d - lastStop >= 120.0 && random.nextDouble() < stopChance) {
                // Stop signs and yields are short; a red light is anywhere in its cycle when we arrive.
                val seconds = if (signLike || (road < 35 / 3.6 && node.branches <= 3 && random.nextBoolean())) {
                    1 + random.nextInt(4)
                } else {
                    4 + random.nextInt(52)
                }
                profile.stop(d, seconds)
                lastStop = d
            }
        }

        val speeds = profile.solve(
            startSpeed = startSpeedMps,
            endSpeed = endSpeedMps,
            decel = decel,
            accel = { v -> accel0 * (1.0 - 0.6 * (v / 30.0).coerceAtMost(1.0)) }
        )
        return profile.sample(speeds)
    }

    private fun fallbackDriveNodes(index: PolylineIndex, roadSpeed: DoubleArray): List<Pair<Double, RouteNode>> {
        val out = ArrayList<Pair<Double, RouteNode>>()
        var urbanSinceLast = 0.0
        for (i in 1 until index.polyline.size - 1) {
            val prev = index.segmentDistances[i - 1]
            if (roadSpeed[i - 1] < 50 / 3.6) urbanSinceLast += prev
            val d = index.cumDistances[i]
            when {
                index.turnAngles[i] > 50f -> {
                    out += d to RouteNode(index.polyline[i], NodeKind.TURN, 3)
                    urbanSinceLast = 0.0
                }
                urbanSinceLast >= 450.0 -> {
                    out += d to RouteNode(index.polyline[i], NodeKind.CROSSING, 4)
                    urbanSinceLast = 0.0
                }
            }
        }
        return out
    }

    // ------------------------------------------------------------------ walking

    fun walk(
        leg: RoutePolyline,
        random: Random,
        startSpeedMps: Double = 0.0,
        endSpeedMps: Double = 0.0
    ): List<LatLng> {
        val pts = leg.points
        if (pts.size < 2) return pts
        val index = PolylineIndex(pts)
        val total = index.totalDistance
        if (total <= 0.3) return listOf(pts.first(), pts.last())

        val pace = (4.3 + random.nextDouble() * 1.1) / 3.6 // this walker's preferred speed, m/s
        val profile = Profile(index, max(0.5, total / 150_000.0))

        // Decide crossings and pauses first: brisk walking after a wait raises the ceiling.
        data class Event(val d: Double, val stopSeconds: Int, val slowCap: Double?)
        val events = ArrayList<Event>()
        val brisk = ArrayList<ClosedFloatingPointRange<Double>>()

        val nodes = locateNodes(index, leg.nodes)
            ?: (1 until pts.size - 1).filter { index.turnAngles[it] > 35f }
                .map { index.cumDistances[it] to RouteNode(pts[it], NodeKind.CROSSING, 3) }
        var lastWait = -1000.0
        for ((d, node) in nodes) {
            if (d < 15.0 || total - d < 15.0) continue
            if (node.branches < 3 || node.kind == NodeKind.MERGE) continue
            if (d - lastWait >= 40.0 && random.nextDouble() < 0.3) {
                // Waiting for the green man, then crossing a little faster.
                events += Event(d, 5 + random.nextInt(36), null)
                brisk += d..(d + 15.0)
                lastWait = d
            } else {
                // Glance both ways.
                events += Event(d, 0, pace * (0.7 + random.nextDouble() * 0.15))
            }
        }

        // Short pauses: checking the phone, a shop window, tying a lace…
        run {
            var d = 30.0 + exponential(random, 450.0)
            while (d < total - 25.0) {
                val seconds = if (random.nextDouble() < 0.8) 2 + random.nextInt(9) else 15 + random.nextInt(46)
                events += Event(d, seconds, null)
                d += 30.0 + exponential(random, 450.0)
            }
        }

        // Distances only grow while filling, so walk the (ordered) brisk stretches with a cursor.
        var briskIndex = 0
        profile.fillCruise(random, noiseSigma = 0.06, noiseLength = 80.0) { d, _ ->
            while (briskIndex < brisk.size && brisk[briskIndex].endInclusive < d) briskIndex++
            if (briskIndex < brisk.size && d in brisk[briskIndex]) pace * 1.15 else pace
        }
        // People round corners a bit slower; they don't brake for gentle bends.
        for (i in 1 until pts.size - 1) {
            val a = index.turnAngles[i]
            if (a < 40f) continue
            profile.capRange(index.cumDistances[i] - 1.5, index.cumDistances[i] + 1.5, pace * if (a > 100f) 0.6 else 0.8)
        }
        for (e in events) {
            if (e.stopSeconds > 0) profile.stop(e.d, e.stopSeconds)
            e.slowCap?.let { profile.capRange(e.d - 2.0, e.d + 1.0, it) }
        }

        val speeds = profile.solve(startSpeedMps, endSpeedMps, decel = 1.0, accel = { 0.7 })
        val track = profile.sample(speeds)
        return addLateralWander(track, random, sigmaMeters = 0.5, tauSeconds = 20.0)
    }

    // ------------------------------------------------------------------ straight line

    /** Smart pace for "Line" legs: cruise at the chosen speed with smooth starts, stops and drift. */
    fun line(
        points: List<LatLng>,
        cruiseKmH: Double,
        random: Random,
        startSpeedMps: Double = 0.0,
        endSpeedMps: Double = 0.0
    ): List<LatLng> {
        if (points.size < 2) return points
        val index = PolylineIndex(points)
        val total = index.totalDistance
        if (total <= 0.3) return listOf(points.first(), points.last())
        val cruise = (cruiseKmH / 3.6).coerceAtLeast(0.3)
        val profile = Profile(index, max(if (cruise < 3.0) 0.5 else 2.0, total / 150_000.0))
        profile.fillCruise(random, noiseSigma = 0.03, noiseLength = 300.0) { _, _ -> cruise }
        applyCurvature(index, profile, window = 20.0) { radius -> sqrt(3.0 * radius) }
        val accel = min(1.5, cruise / 2.0).coerceAtLeast(0.3)
        val speeds = profile.solve(startSpeedMps, endSpeedMps, decel = accel * 1.3, accel = { accel })
        return profile.sample(speeds)
    }

    // ------------------------------------------------------------------ shared machinery

    /**
     * Speed ceilings on a regular grid along the leg, then solved into a feasible profile.
     * Cells are [ds] metres apart; `holds[k]` is a full stop of that many seconds at cell k.
     */
    private class Profile(val index: PolylineIndex, val ds: Double) {
        val total = index.totalDistance
        val n = max(1, ceil(total / ds).toInt())
        val s = DoubleArray(n + 1) { min(it * ds, total) }
        val vmax = DoubleArray(n + 1) { MAX_SPEED }
        val holds = IntArray(n + 1)

        fun cell(d: Double): Int = (d / ds).roundToInt().coerceIn(0, n)

        fun cap(d: Double, v: Double) {
            val k = cell(d)
            vmax[k] = min(vmax[k], v)
        }

        fun capRange(from: Double, to: Double, v: Double) {
            for (k in cell(from)..cell(to)) vmax[k] = min(vmax[k], v)
        }

        fun stop(d: Double, seconds: Int) {
            val k = cell(d)
            vmax[k] = 0.0
            holds[k] += seconds
        }

        /** Base speed at each cell, times a slowly drifting factor (Ornstein–Uhlenbeck in distance). */
        fun fillCruise(random: Random, noiseSigma: Double, noiseLength: Double, base: (Double, Int) -> Double) {
            var f = 1.0
            val step = sqrt(2.0 * ds / noiseLength) * noiseSigma
            var seg = 0
            for (k in 0..n) {
                while (seg < index.segmentDistances.size - 1 && index.cumDistances[seg + 1] < s[k]) seg++
                f += -(f - 1.0) * (ds / noiseLength) + step * random.nextGaussian()
                f = f.coerceIn(1.0 - 2.5 * noiseSigma, 1.0 + 2.5 * noiseSigma)
                vmax[k] = min(vmax[k], base(s[k], seg) * f)
            }
        }

        fun solve(startSpeed: Double, endSpeed: Double, decel: Double, accel: (Double) -> Double): DoubleArray {
            val v = vmax.copyOf()
            v[0] = min(v[0], startSpeed)
            v[n] = min(v[n], endSpeed)
            for (k in n - 1 downTo 0) {
                v[k] = min(v[k], sqrt(v[k + 1] * v[k + 1] + 2 * decel * (s[k + 1] - s[k])))
            }
            for (k in 1..n) {
                v[k] = min(v[k], sqrt(v[k - 1] * v[k - 1] + 2 * accel(v[k - 1]) * (s[k] - s[k - 1])))
            }
            return v
        }

        /** Positions once per second. First point is the leg start, last is the leg end. */
        fun sample(v: DoubleArray): List<LatLng> {
            val arrive = DoubleArray(n + 1)
            val leave = DoubleArray(n + 1)
            leave[0] = holds[0].toDouble()
            for (k in 1..n) {
                val avg = max((v[k - 1] + v[k]) / 2.0, 0.05)
                arrive[k] = leave[k - 1] + (s[k] - s[k - 1]) / avg
                leave[k] = arrive[k] + holds[k]
            }
            val end = arrive[n]
            val out = ArrayList<LatLng>(ceil(end).toInt() + 2)
            out += index.polyline.first()
            var k = 0
            var t = 1.0
            while (t < end) {
                while (k < n && arrive[k + 1] <= t) k++
                val d = if (k >= n || t < leave[k]) {
                    s[k]
                } else {
                    val span = arrive[k + 1] - leave[k]
                    val f = if (span > 0) ((t - leave[k]) / span).coerceIn(0.0, 1.0) else 1.0
                    s[k] + (s[k + 1] - s[k]) * f
                }
                out += index.pointAt(d)
                t += 1.0
            }
            out += index.polyline.last()
            return out
        }
    }

    /** Caps speed where the road curves: R from the net heading change within ±[window] metres. */
    private fun applyCurvature(index: PolylineIndex, profile: Profile, window: Double, speedForRadius: (Double) -> Double) {
        val size = index.polyline.size
        if (size < 3) return
        val prefix = DoubleArray(size + 1)
        for (i in 0 until size) prefix[i + 1] = prefix[i] + Math.toRadians(index.signedTurns[i].toDouble())
        var lo = 0
        var hi = 0
        for (i in 1 until size - 1) {
            if (index.turnAngles[i] < 1f) continue
            val c = index.cumDistances[i]
            while (index.cumDistances[lo] < c - window) lo++
            while (hi + 1 < size && index.cumDistances[hi + 1] <= c + window) hi++
            val net = abs(prefix[hi + 1] - prefix[lo])
            if (net < 1e-3) continue
            val radius = (2 * window) / net
            profile.capRange(c - 6.0, c + 6.0, speedForRadius(radius))
        }
    }

    /** Distances along the leg for each OSRM node, or null if the leg has none. */
    private fun locateNodes(index: PolylineIndex, nodes: List<RouteNode>): List<Pair<Double, RouteNode>>? {
        if (nodes.isEmpty()) return null
        var from = 0
        return nodes.map { node ->
            val v = index.nearestVertex(node.location, from)
            from = v
            index.cumDistances[v] to node
        }
    }

    /**
     * Shifts a walking track sideways by a slowly wandering offset (people don't walk the
     * centre line of a path). The offset freezes while standing still.
     */
    private fun addLateralWander(track: List<LatLng>, random: Random, sigmaMeters: Double, tauSeconds: Double): List<LatLng> {
        if (track.size < 3) return track
        val out = ArrayList<LatLng>(track.size)
        out += track.first()
        var offset = 0.0
        val step = sigmaMeters * sqrt(2.0 / tauSeconds)
        for (i in 1 until track.lastIndex) {
            val prev = track[i - 1]
            if (RouteCalculator.computeDistanceMeters(prev, track[i]) <= 0.05) {
                out += out.last() // standing still
                continue
            }
            offset += -offset / tauSeconds + step * random.nextGaussian()
            // Ease back onto the line over the last few seconds so the leg ends exactly at its stop.
            val taper = ((track.lastIndex - i) / 5.0).coerceAtMost(1.0)
            val heading = Math.toRadians(RouteCalculator.calculateBearing(prev, track[i + 1]).toDouble())
            out += offsetMeters(track[i], heading + Math.PI / 2, offset * taper)
        }
        out += track.last()
        return out
    }

    private fun exponential(random: Random, mean: Double): Double = -mean * ln(1.0 - random.nextDouble())

    private const val MAX_SPEED = 70.0 // m/s, a hard ceiling no profile goes above

    /** Point [meters] away from [p] along compass [headingRad]. */
    fun offsetMeters(p: LatLng, headingRad: Double, meters: Double): LatLng {
        if (meters == 0.0) return p
        val dLat = meters * cos(headingRad) / 111_320.0
        val dLng = meters * sin(headingRad) / (111_320.0 * cos(Math.toRadians(p.latitude)).coerceAtLeast(1e-6))
        return LatLng(p.latitude + dLat, p.longitude + dLng)
    }
}
