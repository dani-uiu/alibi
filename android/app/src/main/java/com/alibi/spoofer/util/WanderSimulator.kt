package com.alibi.spoofer.util

import java.util.Random
import kotlin.math.PI
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * How someone moves around inside a wander zone.
 * @param indoor GPS indoors is noticeably worse, so the service reports lower accuracy and more drift.
 */
enum class WanderStyle(
    val defaultRadiusM: Int,
    val indoor: Boolean
) {
    /** Room to room: long stays, short slow walks, a few rooms revisited. */
    HOME(12, true),
    /** Up and down aisles, stopping at shelves, now and then a longer stop (deli, checkout). */
    STORE(35, true),
    /** A relaxed stroll with the odd sit-down, like a park or a plaza. */
    OUTDOORS(120, false);

    companion object {
        const val MIN_RADIUS_M = 5
        const val MAX_RADIUS_M = 500
    }
}

/** A wander zone: a circle around [center]. */
data class WanderZone(
    val center: LatLng,
    val radiusM: Double,
    val style: WanderStyle
)

/**
 * Endless, believable movement inside a [WanderZone], one tick per second.
 * Works in local metres (east, north) around the centre and never leaves the circle.
 */
class WanderSimulator(
    private val zone: WanderZone,
    private val random: Random = Random(),
    start: LatLng? = null
) {
    data class Tick(
        val location: LatLng,
        val speedMps: Double,
        /** Direction of travel, or null while standing still. */
        val bearing: Float?,
        val isLingering: Boolean
    )

    private data class P(val x: Double, val y: Double) {
        operator fun plus(o: P) = P(x + o.x, y + o.y)
        operator fun minus(o: P) = P(x - o.x, y - o.y)
        operator fun times(f: Double) = P(x * f, y * f)
        val length get() = hypot(x, y)
    }

    private sealed interface Action {
        /** Walk to [target] at about [speed] m/s. */
        data class Walk(val target: P, val speed: Double) : Action
        /** Stay near [anchor] for [seconds], fidgeting within [fidgetM]. */
        data class Linger(val anchor: P, var seconds: Int, val fidgetM: Double) : Action
    }

    private val radius = zone.radiusM.coerceIn(WanderStyle.MIN_RADIUS_M.toDouble(), WanderStyle.MAX_RADIUS_M.toDouble())
    private val cosLat = cos(Math.toRadians(zone.center.latitude)).coerceAtLeast(1e-6)
    private val queue = ArrayDeque<Action>()

    private var pos: P = start?.let { toLocal(it) }?.let { clamp(it) } ?: P(0.0, 0.0)
    private var speed = 0.0
    private var fidgetTarget: P? = null

    // HOME: fixed rooms, some used more than others.
    private val rooms: List<Pair<P, Double>> by lazy {
        val count = (3 + (radius / 6).toInt()).coerceIn(3, 7)
        val minGap = min(3.0, radius * 0.5)
        val out = ArrayList<Pair<P, Double>>()
        var tries = 0
        while (out.size < count && tries++ < 500) {
            val p = randomPointIn(radius * 0.85)
            if (out.all { (it.first - p).length >= minGap }) out += p to (0.3 + random.nextDouble() * 1.7)
        }
        out
    }
    private var currentRoom = -1

    // STORE: parallel aisles at a random orientation.
    private val aisleAngle = random.nextDouble() * PI
    private val aisleSpacing = 3.0 + random.nextDouble() * 1.5
    /** Store visits slowly drift from one side to the other, like working through a shopping list. */
    private var aisleCursor = 0

    // OUTDOORS: heading for a correlated random walk.
    private var strollHeading = random.nextDouble() * 2 * PI

    fun next(): Tick {
        if (queue.isEmpty()) plan()
        return when (val action = queue.first()) {
            is Action.Walk -> walkTick(action)
            is Action.Linger -> lingerTick(action)
        }
    }

    // ------------------------------------------------------------------ ticks

    private fun walkTick(a: Action.Walk): Tick {
        val toTarget = a.target - pos
        val dist = toTarget.length
        // Ease in, walk with a little variation, ease out over the last metre or two.
        val desired = a.speed * (1.0 + random.nextGaussian() * 0.06)
        val brake = sqrt(2 * 0.6 * dist)
        speed = min(min(speed + 0.5, desired), max(brake, 0.2))
        val prev = pos
        if (dist <= speed || dist < 0.15) {
            pos = a.target
            queue.removeFirst()
            if (queue.firstOrNull() is Action.Linger) speed = 0.0
        } else {
            pos = clamp(pos + toTarget * (speed / dist))
        }
        val moved = (pos - prev).length
        return tick(moved, if (moved > 0.05) bearing(prev, pos) else null, lingering = false)
    }

    private fun lingerTick(a: Action.Linger): Tick {
        val prev = pos
        val target = fidgetTarget
        if (target != null) {
            val d = (target - pos).length
            pos = if (d <= 0.45) target.also { fidgetTarget = null } else pos + (target - pos) * (0.45 / d)
        } else if (a.fidgetM > 0 && random.nextDouble() < 1.0 / 25.0) {
            // Shift weight, turn to a shelf, cross the room to grab something.
            fidgetTarget = clamp(a.anchor + randomVector(a.fidgetM))
        }
        a.seconds--
        if (a.seconds <= 0 && fidgetTarget == null) queue.removeFirst()
        speed = 0.0
        val moved = (pos - prev).length
        return tick(moved, if (moved > 0.05) bearing(prev, pos) else null, lingering = true)
    }

    private fun tick(speedMps: Double, bearing: Float?, lingering: Boolean) =
        Tick(toLatLng(pos), speedMps, bearing, lingering)

    // ------------------------------------------------------------------ planning

    private fun plan() {
        when (zone.style) {
            WanderStyle.HOME -> planHome()
            WanderStyle.STORE -> planStore()
            WanderStyle.OUTDOORS -> planOutdoors()
        }
        if (queue.isEmpty()) queue += Action.Linger(pos, 10, 0.5)
    }

    private fun planHome() {
        val options = rooms.indices.filter { it != currentRoom }
        if (options.isEmpty()) {
            queue += Action.Linger(pos, logNormalSeconds(90.0, 20, 900), 1.0)
            return
        }
        // Weighted pick: the kitchen and living room get more visits than the hallway.
        val totalWeight = options.sumOf { rooms[it].second }
        var r = random.nextDouble() * totalWeight
        val pick = options.firstOrNull { r -= rooms[it].second; r <= 0 } ?: options.last()
        currentRoom = pick
        val target = rooms[pick].first
        val speed = 0.7 + random.nextDouble() * 0.4
        // Doorways: go via a point beside the straight line instead of cutting a perfect diagonal.
        val mid = (pos + target) * 0.5
        val bend = randomVector(min(1.5, (target - pos).length * 0.25))
        queue += Action.Walk(clamp(mid + bend), speed)
        queue += Action.Walk(target, speed)
        queue += Action.Linger(target, logNormalSeconds(120.0 * rooms[pick].second, 20, 1200), min(2.0, radius * 0.15))
    }

    private fun planStore() {
        val along = P(cos(aisleAngle), sin(aisleAngle))
        val across = P(-along.y, along.x)
        val maxAisle = max(0, (radius * 0.8 / aisleSpacing).toInt())
        // Next aisle: usually the neighbour, sometimes a jump back for something forgotten.
        aisleCursor = when {
            maxAisle == 0 -> 0
            random.nextDouble() < 0.15 -> random.nextInt(2 * maxAisle + 1) - maxAisle
            else -> {
                val stepDir = if (random.nextDouble() < 0.8) 1 else -1
                var n = aisleCursor + stepDir
                if (n > maxAisle || n < -maxAisle) n = -maxAisle + random.nextInt(2)
                n
            }
        }
        val offset = aisleCursor * aisleSpacing
        val halfLen = sqrt(max(radius * radius * 0.81 - offset * offset, 4.0))
        // Walk in from the end nearest to us.
        val endA = across * offset + along * halfLen
        val endB = across * offset - along * halfLen
        val (entry, exit) = if ((endA - pos).length < (endB - pos).length) endA to endB else endB to endA
        val speed = 0.8 + random.nextDouble() * 0.35

        // Out to the end of the current aisle, then along the end corridor into the next one.
        val acrossNow = pos.x * across.x + pos.y * across.y
        val entryAlong = entry.x * along.x + entry.y * along.y
        queue += Action.Walk(clamp(across * acrossNow + along * entryAlong), speed)
        queue += Action.Walk(clamp(entry), speed)

        // Browse down the aisle with stops at shelves.
        var t = 0.0
        val length = (exit - entry).length
        while (t < length) {
            t += 2.0 + random.nextDouble() * 6.0
            if (t >= length) break
            val p = entry + (exit - entry) * (t / length)
            queue += Action.Walk(clamp(p), speed)
            if (random.nextDouble() < 0.6) queue += Action.Linger(clamp(p), 3 + random.nextInt(35), 0.6)
        }
        queue += Action.Walk(clamp(exit), speed)
        // Now and then a long stop: deli counter, comparing labels, the checkout queue.
        if (random.nextDouble() < 0.12) queue += Action.Linger(clamp(exit), 60 + random.nextInt(180), 0.8)
    }

    private fun planOutdoors() {
        // Correlated heading, steering back inside when we get near the edge.
        strollHeading += random.nextGaussian() * 0.6
        val distFromCenter = pos.length
        if (distFromCenter > radius * 0.6) {
            val home = atan2(-pos.x, -pos.y)
            val diff = normalizeAngle(home - strollHeading)
            strollHeading += diff * (0.5 + 0.5 * (distFromCenter / radius))
        }
        val legLength = min(radius * 0.6, 8.0 + random.nextDouble() * 25.0)
        val target = clamp(pos + P(sin(strollHeading), cos(strollHeading)) * legLength)
        queue += Action.Walk(target, 1.05 + random.nextDouble() * 0.35)
        val r = random.nextDouble()
        when {
            r < 0.08 -> queue += Action.Linger(target, logNormalSeconds(90.0, 30, 600), 1.0) // a bench
            r < 0.30 -> queue += Action.Linger(target, 3 + random.nextInt(20), 0.5)           // a look around
        }
    }

    // ------------------------------------------------------------------ geometry

    private fun clamp(p: P): P {
        val limit = radius * 0.95
        val len = p.length
        return if (len <= limit) p else p * (limit / len)
    }

    private fun randomPointIn(r: Double): P {
        val a = random.nextDouble() * 2 * PI
        val d = r * sqrt(random.nextDouble())
        return P(d * sin(a), d * cos(a))
    }

    private fun randomVector(maxLen: Double): P {
        val a = random.nextDouble() * 2 * PI
        val d = maxLen * random.nextDouble()
        return P(d * sin(a), d * cos(a))
    }

    private fun logNormalSeconds(median: Double, min: Int, max: Int): Int =
        (median * exp(random.nextGaussian() * 0.8)).toInt().coerceIn(min, max)

    private fun bearing(a: P, b: P): Float =
        ((Math.toDegrees(atan2(b.x - a.x, b.y - a.y)) + 360.0) % 360.0).toFloat()

    private fun normalizeAngle(a: Double): Double {
        var x = a
        while (x > PI) x -= 2 * PI
        while (x < -PI) x += 2 * PI
        return x
    }

    private fun toLocal(p: LatLng) = P(
        (p.longitude - zone.center.longitude) * 111_320.0 * cosLat,
        (p.latitude - zone.center.latitude) * 111_320.0
    )

    private fun toLatLng(p: P) = LatLng(
        zone.center.latitude + p.y / 111_320.0,
        zone.center.longitude + p.x / (111_320.0 * cosLat)
    )
}
