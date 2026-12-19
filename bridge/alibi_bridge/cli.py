"""Command line for the Alibi bridge.

    alibi-bridge serve                 wait for the iPhone app and do what it asks (the normal mode)
    alibi-bridge check                 pair, check Developer Mode, mount the disk image, report
    alibi-bridge teleport LAT LNG      hold a fixed location until Ctrl+C
    alibi-bridge play ROUTE.json       play a route file
    alibi-bridge wander LAT LNG        wander around a point
    alibi-bridge clear                 stop simulating; the phone goes back to real GPS
    alibi-bridge devices               list iPhones visible over USB

Add ``--dry-run`` to any command to log coordinates instead of talking to a phone.
"""

from __future__ import annotations

import argparse
import asyncio
import json
import logging
import sys
from pathlib import Path
from typing import Optional

from . import __version__
from .device import DeviceError, DryRunSink, IPhoneSink
from .geo import LatLng, distance_m, is_valid
from .player import Player, Route, State
from .protocol import APP_PORT, PlayRoute, ProtocolError, parse_command
from .wander import MAX_RADIUS_M, MIN_RADIUS_M, WanderStyle, WanderZone

log = logging.getLogger("alibi_bridge")


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(prog="alibi-bridge", description="Simulated location for a USB-connected iPhone.")
    p.add_argument("--version", action="version", version=f"alibi-bridge {__version__}")
    p.add_argument("-v", "--verbose", action="store_true", help="debug logging")
    p.add_argument("--udid", help="target this iPhone when several are connected")
    p.add_argument("--dry-run", action="store_true", help="log coordinates instead of sending them to a phone")
    p.add_argument("--tunneld", action="store_true", help="use a running `pymobiledevice3 remote tunneld` (iOS 17.0-17.3)")
    p.add_argument("--no-noise", action="store_true", help="send exact coordinates (no GPS-like jitter)")
    sub = p.add_subparsers(dest="command", required=True)

    s = sub.add_parser("serve", help="wait for the Alibi iPhone app and follow its commands")
    s.add_argument("--app-host", help="connect to the app over TCP at this host instead of USB (e.g. 127.0.0.1 for the iOS Simulator)")
    s.add_argument("--port", type=int, default=APP_PORT)

    sub.add_parser("check", help="pair with the phone and get it ready, then report")
    sub.add_parser("devices", help="list iPhones visible over USB")
    sub.add_parser("clear", help="stop simulating the location")

    t = sub.add_parser("teleport", help="hold a fixed location until Ctrl+C")
    t.add_argument("lat", type=float)
    t.add_argument("lng", type=float)

    pl = sub.add_parser("play", help="play a route file (JSON, see examples/)")
    pl.add_argument("file", type=Path)
    pl.add_argument("--speed", type=float, metavar="KMH",
                    help="resample the file's points at this constant speed (for hand-written routes)")
    pl.add_argument("--exit-on-arrival", action="store_true", help="stop and exit when the route ends")

    w = sub.add_parser("wander", help="move around a point like a person would, until Ctrl+C")
    w.add_argument("lat", type=float)
    w.add_argument("lng", type=float)
    w.add_argument("--style", choices=[s.name.lower() for s in WanderStyle], default="outdoors")
    w.add_argument("--radius", type=float, help=f"metres ({MIN_RADIUS_M}-{MAX_RADIUS_M}); default depends on style")
    return p


def main(argv: Optional[list[str]] = None) -> int:
    args = build_parser().parse_args(argv)
    logging.basicConfig(
        level=logging.DEBUG if args.verbose else logging.INFO,
        format="%(asctime)s %(levelname)-7s %(message)s",
        datefmt="%H:%M:%S",
    )
    if not args.verbose:
        logging.getLogger("pymobiledevice3").setLevel(logging.WARNING)
    try:
        return asyncio.run(run(args))
    except KeyboardInterrupt:
        return 0
    except DeviceError as e:
        log.error("%s [%s]", e, e.code.value)
        return 2
    except (ProtocolError, ValueError, OSError) as e:
        log.error("%s", e)
        return 1


async def run(args: argparse.Namespace) -> int:
    if args.command == "devices":
        return await _devices()

    sink = DryRunSink(verbose=args.verbose or args.command != "serve") if args.dry_run else IPhoneSink(args.udid, args.tunneld)
    player = Player(sink, gps_noise=not args.no_noise)
    try:
        if args.command == "check":
            info = await sink.connect()
            log.info("ready: %s, iOS %s, backend %s", info.get("name"), info.get("ios"), sink.backend)
            return 0
        if args.command == "clear":
            await sink.connect()
            await sink.clear()
            log.info("cleared; the phone uses its real location again")
            return 0
        if args.command == "serve":
            from .applink import AppLink

            if not args.dry_run:
                try:
                    info = await sink.connect()
                    log.info("phone ready: %s, iOS %s (%s)", info.get("name"), info.get("ios"), sink.backend)
                except DeviceError as e:
                    log.warning("phone not ready yet: %s; will retry when the app connects", e)
            await AppLink(player, sink, udid=args.udid, app_host=args.app_host, port=args.port).run_forever()
            return 0

        await sink.connect()
        player.add_listener(_progress_printer())
        if args.command == "teleport":
            if not is_valid(args.lat, args.lng):
                raise ValueError("coordinate out of range")
            await player.teleport(LatLng(args.lat, args.lng))
            log.info("holding %.6f, %.6f; Ctrl+C to stop", args.lat, args.lng)
            await player.wait()
        elif args.command == "play":
            route = load_route(args.file, args.speed)
            log.info("playing %d points (~%d min); Ctrl+C to stop", len(route.points), route.duration_seconds // 60)
            await player.play_route(route)
            if args.exit_on_arrival:
                while player.state.phase.value != "ARRIVED":
                    await asyncio.sleep(0.5)
                return 0
            await player.wait()
        elif args.command == "wander":
            style = WanderStyle[args.style.upper()]
            radius = args.radius or style.default_radius_m
            if not MIN_RADIUS_M <= radius <= MAX_RADIUS_M:
                raise ValueError(f"radius must be {MIN_RADIUS_M}-{MAX_RADIUS_M} m")
            await player.wander(WanderZone(LatLng(args.lat, args.lng), radius, style))
            log.info("wandering (%s, %.0f m); Ctrl+C to stop", style.name.lower(), radius)
            await player.wait()
        return 0
    finally:
        if args.command in ("teleport", "play", "wander"):
            # Ctrl+C: leave the phone on its real location rather than frozen at the last fix.
            try:
                await asyncio.shield(player.stop())
            except Exception:
                pass
        await sink.close()


async def _devices() -> int:
    from pymobiledevice3.usbmux import list_devices

    devices = await list_devices()
    if not devices:
        log.info("no iPhones found (is it plugged in and unlocked?)")
        return 1
    for d in devices:
        print(f"{d.serial}  {d.connection_type}")
    return 0


def load_route(path: Path, resample_kmh: Optional[float] = None) -> Route:
    """A route file is the protocol's ``route`` message: {"points": [lat, lng, ...], "holds": [[i, s], ...]}."""
    obj = json.loads(path.read_text(encoding="utf-8"))
    obj["type"] = "route"
    command = parse_command(json.dumps(obj))
    assert isinstance(command, PlayRoute)
    route = command.route
    if resample_kmh:
        route = resample(route, resample_kmh)
    return route


def resample(route: Route, speed_kmh: float) -> Route:
    """One point per second at a constant speed along the route; waits stay on their original points."""
    if speed_kmh <= 0:
        raise ValueError("speed must be positive")
    step = speed_kmh / 3.6
    pts = route.points
    out = [pts[0]]
    holds: dict[int, int] = {}
    if route.holds.get(0):
        holds[0] = route.holds[0]
    carry = 0.0  # metres already travelled into the current segment
    for i in range(1, len(pts)):
        a, b = pts[i - 1], pts[i]
        seg = distance_m(a, b)
        d = step - carry
        while d < seg:
            f = d / seg
            out.append(LatLng(a.lat + (b.lat - a.lat) * f, a.lng + (b.lng - a.lng) * f))
            d += step
        carry = seg - (d - step)
        if route.holds.get(i) or i == len(pts) - 1:
            if out[-1] != b:
                out.append(b)
            carry = 0.0
            if route.holds.get(i):
                holds[len(out) - 1] = route.holds[i]
    return Route(out, holds)


def _progress_printer():
    last = {"phase": None, "minute": None}

    def on_state(s: State) -> None:
        minute = s.seconds_remaining // 60
        if s.phase != last["phase"] or (s.phase.value == "MOVING" and minute != last["minute"]):
            last["phase"], last["minute"] = s.phase, minute
            extra = ""
            if s.total:
                extra = f" {s.index + 1}/{s.total}, {minute} min left"
            if s.phase.value == "WAITING":
                extra = f" for {s.wait_seconds_remaining} s"
            log.info("%s%s", s.phase.value.lower(), extra)
        if s.error is not None and last.get("error") != s.error:
            log.warning("phone: %s", s.error.value)
        last["error"] = s.error

    return on_state


if __name__ == "__main__":
    sys.exit(main())
