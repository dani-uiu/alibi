package com.alibi.spoofer.util

import kotlin.math.abs

/**
 * Precomputed distances/bearings for a polyline, with O(log n) lookups so
 * sampling long routes doesn't rescan the whole path every second.
 */
internal class PolylineIndex(val polyline: List<LatLng>) {
    val segmentDistances = DoubleArray(polyline.size - 1)
    val cumDistances = DoubleArray(polyline.size)
    val bearings = FloatArray(polyline.size - 1)
    /** Turn angle at each node (0 at the ends). */
    val turnAngles = FloatArray(polyline.size)
    /** Signed turn at each node in degrees (positive = right), so S-bends can cancel out. */
    val signedTurns = FloatArray(polyline.size)
    private val nextTurnCache = HashMap<Float, IntArray>()

    init {
        for (i in 0 until polyline.size - 1) {
            segmentDistances[i] = RouteCalculator.computeDistanceMeters(polyline[i], polyline[i + 1])
            cumDistances[i + 1] = cumDistances[i] + segmentDistances[i]
            bearings[i] = RouteCalculator.calculateBearing(polyline[i], polyline[i + 1])
        }
        for (i in 1 until polyline.size - 1) {
            // Ignore zero-length segments: their bearing is meaningless.
            if (segmentDistances[i - 1] < 0.05 || segmentDistances[i] < 0.05) continue
            var diff = bearings[i] - bearings[i - 1]
            if (diff > 180f) diff -= 360f
            if (diff < -180f) diff += 360f
            signedTurns[i] = diff
            turnAngles[i] = abs(diff)
        }
    }

    /**
     * Nearest vertex to [p], searching forward from [fromIndex] (route features come in
     * order, so this stays linear overall and can't snap to an earlier pass of a loop).
     */
    fun nearestVertex(p: LatLng, fromIndex: Int, window: Int = 600): Int {
        val cosLat = kotlin.math.cos(Math.toRadians(p.latitude))
        var best = fromIndex.coerceIn(0, polyline.lastIndex)
        var bestD = Double.MAX_VALUE
        val end = (fromIndex + window).coerceAtMost(polyline.lastIndex)
        for (i in fromIndex.coerceAtLeast(0)..end) {
            val dLat = polyline[i].latitude - p.latitude
            val dLng = (polyline[i].longitude - p.longitude) * cosLat
            val d = dLat * dLat + dLng * dLng
            if (d < bestD) {
                bestD = d
                best = i
            }
        }
        return best
    }

    val totalDistance: Double get() = cumDistances.last()

    /** Index of the segment containing [d]. */
    fun segmentAt(d: Double): Int {
        if (d <= 0.0) return 0
        var lo = 0
        var hi = segmentDistances.size - 1
        while (lo < hi) {
            val mid = (lo + hi + 1) ushr 1
            if (cumDistances[mid] < d) lo = mid else hi = mid - 1
        }
        return lo
    }

    fun pointAt(d: Double): LatLng {
        if (d <= 0.0) return polyline.first()
        if (d >= totalDistance) return polyline.last()
        val seg = segmentAt(d)
        val len = segmentDistances[seg]
        val f = if (len > 0.0) ((d - cumDistances[seg]) / len).coerceIn(0.0, 1.0) else 0.0
        val p1 = polyline[seg]
        val p2 = polyline[seg + 1]
        return LatLng(
            p1.latitude + (p2.latitude - p1.latitude) * f,
            p1.longitude + (p2.longitude - p1.longitude) * f
        )
    }

    /** Distance from [d] to the next node with a turn sharper than [threshold], or MAX_VALUE. */
    fun distanceToNextTurn(d: Double, threshold: Float): Double {
        val next = nextTurnCache.getOrPut(threshold) {
            // next[i] = first node index >= i whose turn angle exceeds threshold, or -1
            IntArray(polyline.size).also { arr ->
                var upcoming = -1
                for (i in polyline.size - 1 downTo 0) {
                    if (turnAngles[i] > threshold) upcoming = i
                    arr[i] = upcoming
                }
            }
        }
        val node = next[segmentAt(d) + 1]
        return if (node < 0) Double.MAX_VALUE else cumDistances[node] - d
    }
}
