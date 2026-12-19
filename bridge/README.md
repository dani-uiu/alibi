# alibi-bridge

The other half of Alibi for iPhone. iOS doesn't let an app fake the location of the phone it
runs on, but a computer connected by USB can, through Apple's developer location-simulation
service (the one Xcode uses). `alibi-bridge` is that computer's side:

```
┌──────── iPhone ────────┐        USB cable         ┌──── Pi Zero 2 W / laptop ────┐
│ Alibi app (plans the   │◄──── usbmux TCP 47800 ───┤ alibi-bridge serve            │
│ trip, listens on       │                          │  · plays the plan, 1 fix/s    │
│ 127.0.0.1:47800)       │                          │  · keeps going if the app is  │
│                        │◄── simulated location ───┤    suspended in background    │
└────────────────────────┘   (pymobiledevice3)      └───────────────────────────────┘
```

It does the timing on its own side, because iOS suspends apps in the background. The app
sends the whole plan (a fixed point, a precomputed route, or a wander zone) and can go away.
The bridge keeps playing and reports progress whenever the app reconnects.

## Requirements

- Python 3.11+.
- The iPhone has **Developer Mode** on: Settings › Privacy & Security › Developer Mode, then
  restart. If the option isn't there, connect the phone and run
  `pymobiledevice3 amfi reveal-developer-mode`.
- The USB layer:
  - **Windows:** install *Apple Devices* (Microsoft Store) or iTunes, for Apple's USB driver
    and `usbmuxd` service.
  - **Linux / Raspberry Pi OS:** `sudo apt install usbmuxd`.
  - **macOS:** nothing extra.
- The first time, an internet connection, to download and personalise the Developer Disk Image
  (iOS 17+).

## Install

```bash
cd bridge
python -m venv .venv
.venv/bin/pip install -e ".[test]"        # Windows: .venv\Scripts\pip install -e ".[test]"
```

## Try it from a laptop

Plug in the iPhone, unlock it, then:

```bash
alibi-bridge check                       # pair (tap Trust), check Developer Mode, mount the disk image
alibi-bridge teleport 19.4326 -99.1332   # hold a location until Ctrl+C
alibi-bridge play examples/zocalo-walk.json --speed 5
alibi-bridge wander 19.4326 -99.1332 --style store
alibi-bridge clear                       # back to the real location
alibi-bridge serve                       # wait for the Alibi app and follow it (normal mode)
```

`Ctrl+C` stops and clears the simulated location. Add `--dry-run` to any command to log
coordinates without a phone, and `-v` for debug logging. With the app running in the iOS
Simulator on a Mac, use `alibi-bridge --dry-run serve --app-host 127.0.0.1`.

Open Maps on the iPhone to watch it move.

## On the Raspberry Pi Zero 2 W

Raspberry Pi OS Lite (64-bit). Wiring: the Pi's **data** micro-USB port (the one marked USB,
not PWR) to the iPhone, through a micro-USB OTG adapter and the iPhone's normal cable, or a
single micro-USB-to-USB-C/Lightning OTG cable. The Pi has to be the USB host, so it can't
take power from the phone. Power the Pi from its PWR port (a small power bank works); the
iPhone will charge from it a little.

On the Pi, once:

```bash
sudo apt install -y python3-venv usbmuxd
```

Then from the laptop (Git Bash on Windows), copy and install the bridge. Run the same command
again after every change:

```bash
bridge/deploy-to-pi.sh YOUR_USER@YOUR_PI.local
ssh YOUR_USER@YOUR_PI.local alibi/bridge/.venv/bin/alibi-bridge check
```

The code goes to `~/alibi/bridge` on the Pi; the script skips the laptop's `.venv` and gives
the Pi its own. The first install takes several minutes on a Pi Zero 2 W.

To start it on boot, use a systemd service (`/etc/systemd/system/alibi-bridge.service`; replace `YOUR_USER` with your login):

```ini
[Unit]
Description=Alibi bridge
After=usbmuxd.service network-online.target

[Service]
User=YOUR_USER
WorkingDirectory=/home/YOUR_USER/alibi/bridge
ExecStart=/home/YOUR_USER/alibi/bridge/.venv/bin/alibi-bridge serve
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
```

```bash
sudo systemctl enable --now alibi-bridge
journalctl -u alibi-bridge -f
```

The first `check` needs internet for the disk image. Connect the Pi to Wi-Fi once; after
that it works offline.

## iOS versions

| iOS        | How the bridge talks to it                                                      |
|------------|---------------------------------------------------------------------------------|
| up to 16   | Classic Developer Disk Image + `com.apple.dt.simulatelocation`                  |
| 17.0–17.3  | Needs a root tunnel: run `sudo pymobiledevice3 remote tunneld`, then use `--tunneld` |
| 17.4+      | No-root userspace tunnel (built in) + DVT location simulation                    |

## Tests

```bash
.venv/bin/python -m pytest
```

The tests cover the player (routes, waits, arrival, recovering from a lost phone), the wander
simulator, the protocol, and a full app session over a local socket. The device layer
(`device.py`) talks to real hardware and isn't covered by the tests.

## Files

| File | What it does |
|------|--------------|
| `alibi_bridge/player.py` | Plays a fixed point / route / wander zone into a location sink once per second. Port of the Android `LocationSpooferService`. |
| `alibi_bridge/wander.py` | Port of the Android `WanderSimulator`. Keep the two in step. |
| `alibi_bridge/device.py` | The iPhone side via pymobiledevice3 (pairing, Developer Mode, disk image, tunnel, reconnects), plus a dry-run sink. |
| `alibi_bridge/applink.py` | Connects to the app through usbmux and turns its messages into player commands. |
| `alibi_bridge/protocol.py` | The wire protocol. See [`docs/bridge-protocol.md`](../docs/bridge-protocol.md). |
| `alibi_bridge/cli.py` | The `alibi-bridge` command. |
