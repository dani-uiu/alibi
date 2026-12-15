package com.alibi.spoofer.util

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.util.Locale
import java.util.Random
import java.util.concurrent.ConcurrentHashMap
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.round
import kotlin.math.sin
import kotlin.math.sqrt

fun Double.round(decimals: Int): Double {
    var multiplier = 1.0
    repeat(decimals) { multiplier *= 10.0 }
    return round(this * multiplier) / multiplier
}

enum class RouteMode(
    val displayName: String,
    val defaultSpeedKmH: Float,
    val minSpeedKmH: Float,
    val maxSpeedKmH: Float,
) {
    SIMPLE_LINE("Simple Line", 50f, 10f, 150f),
    CAR_RIDE("Car Ride", 50f, 20f, 120f),
    WALKING("Walking", 5f, 1f, 15f)
}

/**
 * Geometry for one leg.
 * @param speedsMps optional per-segment average speed from OSRM (size = points.size - 1).
 * @param isFallback true when routing failed and this is just a straight line.
 */
data class RoutePolyline(
    val points: List<LatLng>,
    val speedsMps: List<Double>? = null,
    val isFallback: Boolean = false,
    /** Junctions and manoeuvres along the leg, in order (from OSRM steps). */
    val nodes: List<RouteNode> = emptyList()
)

object RouteCalculator {

    private val routeCache = ConcurrentHashMap<String, RoutePolyline>()

    fun clearCache() {
        routeCache.clear()
    }

    internal fun putInCache(key: String, polyline: RoutePolyline) {
        routeCache[key] = polyline
    }

    fun buildCacheKey(start: LatLng, end: LatLng, mode: RouteMode): String {
        return "${mode}_${start.latitude.round(5)}_${start.longitude.round(5)}_${end.latitude.round(5)}_${end.longitude.round(5)}"
    }

    /**
     * Builds a one-point-per-second playback route for [waypoints].
     * Waits are returned as holds (see [SimulatedRoute.holdsAtIndex]), not repeated points.
     * The last stop's wait is ignored: playback stays at the destination until stopped.
     */
    suspend fun calculateComplexRoute(
        waypoints: List<Waypoint>,
        isSmartDrive: Boolean = false,
        random: Random = Random()
    ): SimulatedRoute = withContext(Dispatchers.IO) {
        if (waypoints.size < 2) return@withContext SimulatedRoute.EMPTY

        val points = ArrayList<LatLng>()
        val holds = HashMap<Int, Int>()
        val fallbackLegs = HashSet<Int>()
        var distance = 0.0
        val legCount = waypoints.size - 1
        fun isSmart(i: Int) = isSmartDrive || waypoints[i].isSmartDrive
        var carriedSpeed = 0.0

        for ((legIndex, pair) in waypoints.zipWithNext().withIndex()) {
            ensureActive()
            val (from, to) = pair
            val mode = from.modeToNext

            val leg = fetchPolyline(from.location, to.location, mode)
            if (leg.isFallback) fallbackLegs += legIndex
            distance += polylineLength(leg.points)

            val sampled = if (isSmart(legIndex)) {
                // Roll through a stop that has no wait when the next leg is travelled the same way.
                val next = legIndex + 1
                val rollThrough = next < legCount && to.waitTimeSeconds == 0 && isSmart(next) &&
                    to.modeToNext == mode && !leg.isFallback
                val endSpeed = if (rollThrough) passThroughSpeed(mode) else 0.0
                val start = if (legIndex > 0 && from.waitTimeSeconds == 0) carriedSpeed else 0.0
                carriedSpeed = endSpeed
                sampleSmartLeg(leg, mode, from.speedKmHToNext, random, start, endSpeed)
            } else {
                carriedSpeed = 0.0
                samplePolylineDynamically(leg.points, from.speedKmHToNext)
            }
            if (sampled.isEmpty()) continue

            if (points.isEmpty()) {
                points.addAll(sampled)
            } else {
                points.addAll(sampled.drop(1))
            }

            if (legIndex == 0 && from.waitTimeSeconds > 0) {
                holds[0] = from.waitTimeSeconds.coerceAtMost(Waypoint.MAX_WAIT_SECONDS)
            }
            val isLastStop = legIndex == waypoints.size - 2
            if (!isLastStop && to.waitTimeSeconds > 0) {
                holds[points.lastIndex] = to.waitTimeSeconds.coerceAtMost(Waypoint.MAX_WAIT_SECONDS)
            }
        }

        SimulatedRoute(points, holds, fallbackLegs, distance)
    }

    suspend fun fetchPolyline(
        start: LatLng,
        end: LatLng,
        mode: RouteMode
    ): RoutePolyline = withContext(Dispatchers.IO) {
        when (mode) {
            RouteMode.SIMPLE_LINE -> RoutePolyline(listOf(start, end))
            RouteMode.CAR_RIDE, RouteMode.WALKING ->
                fetchOsrmPolyline(start, end, mode) ?: RoutePolyline(listOf(start, end), isFallback = true)
        }
    }

    fun fetchOsrmPolyline(start: LatLng, end: LatLng, mode: RouteMode): RoutePolyline? {
        if (mode == RouteMode.SIMPLE_LINE) return RoutePolyline(listOf(start, end))

        val cacheKey = buildCacheKey(start, end, mode)
        routeCache[cacheKey]?.let { if (it.points.size >= 2) return it }

        // Always format with a dot decimal and no scientific notation.
        val coords = String.format(
            Locale.US, "%.6f,%.6f;%.6f,%.6f",
            start.longitude, start.latitude, end.longitude, end.latitude
        )
        val query = "?overview=full&geometries=polyline&annotations=speed&steps=true"
        val urls = when (mode) {
            RouteMode.WALKING -> listOf(
                "https://routing.openstreetmap.de/routed-foot/route/v1/foot/$coords$query",
                "https://router.project-osrm.org/route/v1/foot/$coords$query"
            )
            else -> listOf(
                "https://router.project-osrm.org/route/v1/driving/$coords$query",
                "https://routing.openstreetmap.de/routed-car/route/v1/driving/$coords$query"
            )
        }

        for (url in urls) {
            val res = Http.get(url)
            if (res is HttpResult.Ok) {
                val parsed = parseOsrmResponse(res.body)
                if (parsed != null) {
                    routeCache[cacheKey] = parsed
                    return parsed
                }
            }
        }
        return null
    }

    internal fun parseOsrmResponse(jsonString: String): RoutePolyline? {
        return try {
            val root = JSONObject(jsonString)
            if (root.optString("code") != "Ok") return null
            val routes = root.optJSONArray("routes") ?: return null
            if (routes.length() == 0) return null
            val firstRoute = routes.getJSONObject(0)

            val points = when (val geometry = firstRoute.opt("geometry")) {
                is String -> decodePolyline(geometry)
                is JSONObject -> {
                    val coordinates = geometry.optJSONArray("coordinates") ?: return null
                    (0 until coordinates.length()).map { i ->
                        val c = coordinates.getJSONArray(i)
                        LatLng(c.getDouble(1), c.getDouble(0))
                    }
                }
                else -> return null
            }
            if (points.size < 2) return null

            // Per-segment speeds from all legs, if present and consistent with the geometry.
            val speeds = ArrayList<Double>()
            val legs = firstRoute.optJSONArray("legs")
            if (legs != null) {
                for (l in 0 until legs.length()) {
                    val arr = legs.getJSONObject(l).optJSONObject("annotation")?.optJSONArray("speed") ?: continue
                    for (i in 0 until arr.length()) speeds += arr.optDouble(i, Double.NaN)
                }
            }
            val usableSpeeds = speeds.takeIf { it.size == points.size - 1 && it.none { s -> s.isNaN() } }

            RoutePolyline(points, usableSpeeds, nodes = parseNodes(firstRoute))
        } catch (_: Exception) {
            null
        }
    }

    /** Junctions from OSRM steps: the manoeuvre at each step, plus every real intersection passed. */
    internal fun parseNodes(route: JSONObject): List<RouteNode> {
        val out = ArrayList<RouteNode>()
        val legs = route.optJSONArray("legs") ?: return out
        for (l in 0 until legs.length()) {
            val steps = legs.optJSONObject(l)?.optJSONArray("steps") ?: continue
            for (j in 0 until steps.length()) {
                val step = steps.optJSONObject(j) ?: continue
                val maneuver = step.optJSONObject("maneuver")
                val type = maneuver?.optString("type").orEmpty()
                val modifier = maneuver?.optString("modifier").orEmpty()
                val inRoundabout = type == "roundabout" || type == "rotary" || type == "roundabout turn"
                val intersections = step.optJSONArray("intersections") ?: continue
                for (m in 0 until intersections.length()) {
                    val node = intersections.optJSONObject(m) ?: continue
                    val loc = node.optJSONArray("location") ?: continue
                    if (loc.length() < 2) continue
                    val branches = node.optJSONArray("bearings")?.length() ?: 0
                    val kind = when {
                        m == 0 -> maneuverKind(type, modifier, branches)
                        inRoundabout -> null // exits passed while going round
                        branches >= 3 -> NodeKind.CROSSING
                        else -> null
                    } ?: continue
                    out += RouteNode(LatLng(loc.getDouble(1), loc.getDouble(0)), kind, branches)
                }
            }
        }
        return out
    }

    private fun maneuverKind(type: String, modifier: String, branches: Int): NodeKind? = when {
        type == "depart" || type == "arrive" -> null
        type == "roundabout" || type == "rotary" || type == "roundabout turn" -> NodeKind.ROUNDABOUT
        type.startsWith("exit ") -> null
        type == "end of road" -> NodeKind.END_OF_ROAD
        type == "merge" || type == "on ramp" || type == "off ramp" || type == "fork" -> NodeKind.MERGE
        modifier == "uturn" -> NodeKind.UTURN
        modifier.startsWith("sharp") -> NodeKind.SHARP_TURN
        modifier == "left" || modifier == "right" -> NodeKind.TURN
        branches >= 3 -> NodeKind.CROSSING
        else -> null
    }

    fun decodePolyline(encoded: String): List<LatLng> {
        val poly = ArrayList<LatLng>()
        var index = 0
        val len = encoded.length
        var lat = 0
        var lng = 0

        while (index < len) {
            var b: Int
            var shift = 0
            var result = 0
            do {
                if (index >= len) break
                b = encoded[index++].code - 63
                result = result or (b and 0x1f shl shift)
                shift += 5
            } while (b >= 0x20)
            val dlat = if (result and 1 != 0) (result shr 1).inv() else result shr 1
            lat += dlat

            shift = 0
            result = 0
            do {
                if (index >= len) break
                b = encoded[index++].code - 63
                result = result or (b and 0x1f shl shift)
                shift += 5
            } while (b >= 0x20)
            val dlng = if (result and 1 != 0) (result shr 1).inv() else result shr 1
            lng += dlng

            poly.add(LatLng(lat.toDouble() / 1E5, lng.toDouble() / 1E5))
        }
        return poly
    }

    fun polylineLength(points: List<LatLng>): Double =
        points.zipWithNext().sumOf { (a, b) -> computeDistanceMeters(a, b) }

    /** Constant-speed sampling (with slow-down before sharp turns), one point per second. */
    fun samplePolylineDynamically(
        polyline: List<LatLng>,
        baseSpeedKmH: Double
    ): List<LatLng> {
        if (polyline.size < 2) return polyline
        val index = PolylineIndex(polyline)
        val baseSpeedMps = baseSpeedKmH / 3.6

        if (index.totalDistance <= 0.0 || baseSpeedMps <= 0.0) {
            return listOf(polyline.first(), polyline.last())
        }

        val sampled = ArrayList<LatLng>()
        sampled.add(polyline.first())
        val random = Random()
        var distance = 0.0

        while (distance < index.totalDistance) {
            val nextTurn = index.distanceToNextTurn(distance, 30f)
            val speed = if (nextTurn < baseSpeedMps * 3) {
                baseSpeedMps * 0.45
            } else {
                baseSpeedMps * (1.0 + (random.nextDouble() * 0.10 - 0.05))
            }
            distance += speed
            if (distance >= index.totalDistance) {
                sampled.add(polyline.last())
                break
            }
            sampled.add(index.pointAt(distance))
        }
        return sampled
    }

    fun computeDistanceMeters(start: LatLng, end: LatLng): Double {
        val earthRadiusMeters = 6371000.0
        val dLat = Math.toRadians(end.latitude - start.latitude)
        val dLng = Math.toRadians(end.longitude - start.longitude)
        val a = sin(dLat / 2) * sin(dLat / 2) +
                cos(Math.toRadians(start.latitude)) * cos(Math.toRadians(end.latitude)) *
                sin(dLng / 2) * sin(dLng / 2)
        val c = 2 * atan2(sqrt(a), sqrt(1 - a))
        return earthRadiusMeters * c
    }

    fun calculateBearing(start: LatLng, end: LatLng): Float {
        val lat1 = Math.toRadians(start.latitude)
        val lat2 = Math.toRadians(end.latitude)
        val dLng = Math.toRadians(end.longitude - start.longitude)

        val y = sin(dLng) * cos(lat2)
        val x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLng)
        val compassBearing = (Math.toDegrees(atan2(y, x)) + 360) % 360
        return compassBearing.toFloat()
    }

    /** Smart walking pace for a bare polyline (no OSRM junction data). */
    fun sampleSmartWalkPolyline(polyline: List<LatLng>, random: Random = Random()): List<LatLng> =
        MotionSimulator.walk(RoutePolyline(polyline), random)

    /**
     * "Smart" sampling: a physical speed profile with acceleration, braking, curve speeds,
     * junction behaviour and pauses. See [MotionSimulator].
     */
    fun sampleSmartPolyline(
        polyline: List<LatLng>,
        mode: RouteMode = RouteMode.CAR_RIDE,
        speedsMps: List<Double>? = null,
        random: Random = Random()
    ): List<LatLng> = sampleSmartLeg(RoutePolyline(polyline, speedsMps), mode, mode.defaultSpeedKmH.toDouble(), random)

    internal fun sampleSmartLeg(
        leg: RoutePolyline,
        mode: RouteMode,
        cruiseKmH: Double,
        random: Random,
        startSpeedMps: Double = 0.0,
        endSpeedMps: Double = 0.0
    ): List<LatLng> = when {
        // A failed route is just a straight line: don't invent junctions on it.
        mode == RouteMode.SIMPLE_LINE || leg.isFallback -> MotionSimulator.line(
            leg.points,
            if (leg.isFallback && mode == RouteMode.WALKING) 4.8 else cruiseKmH,
            random, startSpeedMps, endSpeedMps
        )
        mode == RouteMode.WALKING -> MotionSimulator.walk(leg, random, startSpeedMps, endSpeedMps)
        else -> MotionSimulator.drive(leg, random, startSpeedMps, endSpeedMps)
    }

    /** Speed kept through a stop with no wait between two smart legs of the same kind. */
    private fun passThroughSpeed(mode: RouteMode): Double = when (mode) {
        RouteMode.CAR_RIDE -> 5.0
        RouteMode.WALKING -> 1.1
        RouteMode.SIMPLE_LINE -> 0.0
    }
}
