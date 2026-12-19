"""The app <-> bridge wire protocol: newline-delimited JSON over one TCP stream.

The iPhone app listens on ``APP_PORT``; the bridge connects to it through usbmux (over the
USB cable, no network needed). See ``docs/bridge-protocol.md`` for the full description, and
keep ``ios/Alibi/Bridge/BridgeProtocol.swift`` in step with this file.
"""

from __future__ import annotations

import json
import math
from dataclasses import dataclass
from typing import Optional, Union

from .geo import LatLng, is_valid
from .player import MAX_WAIT_SECONDS, Route
from .wander import MAX_RADIUS_M, MIN_RADIUS_M, WanderStyle, WanderZone

PROTOCOL_VERSION = 1
APP_PORT = 47800
MAX_LINE_BYTES = 32 * 1024 * 1024  # a 10-hour route is ~1 MB; leave plenty of room


class ProtocolError(ValueError):
    pass


@dataclass(frozen=True)
class Hello:
    app: str
    version: str
    protocol: int


@dataclass(frozen=True)
class Teleport:
    target: LatLng


@dataclass(frozen=True)
class PlayRoute:
    route: Route


@dataclass(frozen=True)
class Wander:
    zone: WanderZone


@dataclass(frozen=True)
class Stop:
    pass


@dataclass(frozen=True)
class Settings:
    gps_noise: Optional[bool]


@dataclass(frozen=True)
class Ping:
    pass


Command = Union[Hello, Teleport, PlayRoute, Wander, Stop, Settings, Ping]


def _num(obj: dict, key: str) -> float:
    v = obj.get(key)
    if isinstance(v, bool) or not isinstance(v, (int, float)) or not math.isfinite(v):
        raise ProtocolError(f"'{key}' must be a number")
    return float(v)


def _latlng(obj: dict) -> LatLng:
    lat, lng = _num(obj, "lat"), _num(obj, "lng")
    if not is_valid(lat, lng):
        raise ProtocolError("coordinate out of range")
    return LatLng(lat, lng)


def parse_command(line: Union[str, bytes]) -> Command:
    try:
        obj = json.loads(line)
    except (ValueError, UnicodeDecodeError) as e:
        raise ProtocolError(f"not JSON: {e}") from e
    if not isinstance(obj, dict):
        raise ProtocolError("message must be a JSON object")
    kind = obj.get("type")

    if kind == "hello":
        return Hello(str(obj.get("app", "")), str(obj.get("version", "")), int(obj.get("protocol", 0) or 0))
    if kind == "teleport":
        return Teleport(_latlng(obj))
    if kind == "route":
        return PlayRoute(_parse_route(obj))
    if kind == "wander":
        style_name = obj.get("style")
        try:
            style = WanderStyle[style_name] if isinstance(style_name, str) else None
        except KeyError:
            style = None
        if style is None:
            raise ProtocolError("unknown wander style")
        radius = _num(obj, "radius")
        if not MIN_RADIUS_M <= radius <= MAX_RADIUS_M:
            raise ProtocolError("wander radius out of range")
        return Wander(WanderZone(_latlng(obj), radius, style))
    if kind == "stop":
        return Stop()
    if kind == "settings":
        noise = obj.get("gpsNoise")
        return Settings(noise if isinstance(noise, bool) else None)
    if kind == "ping":
        return Ping()
    raise ProtocolError(f"unknown message type {kind!r}")


def _parse_route(obj: dict) -> Route:
    flat = obj.get("points")
    if not isinstance(flat, list) or len(flat) < 2 or len(flat) % 2:
        raise ProtocolError("'points' must be a flat [lat, lng, lat, lng, ...] array")
    points: list[LatLng] = []
    for i in range(0, len(flat), 2):
        lat, lng = flat[i], flat[i + 1]
        if (
            isinstance(lat, bool)
            or isinstance(lng, bool)
            or not isinstance(lat, (int, float))
            or not isinstance(lng, (int, float))
            or not is_valid(float(lat), float(lng))
        ):
            raise ProtocolError(f"bad point at index {i // 2}")
        points.append(LatLng(float(lat), float(lng)))

    holds: dict[int, int] = {}
    raw_holds = obj.get("holds", [])
    if not isinstance(raw_holds, list):
        raise ProtocolError("'holds' must be a list of [index, seconds]")
    for h in raw_holds:
        if not (isinstance(h, list) and len(h) == 2 and all(isinstance(x, int) and not isinstance(x, bool) for x in h)):
            raise ProtocolError("'holds' must be a list of [index, seconds]")
        index, seconds = h
        if not 0 <= index < len(points) or seconds < 0:
            raise ProtocolError("hold out of range")
        holds[index] = min(seconds, MAX_WAIT_SECONDS)
    return Route(points, holds)


def encode(message: dict) -> bytes:
    return (json.dumps(message, separators=(",", ":")) + "\n").encode()


def hello_message(bridge_version: str, protocol: int = PROTOCOL_VERSION) -> dict:
    return {"type": "hello", "bridge": bridge_version, "protocol": protocol}


def device_message(info: Optional[dict], backend: str) -> dict:
    """Sent once the phone is paired and location simulation is ready."""
    return {"type": "device", "device": info, "backend": backend}


def error_message(code: str, message: str) -> dict:
    return {"type": "error", "code": code, "message": message}
