import asyncio
import random

from alibi_bridge.device import DryRunSink
from alibi_bridge.geo import LatLng, distance_m
from alibi_bridge.player import ErrorCode, Phase, Player, Route
from alibi_bridge.wander import WanderStyle, WanderZone


class RecordingSink(DryRunSink):
    def __init__(self, fail_from: int = -1, fail_count: int = 0):
        super().__init__(verbose=False)
        self.fixes: list[tuple[float, float]] = []
        self.fail_from = fail_from
        self.fail_count = fail_count
        self.calls = 0

    async def set(self, lat, lng):
        self.calls += 1
        if self.fail_from >= 0 and self.fail_from <= self.calls - 1 < self.fail_from + self.fail_count:
            raise ConnectionError("cable wiggled")
        await super().set(lat, lng)
        self.fixes.append((lat, lng))


async def run_until(player: Player, predicate, max_ticks: int = 10_000):
    for _ in range(max_ticks):
        if predicate(player.state):
            return
        await asyncio.sleep(0)
    raise AssertionError(f"condition never reached; state={player.state}")


def make_route():
    pts = [LatLng(19.4326, -99.1332 + i * 0.0001) for i in range(5)]
    return Route(pts, {0: 2, 2: 3})


def test_route_plays_every_point_and_hold_then_arrives():
    async def go():
        sink = RecordingSink()
        phases = []
        player = Player(sink, gps_noise=False, tick_seconds=0, on_state=lambda s: phases.append(s.phase))
        route = make_route()
        await player.play_route(route)
        await run_until(player, lambda s: s.phase is Phase.ARRIVED)
        # 5 points + 2 + 3 seconds of waiting, each pushed once.
        assert sink.fixes[: route.duration_seconds] == (
            [tuple(route.points[0])] * 3
            + [tuple(route.points[1])]
            + [tuple(route.points[2])] * 4
            + [tuple(route.points[3]), tuple(route.points[4])]
        )
        assert Phase.WAITING in phases
        assert player.state.location == route.points[-1]
        assert player.state.seconds_remaining == 0
        # It keeps holding the destination after arriving.
        before = len(sink.fixes)
        for _ in range(5):
            await asyncio.sleep(0)
        assert len(sink.fixes) > before
        assert sink.fixes[-1] == tuple(route.points[-1])
        await player.stop()
        assert sink.cleared
        assert player.state.phase is Phase.IDLE and not player.state.running

    asyncio.run(go())


def test_new_plan_replaces_old_one():
    async def go():
        sink = RecordingSink()
        player = Player(sink, gps_noise=False, tick_seconds=0)
        await player.play_route(make_route())
        target = LatLng(40.0, -3.0)
        await player.teleport(target)
        for _ in range(5):
            await asyncio.sleep(0)
        assert player.state.phase is Phase.PINNED
        assert sink.fixes[-1] == tuple(target)
        await player.stop()

    asyncio.run(go())


def test_device_hiccup_is_reported_and_recovers_without_losing_the_route():
    async def go():
        sink = RecordingSink(fail_from=2, fail_count=3)
        errors = []
        player = Player(sink, gps_noise=False, tick_seconds=0, on_state=lambda s: errors.append(s.error))
        await player.play_route(make_route())
        await run_until(player, lambda s: s.phase is Phase.ARRIVED)
        assert ErrorCode.DEVICE_LOST in errors
        assert player.state.error is None
        await player.stop()

    asyncio.run(go())


def test_noise_stays_within_a_couple_of_metres_outdoors():
    async def go():
        sink = RecordingSink()
        player = Player(sink, gps_noise=True, tick_seconds=0, rng=random.Random(1))
        target = LatLng(19.4326, -99.1332)
        await player.teleport(target)
        await run_until(player, lambda s: len(sink.fixes) >= 200)
        await player.stop()
        worst = max(distance_m(target, LatLng(*f)) for f in sink.fixes)
        assert 0 < worst < 1.5

    asyncio.run(go())


def test_wander_continues_from_current_spot_inside_new_zone():
    async def go():
        sink = RecordingSink()
        player = Player(sink, gps_noise=False, tick_seconds=0, rng=random.Random(3))
        here = LatLng(19.4326, -99.1332)
        await player.teleport(here)
        await asyncio.sleep(0)
        zone = WanderZone(LatLng(19.43265, -99.1332), 30, WanderStyle.OUTDOORS)
        await player.wander(zone)
        assert player.state.phase is Phase.WANDERING
        assert player.state.location == here
        await player.stop()

    asyncio.run(go())
