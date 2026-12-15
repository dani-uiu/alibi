package com.alibi.spoofer

import com.alibi.spoofer.util.LatLng
import com.alibi.spoofer.util.MotionSimulator
import com.alibi.spoofer.util.NodeKind
import com.alibi.spoofer.util.RouteCalculator
import com.alibi.spoofer.util.RouteNode
import com.alibi.spoofer.util.RoutePolyline
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Random

class MotionSimulatorTest {

    private fun speeds(track: List<LatLng>) =
        track.zipWithNext().map { (p, q) -> RouteCalculator.computeDistanceMeters(p, q) }

    /** 600 m east, then a 90° corner, then 600 m north. */
    private val corner = LatLng(40.0, -3.0)
    private val lShape = listOf(
        LatLng(40.0, -3.0 - 600 / 85_200.0),
        corner,
        LatLng(40.0 + 600 / 111_320.0, -3.0)
    )

    @Test
    fun carAccelerationAndBrakingStayPhysical() {
        repeat(10) { seed ->
            val track = MotionSimulator.drive(RoutePolyline(lShape, listOf(15.0, 15.0)), Random(seed.toLong()))
            val v = speeds(track).dropLast(1) // last step snaps onto the destination
            val maxChange = v.zipWithNext().maxOf { (a, b) -> kotlin.math.abs(b - a) }
            assertTrue("seed $seed: Δv $maxChange m/s²", maxChange <= 3.5)
            assertTrue("starts from rest", v.first() < 3.0)
        }
    }

    @Test
    fun carSlowsDownForASharpCorner() {
        repeat(10) { seed ->
            val track = MotionSimulator.drive(RoutePolyline(lShape, listOf(15.0, 15.0)), Random(seed.toLong()))
            val v = speeds(track)
            val nearCorner = track.indices.filter { RouteCalculator.computeDistanceMeters(track[it], corner) < 8 }
            val cornerSpeed = nearCorner.mapNotNull { v.getOrNull(it) }.minOrNull() ?: 0.0
            assertTrue("seed $seed: corner at $cornerSpeed m/s", cornerSpeed < 7.0)
            assertTrue("reaches road speed on the straight", v.max() > 13.0)
        }
    }

    @Test
    fun carOftenStopsAtAnEndOfRoadJunction() {
        val nodes = listOf(RouteNode(corner, NodeKind.END_OF_ROAD, 3))
        val stopped = (0 until 20).count { seed ->
            val track = MotionSimulator.drive(RoutePolyline(lShape, listOf(12.0, 12.0), nodes = nodes), Random(seed.toLong()))
            val v = speeds(track)
            track.indices.any { i -> v.getOrNull(i)?.let { it < 0.01 } == true &&
                RouteCalculator.computeDistanceMeters(track[i], corner) < 3 }
        }
        assertTrue("stopped in $stopped of 20 runs", stopped >= 12)
    }

    @Test
    fun walkingPaceIsHuman() {
        val straight = listOf(LatLng(40.0, -3.0), LatLng(40.0, -3.0 + 1500 / 85_200.0))
        repeat(10) { seed ->
            val track = MotionSimulator.walk(RoutePolyline(straight), Random(seed.toLong()))
            val v = speeds(track).dropLast(1)
            val moving = v.filter { it > 0.3 }
            assertTrue("seed $seed: max ${v.max()}", v.max() < 2.6)
            assertTrue("seed $seed: avg ${moving.average()}", moving.average() in 1.0..1.7)
            assertEquals(straight.last().latitude, track.last().latitude, 1e-9)
        }
    }

    @Test
    fun smartLineCruisesAtTheChosenSpeed() {
        val a = LatLng(40.0, -3.0)
        val b = LatLng(40.0, -2.95)
        val track = MotionSimulator.line(listOf(a, b), 36.0, Random(1))
        val cruise = speeds(track).drop(15).dropLast(15)
        assertTrue(cruise.average() in 9.3..10.7)
        assertEquals(b.longitude, track.last().longitude, 1e-9)
    }

    @Test
    fun rollingThroughAStopKeepsSomeSpeed() {
        val a = LatLng(40.0, -3.0)
        val b = LatLng(40.0, -2.99)
        val track = MotionSimulator.line(listOf(a, b), 50.0, Random(3), startSpeedMps = 0.0, endSpeedMps = 5.0)
        val last = speeds(track).dropLast(1).last()
        assertTrue("arrives at $last m/s", last in 3.0..8.0)
    }

    @Test
    fun parsesJunctionsFromOsrmSteps() {
        val json = """
            {"legs":[{"steps":[
              {"maneuver":{"type":"depart","location":[-3.0,40.0]},
               "intersections":[{"location":[-3.0,40.0],"bearings":[90]},
                                {"location":[-2.999,40.0],"bearings":[0,90,180,270]}]},
              {"maneuver":{"type":"turn","modifier":"left","location":[-2.998,40.0]},
               "intersections":[{"location":[-2.998,40.0],"bearings":[0,90,270]}]},
              {"maneuver":{"type":"roundabout","location":[-2.998,40.001]},
               "intersections":[{"location":[-2.998,40.001],"bearings":[0,180]},
                                {"location":[-2.998,40.0012],"bearings":[0,90,180]}]},
              {"maneuver":{"type":"arrive","location":[-2.997,40.002]},
               "intersections":[{"location":[-2.997,40.002],"bearings":[180]}]}
            ]}]}
        """.trimIndent()
        val nodes = RouteCalculator.parseNodes(JSONObject(json))
        assertEquals(listOf(NodeKind.CROSSING, NodeKind.TURN, NodeKind.ROUNDABOUT), nodes.map { it.kind })
        assertEquals(4, nodes[0].branches)
    }
}
