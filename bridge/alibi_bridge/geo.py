"""Small geodesy helpers, matching the Android app's RouteCalculator so both sides agree."""

from __future__ import annotations

import math
from typing import NamedTuple

EARTH_RADIUS_M = 6_371_000.0
METERS_PER_DEGREE = 111_320.0


class LatLng(NamedTuple):
    lat: float
    lng: float


def is_valid(lat: float, lng: float) -> bool:
    return math.isfinite(lat) and math.isfinite(lng) and -90.0 <= lat <= 90.0 and -180.0 <= lng <= 180.0


def distance_m(a: LatLng, b: LatLng) -> float:
    """Haversine distance in metres."""
    d_lat = math.radians(b.lat - a.lat)
    d_lng = math.radians(b.lng - a.lng)
    h = math.sin(d_lat / 2) ** 2 + math.cos(math.radians(a.lat)) * math.cos(math.radians(b.lat)) * math.sin(d_lng / 2) ** 2
    return EARTH_RADIUS_M * 2 * math.atan2(math.sqrt(h), math.sqrt(1 - h))


def bearing_deg(a: LatLng, b: LatLng) -> float:
    """Initial compass bearing from a to b, 0..360."""
    lat1, lat2 = math.radians(a.lat), math.radians(b.lat)
    d_lng = math.radians(b.lng - a.lng)
    y = math.sin(d_lng) * math.cos(lat2)
    x = math.cos(lat1) * math.sin(lat2) - math.sin(lat1) * math.cos(lat2) * math.cos(d_lng)
    return (math.degrees(math.atan2(y, x)) + 360.0) % 360.0


def offset_m(p: LatLng, east_m: float, north_m: float) -> LatLng:
    """Point shifted by a few metres east/north (flat-earth approximation, fine for < 1 km)."""
    lat = p.lat + north_m / METERS_PER_DEGREE
    cos_lat = max(math.cos(math.radians(lat)), 1e-6)
    return LatLng(lat, p.lng + east_m / (METERS_PER_DEGREE * cos_lat))
