# Alibi for iPhone

SwiftUI version of Alibi. It plans what the iPhone's location should do (a fixed point, a
multi-stop route with Smart pace, or a wander zone) and hands the plan to
[`alibi-bridge`](../bridge/README.md), which runs on a Raspberry Pi or computer plugged into the
phone's USB port and does the actual location simulation. See the bridge README for why.

## Layout

```
ios/
├── project.yml            XcodeGen spec (generates Alibi.xcodeproj; the project isn't checked in)
├── AlibiCore/             Swift package, Foundation only: builds and tests on macOS, Linux and Windows
│   ├── Sources/AlibiCore/
│   │   ├── RouteCalculator.swift   OSRM routing, polyline decoding, sampling (port of RouteCalculator.kt)
│   │   ├── MotionSimulator.swift   Smart drive / walk / line speed profiles (port of MotionSimulator.kt)
│   │   ├── PolylineIndex.swift     O(log n) distance lookups along a polyline
│   │   ├── PlaceSearch.swift       Photon (typeahead) + Nominatim (on submit, ≤1 req/s)
│   │   ├── CoordinateParser.swift  "lat, lng", comma decimals, Google/Apple Maps links, geo: URIs
│   │   ├── BridgeProtocol.swift    App <-> bridge messages (docs/bridge-protocol.md)
│   │   └── Route.swift, Geo.swift, Rng.swift, Http.swift, Format.swift
│   └── Tests/AlibiCoreTests/       Ports of the Android unit tests + protocol tests
├── Alibi/                 The app (SwiftUI, MapKit, Network)
│   ├── App/AlibiApp.swift
│   ├── Bridge/BridgeServer.swift   Listens on 127.0.0.1:47800 for the bridge
│   ├── UI/SpooferModel.swift       All screen state and actions (like the Android ViewModel)
│   ├── UI/ContentView.swift, ControlPanel.swift, RouteEditor.swift, SearchBar.swift, SetupGuide.swift
│   └── Resources/                  Assets, Localizable.xcstrings (en + es), InfoPlist.xcstrings
└── tools/
    ├── make_strings.py    Regenerates Localizable.xcstrings; fails on untranslated keys
    └── make_icon.py       Renders the app icon from docs/icon.svg
```

## Build and run (needs a Mac with Xcode 16+)

```bash
brew install xcodegen
cd ios && xcodegen
open Alibi.xcodeproj
```

Set your team under Signing & Capabilities (a free Apple ID works for your own phone), pick
your iPhone and Run. Then start the bridge (see `bridge/README.md`).

To try it without a phone: run the app in the iOS Simulator, and on the same Mac run
`alibi-bridge --dry-run serve --app-host 127.0.0.1`. The app shows the bridge as connected and
the dry-run bridge logs the coordinates it would send.

## Core tests (any OS)

```bash
cd ios/AlibiCore
swift test
```

On Windows this needs the Swift toolchain (`winget install Swift.Toolchain`) and Visual Studio
Build Tools. All 38 tests pass there too.

## Conventions

- User-facing text: English literals in code, Spanish in `Resources/Localizable.xcstrings`.
  After changing text, run `python ios/tools/make_strings.py`. It fails if any key lacks a
  Spanish translation. Use the same Spanish wording as `android/app/src/main/res/values-es`.
- Displayed coordinates always use a dot decimal (`Format.coordinate`).
- Speed sliders keep a local value while dragging and only update the model on release, so a
  drag doesn't trigger a routing request on every tick (same rule as Android).
- Route calculation: one task at a time, any edit cancels the previous one, 250 ms debounce.
- Keep `AlibiCore` free of Apple-only frameworks so its tests keep running everywhere.

## Status

This is a first version, written and core-tested on Windows. **The SwiftUI app target hasn't
been compiled yet** (that needs Xcode on macOS), so expect a few build fixes the first time.
Not ported yet from Android: saved places, settings screen (only GPS jitter is in the ⋯ menu),
dark-map option, "start from my location".
