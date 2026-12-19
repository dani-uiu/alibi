"""Keeps a connection to the Alibi iPhone app and turns its messages into player commands.

The app listens on ``APP_PORT`` on the phone. We reach it through usbmux, the same
multiplexer Xcode and Finder use over the USB cable, so no network is involved. (iOS lets
the computer side open TCP connections into the phone this way, not the other way round.)
For the iOS Simulator, or for testing over Wi-Fi, ``app_host`` connects directly instead.

The player keeps running when the app disconnects (iOS suspends apps in the background);
when the app comes back, it gets the current state straight away.
"""

from __future__ import annotations

import asyncio
import logging
from typing import Optional

from . import __version__
from .device import DeviceError
from .player import ErrorCode, Player, State
from .protocol import (
    APP_PORT,
    MAX_LINE_BYTES,
    PROTOCOL_VERSION,
    Hello,
    Ping,
    PlayRoute,
    ProtocolError,
    Settings,
    Stop,
    Teleport,
    Wander,
    device_message,
    encode,
    error_message,
    hello_message,
    parse_command,
)

log = logging.getLogger(__name__)

RETRY_S = 2.0


class AppLink:
    def __init__(
        self,
        player: Player,
        sink,
        *,
        udid: Optional[str] = None,
        app_host: Optional[str] = None,
        port: int = APP_PORT,
    ) -> None:
        self.player = player
        self.sink = sink
        self.udid = udid
        self.app_host = app_host
        self.port = port

    async def run_forever(self) -> None:
        waiting_logged = False
        while True:
            try:
                reader, writer = await self._open()
            except Exception as e:
                if not waiting_logged:
                    log.info("waiting for the Alibi app on port %d (%s)", self.port, e or type(e).__name__)
                    waiting_logged = True
                await asyncio.sleep(RETRY_S)
                continue
            waiting_logged = False
            log.info("app connected")
            try:
                await Session(self, reader, writer).run()
            except Exception:
                log.exception("app session failed")
            log.info("app disconnected; playback continues")
            await asyncio.sleep(RETRY_S / 2)

    async def _open(self) -> tuple[asyncio.StreamReader, asyncio.StreamWriter]:
        if self.app_host:
            return await asyncio.open_connection(self.app_host, self.port, limit=MAX_LINE_BYTES)
        from pymobiledevice3.usbmux import select_device

        device = await select_device(self.udid, connection_type="USB")
        if device is None:
            raise ConnectionError("no iPhone on USB")
        sock = await device.connect(self.port)
        return await asyncio.open_connection(sock=sock, limit=MAX_LINE_BYTES)


class Session:
    """One connection with the app."""

    def __init__(self, link: AppLink, reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        self.link = link
        self.player = link.player
        self.reader = reader
        self.writer = writer
        self._latest: Optional[State] = None
        self._dirty = asyncio.Event()
        self._device_task: Optional[asyncio.Task[None]] = None

    async def run(self) -> None:
        self.player.add_listener(self._on_state)
        sender = asyncio.create_task(self._send_states())
        try:
            await self._handshake()
            await self._read_loop()
        finally:
            self.player.remove_listener(self._on_state)
            for task in (sender, self._device_task):
                if task is None:
                    continue
                task.cancel()
                try:
                    await task
                except asyncio.CancelledError:
                    pass
            self.writer.close()
            try:
                await self.writer.wait_closed()
            except Exception:
                pass

    async def _handshake(self) -> None:
        await self._send(hello_message(__version__, PROTOCOL_VERSION))
        self._on_state(self.player.state)
        # Pairing, Developer Mode checks and the first disk-image mount can take a while:
        # don't hold up the app's commands for it.
        self._device_task = asyncio.create_task(self._prepare_device())

    async def _prepare_device(self) -> None:
        try:
            info = await self.link.sink.connect()
        except DeviceError as e:
            log.warning("phone not ready: %s", e)
            await self._send(error_message(e.code.value, str(e)))
            return
        await self._send(device_message(info, getattr(self.link.sink, "backend", "none")))

    async def _read_loop(self) -> None:
        while True:
            try:
                line = await self.reader.readline()
            except (asyncio.LimitOverrunError, ValueError):
                await self._send(error_message(ErrorCode.BAD_REQUEST.value, "message too large"))
                return
            except (ConnectionError, OSError):
                return
            if not line:
                return
            if not line.strip():
                continue
            try:
                command = parse_command(line)
            except ProtocolError as e:
                log.warning("bad message from app: %s", e)
                await self._send(error_message(ErrorCode.BAD_REQUEST.value, str(e)))
                continue
            await self._handle(command)

    async def _handle(self, command) -> None:
        if isinstance(command, Hello):
            log.info("app says hello: %s %s (protocol %d)", command.app, command.version, command.protocol)
            if command.protocol != PROTOCOL_VERSION:
                await self._send(
                    error_message(
                        ErrorCode.BAD_REQUEST.value,
                        f"protocol mismatch: app {command.protocol}, bridge {PROTOCOL_VERSION}; update both",
                    )
                )
        elif isinstance(command, Teleport):
            log.info("teleport to %.6f, %.6f", *command.target)
            await self.player.teleport(command.target)
        elif isinstance(command, PlayRoute):
            r = command.route
            log.info("route: %d points, %d waits, ~%d min", len(r.points), len(r.holds), r.duration_seconds // 60)
            await self.player.play_route(r)
        elif isinstance(command, Wander):
            z = command.zone
            log.info("wander: %s, %.0f m around %.6f, %.6f", z.style.name, z.radius_m, *z.center)
            await self.player.wander(z)
        elif isinstance(command, Stop):
            log.info("stop")
            await self.player.stop()
        elif isinstance(command, Settings):
            if command.gps_noise is not None:
                self.player.gps_noise = command.gps_noise
        elif isinstance(command, Ping):
            await self._send({"type": "pong"})

    def _on_state(self, state: State) -> None:
        self._latest = state
        self._dirty.set()

    async def _send_states(self) -> None:
        # Coalesce: the app only needs the newest state, never a backlog.
        while True:
            await self._dirty.wait()
            self._dirty.clear()
            if self._latest is not None:
                await self._send(self._latest.to_json())

    async def _send(self, message: dict) -> None:
        try:
            self.writer.write(encode(message))
            await self.writer.drain()
        except (ConnectionError, OSError):
            pass
