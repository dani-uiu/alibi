import json
import random
from pathlib import Path

import pytest

from alibi_bridge.cli import load_route, resample
from alibi_bridge.geo import LatLng, distance_m
from alibi_bridge.player import Route
from alibi_bridge.protocol import PlayRoute, ProtocolError, Teleport, Wander, parse_command
from alibi_bridge.wander import WanderSimulator, WanderStyle, WanderZone

EXAMPLES = Path(__file__).resolve().parent.parent / "examples"


def test_parses_teleport_and_route():
    t = parse_command('{"type":"teleport","lat":19.43,"lng":-99.13}')
    assert t == Teleport(LatLng(19.43, -99.13))
    r = parse_command(json.dumps({"type": "route", "points": [1, 2, 1.0001, 2, 1.0002, 2], "holds": [[1, 30]]}))
    assert isinstance(r, PlayRoute)
    assert len(r.route.points) == 3
    assert r.route.holds == {1: 30}
    assert r.route.duration_seconds == 33


@pytest.mark.parametrize(
    "msg",
    [
        "not json",
        "[]",
        '{"type":"warp"}',
        '{"type":"teleport","lat":91,"lng":0}',
        '{"type":"teleport","lat":true,"lng":0}',
        '{"type":"route","points":[1,2,3]}',
        '{"type":"route","points":[1,2,3,4],"holds":[[5,1]]}',
        '{"type":"wander","lat":1,"lng":2,"radius":1000,"style":"HOME"}',
        '{"type":"wander","lat":1,"lng":2,"radius":20,"style":"BEACH"}',
    ],
)
def test_rejects_bad_messages(msg):
    with pytest.raises(ProtocolError):
        parse_command(msg)


def test_parses_wander():
    w = parse_command('{"type":"wander","lat":1,"lng":2,"radius":20,"style":"STORE"}')
    assert isinstance(w, Wander)
    assert w.zone.style is WanderStyle.STORE


@pytest.mark.parametrize("style", list(WanderStyle))
def test_wander_stays_inside_the_zone_at_walking_speeds(style):
    zone = WanderZone(LatLng(19.4326, -99.1332), style.default_radius_m, style)
    sim = WanderSimulator(zone, rng=random.Random(7))
    lingered = 0
    for _ in range(4 * 3600):
        tick = sim.next()
        assert distance_m(zone.center, tick.location) <= zone.radius_m
        assert tick.speed_mps < 2.5
        lingered += tick.is_lingering
    assert lingered > 0


def test_resample_spaces_points_by_speed_and_keeps_waits():
    route = Route([LatLng(0, 0), LatLng(0, 0.001), LatLng(0, 0.002)], {1: 10})
    out = resample(route, 3.6)  # 1 m/s
    gaps = [distance_m(a, b) for a, b in zip(out.points, out.points[1:])]
    assert all(g <= 1.0001 for g in gaps)
    assert out.points[-1] == route.points[-1]
    (hold_index, seconds), = out.holds.items()
    assert seconds == 10 and out.points[hold_index] == route.points[1]
    assert abs(len(out.points) - 224) <= 2  # ~222 m at 1 m/s


def test_example_route_loads():
    route = load_route(EXAMPLES / "zocalo-walk.json", resample_kmh=5)
    assert len(route.points) > 100
    assert sum(route.holds.values()) == 20
