package com.alibi.spoofer

import com.alibi.spoofer.util.LatLng
import com.alibi.spoofer.util.RouteMode
import com.alibi.spoofer.util.Waypoint
import com.alibi.spoofer.util.reversedRoute
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Test

class WaypointTest {

    private val a = Waypoint(location = LatLng(1.0, 1.0), label = "A", modeToNext = RouteMode.CAR_RIDE, speedKmHToNext = 60.0, waitTimeSeconds = 30)
    private val b = Waypoint(location = LatLng(2.0, 2.0), label = "B", modeToNext = RouteMode.WALKING, speedKmHToNext = 5.0, isSmartDrive = true)
    private val c = Waypoint(location = LatLng(3.0, 3.0), label = "C")

    @Test
    fun reversingSwapsStopsAndKeepsEachLegsSettings() {
        val reversed = listOf(a, b, c).reversedRoute()
        assertEquals(listOf("C", "B", "A"), reversed.map { it.label })
        // C→B was B→C (walking), B→A was A→B (car at 60).
        assertEquals(RouteMode.WALKING, reversed[0].modeToNext)
        assertEquals(5.0, reversed[0].speedKmHToNext, 0.0)
        assertEquals(true, reversed[0].isSmartDrive)
        assertEquals(RouteMode.CAR_RIDE, reversed[1].modeToNext)
        assertEquals(60.0, reversed[1].speedKmHToNext, 0.0)
        assertEquals(false, reversed[1].isSmartDrive)
        // Waits stay with their stop.
        assertEquals(30, reversed[2].waitTimeSeconds)
    }

    @Test
    fun reversingTwiceGivesTheSameLegs() {
        val route = listOf(a, b, c)
        val twice = route.reversedRoute().reversedRoute()
        assertEquals(route.dropLast(1), twice.dropLast(1))
        assertEquals(route.last().location, twice.last().location)
    }

    @Test
    fun singleStopIsUnchanged() {
        val one = listOf(a)
        assertSame(one, one.reversedRoute())
    }
}
