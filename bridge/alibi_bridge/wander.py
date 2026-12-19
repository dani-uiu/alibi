"""Endless, believable movement inside a circle, one tick per second.

A port of the Android app's ``WanderSimulator.kt``. Keep the two in step: same styles,
same planning rules, same constants. It runs on the bridge (not in the phone app)
because iOS suspends apps in the background, while the bridge keeps going.
"""

from __future__ import annotations

import enum
import math
import random as _random
from collections import deque
from dataclasses import dataclass
from typing import Optional, Union

from .geo import LatLng


class WanderStyle(enum.Enum):
    # value = (default radius in metres, indoor)
    HOME = (12, True)
    """Room to room: long stays, short slow walks, a few rooms revisited."""
    STORE = (35, True)
    """Up and down aisles, stopping at shelves, now and then a longer stop."""
    OUTDOORS = (120, False)
    """A relaxed stroll with the odd sit-down, like a park or a plaza."""

    @property
    def default_radius_m(self) -> int:
        return self.value[0]

    @property
    def indoor(self) -> bool:
        return self.value[1]


MIN_RADIUS_M = 5
MAX_RADIUS_M = 500


@dataclass(frozen=True)
class WanderZone:
    center: LatLng
    radius_m: float
    style: WanderStyle


@dataclass(frozen=True)
class Tick:
    location: LatLng
    speed_mps: float
    bearing: Optional[float]  # None while standing still
    is_lingering: bool


class _P:
    __slots__ = ("x", "y")

    def __init__(self, x: float, y: float) -> None:
        self.x = x
        self.y = y

    def __add__(self, o: "_P") -> "_P":
        return _P(self.x + o.x, self.y + o.y)

    def __sub__(self, o: "_P") -> "_P":
        return _P(self.x - o.x, self.y - o.y)

    def __mul__(self, f: float) -> "_P":
        return _P(self.x * f, self.y * f)

    @property
    def length(self) -> float:
        return math.hypot(self.x, self.y)


@dataclass
class _Walk:
    target: _P
    speed: float


@dataclass
class _Linger:
    anchor: _P
    seconds: int
    fidget_m: float


_Action = Union[_Walk, _Linger]


class WanderSimulator:
    def __init__(self, zone: WanderZone, rng: Optional[_random.Random] = None, start: Optional[LatLng] = None) -> None:
        self.zone = zone
        self.rng = rng or _random.Random()
        self.radius = min(max(zone.radius_m, MIN_RADIUS_M), MAX_RADIUS_M)
        self.cos_lat = max(math.cos(math.radians(zone.center.lat)), 1e-6)
        self.queue: deque[_Action] = deque()
        self.pos = self._clamp(self._to_local(start)) if start else _P(0.0, 0.0)
        self.speed = 0.0
        self.fidget_target: Optional[_P] = None

        self._rooms: Optional[list[tuple[_P, float]]] = None
        self.current_room = -1

        self.aisle_angle = self.rng.random() * math.pi
        self.aisle_spacing = 3.0 + self.rng.random() * 1.5
        self.aisle_cursor = 0

        self.stroll_heading = self.rng.random() * 2 * math.pi

    def next(self) -> Tick:
        if not self.queue:
            self._plan()
        action = self.queue[0]
        if isinstance(action, _Walk):
            return self._walk_tick(action)
        return self._linger_tick(action)

    # ------------------------------------------------------------------ ticks

    def _walk_tick(self, a: _Walk) -> Tick:
        to_target = a.target - self.pos
        dist = to_target.length
        desired = a.speed * (1.0 + self.rng.gauss(0.0, 1.0) * 0.06)
        brake = math.sqrt(2 * 0.6 * dist)
        self.speed = min(min(self.speed + 0.5, desired), max(brake, 0.2))
        prev = self.pos
        if dist <= self.speed or dist < 0.15:
            self.pos = a.target
            self.queue.popleft()
            if self.queue and isinstance(self.queue[0], _Linger):
                self.speed = 0.0
        else:
            self.pos = self._clamp(self.pos + to_target * (self.speed / dist))
        moved = (self.pos - prev).length
        return self._tick(moved, self._bearing(prev, self.pos) if moved > 0.05 else None, lingering=False)

    def _linger_tick(self, a: _Linger) -> Tick:
        prev = self.pos
        target = self.fidget_target
        if target is not None:
            d = (target - self.pos).length
            if d <= 0.45:
                self.pos = target
                self.fidget_target = None
            else:
                self.pos = self.pos + (target - self.pos) * (0.45 / d)
        elif a.fidget_m > 0 and self.rng.random() < 1.0 / 25.0:
            self.fidget_target = self._clamp(a.anchor + self._random_vector(a.fidget_m))
        a.seconds -= 1
        if a.seconds <= 0 and self.fidget_target is None:
            self.queue.popleft()
        self.speed = 0.0
        moved = (self.pos - prev).length
        return self._tick(moved, self._bearing(prev, self.pos) if moved > 0.05 else None, lingering=True)

    def _tick(self, speed_mps: float, bearing: Optional[float], lingering: bool) -> Tick:
        return Tick(self._to_latlng(self.pos), speed_mps, bearing, lingering)

    # ------------------------------------------------------------------ planning

    def _plan(self) -> None:
        if self.zone.style is WanderStyle.HOME:
            self._plan_home()
        elif self.zone.style is WanderStyle.STORE:
            self._plan_store()
        else:
            self._plan_outdoors()
        if not self.queue:
            self.queue.append(_Linger(self.pos, 10, 0.5))

    @property
    def rooms(self) -> list[tuple[_P, float]]:
        if self._rooms is None:
            count = min(max(3 + int(self.radius / 6), 3), 7)
            min_gap = min(3.0, self.radius * 0.5)
            out: list[tuple[_P, float]] = []
            tries = 0
            while len(out) < count and tries < 500:
                tries += 1
                p = self._random_point_in(self.radius * 0.85)
                if all((r[0] - p).length >= min_gap for r in out):
                    out.append((p, 0.3 + self.rng.random() * 1.7))
            self._rooms = out
        return self._rooms

    def _plan_home(self) -> None:
        options = [i for i in range(len(self.rooms)) if i != self.current_room]
        if not options:
            self.queue.append(_Linger(self.pos, self._log_normal_seconds(90.0, 20, 900), 1.0))
            return
        total_weight = sum(self.rooms[i][1] for i in options)
        r = self.rng.random() * total_weight
        pick = options[-1]
        for i in options:
            r -= self.rooms[i][1]
            if r <= 0:
                pick = i
                break
        self.current_room = pick
        target, weight = self.rooms[pick]
        speed = 0.7 + self.rng.random() * 0.4
        mid = (self.pos + target) * 0.5
        bend = self._random_vector(min(1.5, (target - self.pos).length * 0.25))
        self.queue.append(_Walk(self._clamp(mid + bend), speed))
        self.queue.append(_Walk(target, speed))
        self.queue.append(_Linger(target, self._log_normal_seconds(120.0 * weight, 20, 1200), min(2.0, self.radius * 0.15)))

    def _plan_store(self) -> None:
        along = _P(math.cos(self.aisle_angle), math.sin(self.aisle_angle))
        across = _P(-along.y, along.x)
        max_aisle = max(0, int(self.radius * 0.8 / self.aisle_spacing))
        if max_aisle == 0:
            self.aisle_cursor = 0
        elif self.rng.random() < 0.15:
            self.aisle_cursor = self.rng.randrange(2 * max_aisle + 1) - max_aisle
        else:
            step = 1 if self.rng.random() < 0.8 else -1
            n = self.aisle_cursor + step
            if n > max_aisle or n < -max_aisle:
                n = -max_aisle + self.rng.randrange(2)
            self.aisle_cursor = n
        offset = self.aisle_cursor * self.aisle_spacing
        half_len = math.sqrt(max(self.radius * self.radius * 0.81 - offset * offset, 4.0))
        end_a = across * offset + along * half_len
        end_b = across * offset - along * half_len
        if (end_a - self.pos).length < (end_b - self.pos).length:
            entry, exit_ = end_a, end_b
        else:
            entry, exit_ = end_b, end_a
        speed = 0.8 + self.rng.random() * 0.35

        across_now = self.pos.x * across.x + self.pos.y * across.y
        entry_along = entry.x * along.x + entry.y * along.y
        self.queue.append(_Walk(self._clamp(across * across_now + along * entry_along), speed))
        self.queue.append(_Walk(self._clamp(entry), speed))

        t = 0.0
        length = (exit_ - entry).length
        while t < length:
            t += 2.0 + self.rng.random() * 6.0
            if t >= length:
                break
            p = entry + (exit_ - entry) * (t / length)
            self.queue.append(_Walk(self._clamp(p), speed))
            if self.rng.random() < 0.6:
                self.queue.append(_Linger(self._clamp(p), 3 + self.rng.randrange(35), 0.6))
        self.queue.append(_Walk(self._clamp(exit_), speed))
        if self.rng.random() < 0.12:
            self.queue.append(_Linger(self._clamp(exit_), 60 + self.rng.randrange(180), 0.8))

    def _plan_outdoors(self) -> None:
        self.stroll_heading += self.rng.gauss(0.0, 1.0) * 0.6
        dist_from_center = self.pos.length
        if dist_from_center > self.radius * 0.6:
            home = math.atan2(-self.pos.x, -self.pos.y)
            diff = _normalize_angle(home - self.stroll_heading)
            self.stroll_heading += diff * (0.5 + 0.5 * (dist_from_center / self.radius))
        leg = min(self.radius * 0.6, 8.0 + self.rng.random() * 25.0)
        target = self._clamp(self.pos + _P(math.sin(self.stroll_heading), math.cos(self.stroll_heading)) * leg)
        self.queue.append(_Walk(target, 1.05 + self.rng.random() * 0.35))
        r = self.rng.random()
        if r < 0.08:
            self.queue.append(_Linger(target, self._log_normal_seconds(90.0, 30, 600), 1.0))  # a bench
        elif r < 0.30:
            self.queue.append(_Linger(target, 3 + self.rng.randrange(20), 0.5))  # a look around

    # ------------------------------------------------------------------ geometry

    def _clamp(self, p: _P) -> _P:
        limit = self.radius * 0.95
        length = p.length
        return p if length <= limit else p * (limit / length)

    def _random_point_in(self, r: float) -> _P:
        a = self.rng.random() * 2 * math.pi
        d = r * math.sqrt(self.rng.random())
        return _P(d * math.sin(a), d * math.cos(a))

    def _random_vector(self, max_len: float) -> _P:
        a = self.rng.random() * 2 * math.pi
        d = max_len * self.rng.random()
        return _P(d * math.sin(a), d * math.cos(a))

    def _log_normal_seconds(self, median: float, lo: int, hi: int) -> int:
        return min(max(int(median * math.exp(self.rng.gauss(0.0, 1.0) * 0.8)), lo), hi)

    @staticmethod
    def _bearing(a: _P, b: _P) -> float:
        return (math.degrees(math.atan2(b.x - a.x, b.y - a.y)) + 360.0) % 360.0

    def _to_local(self, p: LatLng) -> _P:
        return _P(
            (p.lng - self.zone.center.lng) * 111_320.0 * self.cos_lat,
            (p.lat - self.zone.center.lat) * 111_320.0,
        )

    def _to_latlng(self, p: _P) -> LatLng:
        return LatLng(
            self.zone.center.lat + p.y / 111_320.0,
            self.zone.center.lng + p.x / (111_320.0 * self.cos_lat),
        )


def _normalize_angle(a: float) -> float:
    while a > math.pi:
        a -= 2 * math.pi
    while a < -math.pi:
        a += 2 * math.pi
    return a
