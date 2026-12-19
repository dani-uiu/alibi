"""End to end over a local socket: a fake app listens, the bridge connects, we exchange messages."""

import asyncio
import json

from alibi_bridge.applink import AppLink
from alibi_bridge.device import DryRunSink
from alibi_bridge.geo import LatLng
from alibi_bridge.player import Player


async def _read(reader, kind, timeout=5.0):
    async def loop():
        while True:
            line = await reader.readline()
            assert line, "bridge closed the connection"
            msg = json.loads(line)
            if msg["type"] == kind:
                return msg

    return await asyncio.wait_for(loop(), timeout)


def test_app_session_runs_commands_and_streams_state():
    async def go():
        connected = asyncio.Queue()

        async def on_connect(reader, writer):
            await connected.put((reader, writer))

        server = await asyncio.start_server(on_connect, "127.0.0.1", 0)
        port = server.sockets[0].getsockname()[1]
        sink = DryRunSink(verbose=False)
        player = Player(sink, gps_noise=False, tick_seconds=0.01)
        link_task = asyncio.create_task(AppLink(player, sink, app_host="127.0.0.1", port=port).run_forever())
        try:
            reader, writer = await asyncio.wait_for(connected.get(), 5)
            hello = await _read(reader, "hello")
            assert hello["protocol"] == 1
            device = await _read(reader, "device")
            assert device["backend"] == "dry-run"

            def send(msg):
                writer.write((json.dumps(msg) + "\n").encode())

            send({"type": "hello", "app": "test", "version": "0", "protocol": 1})
            send({"type": "route", "points": [19.0, -99.0, 19.00001, -99.0, 19.00002, -99.0], "holds": [[1, 2]]})
            while True:
                state = await _read(reader, "state")
                if state["phase"] == "ARRIVED":
                    break
            assert state["lat"] == 19.00002 and state["running"]

            send({"type": "bogus"})
            err = await _read(reader, "error")
            assert err["code"] == "BAD_REQUEST"

            send({"type": "ping"})
            await _read(reader, "pong")

            send({"type": "stop"})
            while (await _read(reader, "state"))["phase"] != "IDLE":
                pass
            assert sink.cleared

            # The app goes away (iOS suspended it); the bridge waits and reconnects.
            await player.teleport(LatLng(1.0, 2.0))
            writer.close()
            reader2, writer2 = await asyncio.wait_for(connected.get(), 10)
            await _read(reader2, "hello")
            state = await _read(reader2, "state")
            assert state["phase"] == "PINNED"
            writer2.close()
        finally:
            link_task.cancel()
            await player.stop()
            server.close()

    asyncio.run(go())
