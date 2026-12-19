"""Plays a location plan (fixed point, route or wander zone) into a location sink, once per second.

This is the bridge's equivalent of the Android ``LocationSpooferService``: same phases, same
route semantics (one point per second, waits as holds at a point index, hold the destination
after arriving), same GPS noise model. It knows nothing about iPhones; the device side is a
``LocationSink`` (see ``device.py``), which makes it easy to test.
"""

from __future__ import annotations

import asyncio
import enum
import logging
import math
import random as _random
from dataclasses import dataclass, field, replace
from typing import Callable, Optional, Protocol

from .geo import LatLng, bearing_deg, distance_m, offset_m
from .wander import WanderSimulator, WanderZone

log = logging.getLogger(__name__)

MAX_WAIT_SECONDS = 24 * 60 * 60


class Phase(str, enum.Enum):
    IDLE = "IDLE"
    PINNED = "PINNED"
    MOVING = "MOVING"
    WAITING = "WAITING"
    ARRIVED = "ARRIVED"
    WANDERING = "WANDERING"


class ErrorCode(str, enum.Enum):
    """Shared with the app; keep in step with ``BridgeError`` on iOS."""

    DEVICE_NOT_FOUND = "DEVICE_NOT_FOUND"
    NOT_PAIRED = "NOT_PAIRED"
    DEVELOPER_MODE_OFF = "DEVELOPER_MODE_OFF"
    DDI_MOUNT_FAILED = "DDI_MOUNT_FAILED"
    TUNNEL_FAILED = "TUNNEL_FAILED"
    DEVICE_LOST = "DEVICE_LOST"
    BAD_REQUEST = "BAD_REQUEST"


class LocationSink(Protocol):
    async def set(self, lat: float, lng: float) -> None: ...

    async def clear(self) -> None: ...


@dataclass(frozen=True)
class Route:
    points: list[LatLng]
    holds: dict[int, int] = field(default_factory=dict)

    @property
    def duration_seconds(self) -> int:
        return len(self.points) + sum(self.holds.values())


@dataclass(frozen=True)
class State:
    running: bool = False
    phase: Phase = Phase.IDLE
    location: Optional[LatLng] = None
    index: int = 0
    total: int = 0
    seconds_remaining: int = 0
    wait_seconds_remaining: int = 0
    speed_kmh: float = 0.0
    elapsed_seconds: int = 0
    lingering: bool = False
    wander: Optional[WanderZone] = None
    error: Optional[ErrorCode] = None

    def to_json(self) -> dict:
        out: dict = {
            "type": "state",
            "running": self.running,
            "phase": self.phase.value,
            "index": self.index,
            "total": self.total,
            "secondsRemaining": self.seconds_remaining,
            "waitSecondsRemaining": self.wait_seconds_remaining,
            "speedKmH": round(self.speed_kmh, 2),
            "elapsedSeconds": self.elapsed_seconds,
            "lingering": self.lingering,
            "error": self.error.value if self.error else None,
        }
        if self.location is not None:
            out["lat"] = self.location.lat
            out["lng"] = self.location.lng
        if self.wander is not None:
            out["wander"] = {
                "lat": self.wander.center.lat,
                "lng": self.wander.center.lng,
                "radius": self.wander.radius_m,
                "style": self.wander.style.name,
            }
        return out


class GpsNoise:
    """Position noise like the Android service's: small jitter outdoors, slow multi-metre drift indoors.

    iOS location simulation only takes a coordinate (no accuracy, speed or course), so only the
    position part of the Android model applies.
    """

    def __init__(self, rng: _random.Random) -> None:
        self.rng = rng
        self.indoor = False
        self.drift_east = 0.0
        self.drift_north = 0.0

    def reset(self, indoor: bool) -> None:
        self.indoor = indoor
        self.drift_east = 0.0
        self.drift_north = 0.0

    def apply(self, p: LatLng) -> LatLng:
        if self.indoor:
            step = 2.0 * math.sqrt(2.0 / 30.0)
            self.drift_east += -self.drift_east / 30.0 + step * self.rng.gauss(0.0, 1.0)
            self.drift_north += -self.drift_north / 30.0 + step * self.rng.gauss(0.0, 1.0)
            east = self.drift_east + self.rng.gauss(0.0, 1.0) * 0.4
            north = self.drift_north + self.rng.gauss(0.0, 1.0) * 0.4
        else:
            east = (self.rng.random() - 0.5) * 1.3
            north = (self.rng.random() - 0.5) * 1.3
        return offset_m(p, east, north)


StateListener = Callable[[State], None]


class Player:
    def __init__(
        self,
        sink: LocationSink,
        *,
        gps_noise: bool = True,
        tick_seconds: float = 1.0,
        rng: Optional[_random.Random] = None,
        on_state: Optional[StateListener] = None,
    ) -> None:
        self.sink = sink
        self.gps_noise = gps_noise
        self.tick_seconds = tick_seconds
        self.rng = rng or _random.Random()
        self.noise = GpsNoise(self.rng)
        self._listeners: list[StateListener] = [on_state] if on_state else []
        self._state = State()
        self._task: Optional[asyncio.Task[None]] = None
        self._sink_failing = False

    # ------------------------------------------------------------------ public API

    @property
    def state(self) -> State:
        return self._state

    def add_listener(self, listener: StateListener) -> None:
        self._listeners.append(listener)

    def remove_listener(self, listener: StateListener) -> None:
        if listener in self._listeners:
            self._listeners.remove(listener)

    async def teleport(self, target: LatLng) -> None:
        await self._cancel()
        self.noise.reset(indoor=False)
        self._set_state(State(running=True, phase=Phase.PINNED, location=target))
        self._task = asyncio.create_task(self._run_pinned(target), name="alibi-pinned")

    async def play_route(self, route: Route) -> None:
        if not route.points:
            raise ValueError("route has no points")
        await self._cancel()
        self.noise.reset(indoor=False)
        self._set_state(
            State(
                running=True,
                phase=Phase.MOVING,
                location=route.points[0],
                total=len(route.points),
                seconds_remaining=route.duration_seconds,
            )
        )
        self._task = asyncio.create_task(self._run_route(route), name="alibi-route")

    async def wander(self, zone: WanderZone) -> None:
        # Carry on from where we are if that's inside the new zone.
        here = self._state.location if self._state.running else None
        if here is not None and distance_m(here, zone.center) >= zone.radius_m:
            here = None
        await self._cancel()
        self.noise.reset(indoor=zone.style.indoor)
        self._set_state(
            State(running=True, phase=Phase.WANDERING, location=here or zone.center, wander=zone)
        )
        sim = WanderSimulator(zone, rng=self.rng, start=here)
        self._task = asyncio.create_task(self._run_wander(sim), name="alibi-wander")

    async def stop(self) -> None:
        await self._cancel()
        try:
            await self.sink.clear()
        except Exception as e:  # the device may already be gone
            log.warning("could not clear simulated location: %s", e)
        self._set_state(State())

    async def wait(self) -> None:
        """Wait for the current plan's task (mostly for tests and the CLI)."""
        if self._task is not None:
            await self._task

    # ------------------------------------------------------------------ loops

    async def _run_pinned(self, target: LatLng) -> None:
        while True:
            await self._push(target)
            await self._sleep()

    async def _run_route(self, route: Route) -> None:
        points = route.points
        remaining = route.duration_seconds
        for index, current in enumerate(points):
            nxt = points[index + 1] if index + 1 < len(points) else None
            # Points are one second apart, so metres to the next point = m/s.
            speed_mps = distance_m(current, nxt) if nxt is not None else 0.0
            await self._push(current)
            remaining = max(remaining - 1, 0)
            self._update(
                phase=Phase.MOVING,
                location=current,
                index=index,
                seconds_remaining=remaining,
                wait_seconds_remaining=0,
                speed_kmh=speed_mps * 3.6,
            )
            await self._sleep()

            hold = min(route.holds.get(index, 0), MAX_WAIT_SECONDS)
            for left in range(hold, 0, -1):
                await self._push(current)
                remaining = max(remaining - 1, 0)
                self._update(
                    phase=Phase.WAITING,
                    seconds_remaining=remaining,
                    wait_seconds_remaining=left,
                    speed_kmh=0.0,
                )
                await self._sleep()

        destination = points[-1]
        self._update(
            phase=Phase.ARRIVED,
            location=destination,
            index=len(points) - 1,
            seconds_remaining=0,
            wait_seconds_remaining=0,
            speed_kmh=0.0,
        )
        while True:
            await self._push(destination)
            await self._sleep()

    async def _run_wander(self, sim: WanderSimulator) -> None:
        elapsed = 0
        while True:
            tick = sim.next()
            await self._push(tick.location)
            self._update(
                location=tick.location,
                speed_kmh=tick.speed_mps * 3.6,
                lingering=tick.is_lingering,
                elapsed_seconds=elapsed,
            )
            elapsed += 1
            await self._sleep()

    # ------------------------------------------------------------------ plumbing

    async def _push(self, p: LatLng) -> None:
        fix = self.noise.apply(p) if self.gps_noise else p
        try:
            await self.sink.set(fix.lat, fix.lng)
        except asyncio.CancelledError:
            raise
        except Exception as e:
            # Keep the plan going (a wiggled cable shouldn't lose a 2-hour route); the sink
            # reconnects on its own and the next tick tries again.
            if not self._sink_failing:
                log.warning("pushing location failed: %s", e)
            self._sink_failing = True
            if self._state.error is None:
                self._update(error=ErrorCode.DEVICE_LOST)
            return
        if self._sink_failing:
            log.info("location pushes working again")
            self._sink_failing = False
            if self._state.error is ErrorCode.DEVICE_LOST:
                self._update(error=None)

    async def _sleep(self) -> None:
        await asyncio.sleep(self.tick_seconds)

    async def _cancel(self) -> None:
        task, self._task = self._task, None
        if task is not None and not task.done():
            task.cancel()
            try:
                await task
            except asyncio.CancelledError:
                pass
        self._sink_failing = False

    def _update(self, **changes) -> None:
        self._set_state(replace(self._state, **changes))

    def _set_state(self, state: State) -> None:
        self._state = state
        for listener in list(self._listeners):
            try:
                listener(state)
            except Exception:
                log.exception("state listener failed")

