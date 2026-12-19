# Alibi app ↔ bridge protocol (version 1)

One TCP stream, newline-delimited JSON (UTF-8, one object per line).

- The **iPhone app listens** on `127.0.0.1:47800`.
- The **bridge connects** to it through usbmux, the same USB multiplexer Xcode and Finder use.
  usbmux delivers host-initiated connections to the phone's loopback interface, so the app
  never listens on Wi-Fi and needs no Local Network permission. (For the iOS Simulator, the
  bridge connects to `127.0.0.1:47800` directly with `--app-host`.)
- Either side may disconnect at any time. The bridge keeps playing and retries every 2 s. On
  every connection it sends `hello` and then the current `state`.

Implementations: `ios/AlibiCore/Sources/AlibiCore/BridgeProtocol.swift` and
`bridge/alibi_bridge/protocol.py`. Change both and this file together, and bump `protocol` for
incompatible changes.

## App → bridge

| type | fields | meaning |
|------|--------|---------|
| `hello` | `app`, `version`, `protocol` | Sent when the connection opens. |
| `teleport` | `lat`, `lng` | Hold a fixed location until told otherwise. |
| `route` | `points`: flat `[lat, lng, lat, lng, …]`, one point per second; `holds`: `[[index, seconds], …]` | Play the route, waiting `seconds` at point `index`, then hold the destination. |
| `wander` | `lat`, `lng`, `radius` (5–500 m), `style` (`HOME` \| `STORE` \| `OUTDOORS`) | Move around the zone like a person, until stopped. Continues from the current spot if it's inside the zone. |
| `stop` | | Stop and clear the simulated location (the phone goes back to real GPS). |
| `settings` | `gpsNoise` (bool) | Small GPS-like jitter on every fix (default on). |
| `ping` | | The bridge answers `pong`. |

Routes are computed by the app (it has the network and the routing code). A 10-hour route
at 1 point/s is about 1 MB; lines up to 32 MB are accepted.

## Bridge → app

| type | fields | meaning |
|------|--------|---------|
| `hello` | `bridge` (version), `protocol` | Sent first on every connection. |
| `device` | `device`: `{name, ios, udid, model}`, `backend` (`dvt` \| `legacy` \| `dry-run`) | The phone is paired and location simulation is ready. |
| `state` | `running`, `phase`, `lat`, `lng`, `index`, `total`, `secondsRemaining`, `waitSecondsRemaining`, `speedKmH`, `elapsedSeconds`, `lingering`, `wander`?, `error` | Sent on every change (about once a second while playing). Only the newest state is sent, so a slow reader never gets a backlog. |
| `error` | `code`, `message` | Something the user may need to act on. |
| `pong` | | Reply to `ping`. |

`phase` is one of `IDLE`, `PINNED`, `MOVING`, `WAITING`, `ARRIVED`, `WANDERING` (same as the
Android service).

### Error codes

| code | what to tell the user |
|------|----------------------|
| `DEVICE_NOT_FOUND` | The bridge can't see the iPhone over USB. |
| `NOT_PAIRED` | Unlock the iPhone and tap Trust. |
| `DEVELOPER_MODE_OFF` | Turn on Developer Mode and restart. |
| `DDI_MOUNT_FAILED` | Couldn't mount the Developer Disk Image (the first time needs internet). |
| `TUNNEL_FAILED` | Couldn't open the iOS 17+ developer tunnel. |
| `DEVICE_LOST` | Location pushes are failing (cable, lock). The bridge keeps retrying and clears this when they work again. Also appears as `state.error`. |
| `BAD_REQUEST` | The bridge rejected a message (bad values, protocol mismatch). |

Unknown message types and codes must be ignored, so newer bridges and apps can add things.
