package com.alibi.spoofer

import com.alibi.spoofer.util.LatLng
import com.alibi.spoofer.util.RouteCalculator
import com.alibi.spoofer.util.WanderSimulator
import com.alibi.spoofer.util.WanderStyle
import com.alibi.spoofer.util.WanderZone
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Random

class WanderSimulatorTest {

    private val center = LatLng(19.4326, -99.1332)

    @Test
    fun everyStyleStaysInsideItsZoneAndMovesLikeAPerson() {
        for (style in WanderStyle.entries) {
            for (radius in listOf(WanderStyle.MIN_RADIUS_M, style.defaultRadiusM, 300)) {
                val sim = WanderSimulator(WanderZone(center, radius.toDouble(), style), Random(radius.toLong()))
                var prev: LatLng? = null
                var moved = 0
                var lingered = 0
                repeat(4 * 3600) {
                    val tick = sim.next()
                    val fromCenter = RouteCalculator.computeDistanceMeters(center, tick.location)
                    assertTrue("$style r=$radius left the zone: $fromCenter m", fromCenter <= radius + 0.01)
                    prev?.let { p ->
                        val step = RouteCalculator.computeDistanceMeters(p, tick.location)
                        assertTrue("$style r=$radius stepped $step m in a second", step <= 2.0)
                        if (step > 0.3) moved++
                    }
                    if (tick.isLingering) lingered++
                    prev = tick.location
                }
                assertTrue("$style r=$radius never moved", moved > 60)
                assertTrue("$style r=$radius never stopped", lingered > 60)
            }
        }
    }

    @Test
    fun homeSpendsMostOfTheTimeStill() {
        val sim = WanderSimulator(WanderZone(center, 12.0, WanderStyle.HOME), Random(7))
        val lingering = (0 until 6 * 3600).count { sim.next().isLingering }
        assertTrue("lingered ${lingering}s of 6h", lingering > 6 * 3600 * 0.7)
    }

    @Test
    fun startsWhereAsked() {
        val start = LatLng(center.latitude + 5 / 111_320.0, center.longitude)
        val sim = WanderSimulator(WanderZone(center, 30.0, WanderStyle.STORE), Random(1), start)
        val first = sim.next().location
        assertTrue(RouteCalculator.computeDistanceMeters(start, first) < 2.0)
    }
}
