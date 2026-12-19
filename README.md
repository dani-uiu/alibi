<p align="center"><img src="docs/icon.svg" width="128" alt="Alibi icon"></p>

# Alibi - Mock Location & Route Spoofer 

**Alibi** is an open-source, privacy-first Android application designed for advanced GPS mock location, realistic multi-stop route simulation, and anti-detection telemetry spoofing. Powered by Jetpack Compose, Material 3, OpenStreetMap (OsmDroid), and OSRM routing engine, Alibi delivers smooth, realistic location emulation for testing location-aware applications.

---

##  Key Features

  **Guided Setup**
  - A three-step checklist (location access, Developer options, mock location app) that ticks itself off when you come back from Settings, with a button that opens the right screen for each step.

  **Readable Places**
  - Points you tap on the map get a street or place name (via Nominatim) instead of only coordinates, for single points, wander areas and route stops.

  **Instant Single-Point Teleportation**
  - Spoof your location to any coordinate worldwide with one tap or by entering precise latitude and longitude.

  **Smart Drive Mode**
  - Builds a physical speed profile for every leg from OSRM road speeds and turn-by-turn junction data.
  - Brakes early for curves (speed from road curvature), slows for turns and roundabouts, and stops at junctions that likely have a red light or stop sign, for a realistic time.
  - Acceleration fades at higher speeds like a real engine; every trip gets its own driver (pace, braking, cornering), plus occasional urban traffic.

  **Smart Walk Mode**
  - Each walk has its own preferred pace with gentle variation, slower corners, and waits at crossings with lights followed by a brisker crossing.
  - Random short pauses (phone, shop windows) and a natural sideways drift instead of walking the center line.

  **Wander Mode**
  - Moves around inside a circular area you pick, on and off, for as long as you like.
  - Styles: **Home** (room to room with long stays), **Store** (up and down aisles, stopping at shelves) and **Outdoors** (a relaxed stroll with the odd sit-down).
  - Indoor styles also report indoor-like GPS: lower accuracy that drifts a few meters.

  **Multi-Stop Route Simulation**
  - Plan complex routes with unlimited waypoints and custom per-leg travel modes (Car, Walking, or Direct Line).
  - One pace choice for the whole route: **Realistic** (Smart Drive/Walk, the default) or **Fixed speed** per leg. The choice is remembered.
  - Reverse a route in one tap for the way back.
  - Configure customizable stationary wait durations at individual stops.

  **Anti-Detection GPS Jitter & Telemetry**
  - Micro GPS noise injection (~0.5–1.2m jitter), realistic speed variance, dynamic accuracy fluctuation (1.0–2.5m), and calculated bearings to match true hardware GPS sensors and bypass simple mock detection heuristics.

  **Screen-Off Background Reliability**
  - Built with an Android Foreground Service and Partial WakeLock management, ensuring continuous, uninterrupted location spoofing even when the device screen is off or the app is in the background.

  **Settings**
  - Theme (automatic, light or dark), wallpaper colors on Android 12+, dark map and realistic GPS noise on or off. Open them from the ⋮ menu.

  **Nominatim Place Search & Custom Favorites**
  - Search global places and addresses using OpenStreetMap's Nominatim geocoding service.
  - Save frequently used coordinates as custom favorites with emojis for instant recall. Tap a saved place to use it; touch and hold it to delete it (with undo).

---

##  iPhone (early preview)

iOS doesn't let an app change the location of the phone it runs on, so the iPhone version is two parts:

- **The Alibi iOS app** (`ios/`): the same map, search, routes, Smart pace and wander zones, written in Swift/SwiftUI.
- **`alibi-bridge`** (`bridge/`): a small Python program on a Raspberry Pi Zero 2 W (or any computer) plugged into the iPhone's USB-C/Lightning port. It receives the plan from the app over the cable and feeds it to the iPhone through Apple's developer location-simulation service, the same one Xcode uses.

The iPhone needs Developer Mode turned on. See [`ios/README.md`](ios/README.md) and [`bridge/README.md`](bridge/README.md).

---

##  Repository Layout

```
android/   Android app (Gradle project: open this folder in Android Studio)
ios/       iOS app: AlibiCore (Swift package, shared logic + tests) and the SwiftUI app
bridge/    alibi-bridge, the Raspberry Pi / computer side for the iPhone
docs/      Icon sources and the app <-> bridge protocol
```

---

##  Open Source Tech Stack

- **Language:** 100% [Kotlin](https://kotlinlang.org/)
- **UI:** [Jetpack Compose](https://developer.android.com/jetpack/compose) with Material 3, a `ViewModel` holding all screen state, English and Spanish strings
- **Map:** [OsmDroid](https://github.com/osmdroid/osmdroid) with OpenStreetMap tiles
- **Search:** [Photon](https://photon.komoot.io/) for search-as-you-type (biased toward the visible map area) and [Nominatim](https://nominatim.openstreetmap.org/) when you press search. Coordinates and map links are recognised offline.
- **Routing:** [OSRM](http://project-osrm.org/) car and foot profiles, including per-segment road speeds for Smart Drive
- **Location API:** Fused Location Provider and `LocationManager` test providers
- **Async:** Kotlin Coroutines and `StateFlow`

---

##  Architecture & Project Structure

```
android/app/src/main/java/com/alibi/spoofer/
├── MainActivity.kt                  # Entry point: sets the Compose content
├── Drawables.kt                     # Canvas-drawn map marker icons
├── service/
│   └── LocationSpooferService.kt    # Foreground service that plays a location or route, one fix per second
├── ui/
│   ├── SpooferViewModel.kt          # Screen state, route calculation, search, saved places
│   ├── SpooferScreen.kt             # Map + search + bottom sheet layout, permissions, dialogs
│   ├── ControlSheet.kt              # Status header, setup guidance, mode switch, saved places
│   ├── RouteEditor.kt               # Stops timeline and per-leg settings
│   ├── SearchBar.kt                 # Search field and results
│   ├── OsmMap.kt                    # OsmDroid map wrapper
│   ├── Dialogs.kt, Format.kt        # Dialogs and formatting helpers
│   └── theme/                       # Material 3 colours, type and shapes
└── util/
    ├── RouteCalculator.kt           # OSRM routing, polyline decoding, Smart Drive/Walk sampling
    ├── PlaceSearch.kt               # Photon + Nominatim geocoding
    ├── CoordinateParser.kt          # "lat, lng", comma decimals, map links, geo: URIs
    ├── Http.kt                      # Shared HTTP client with typed errors
    ├── CustomLocationRepository.kt  # Saved places (SharedPreferences)
    ├── Waypoint.kt                  # Waypoint and SimulatedRoute models
    └── LatLng.kt                    # Coordinate type and OsmDroid converters
```

How a route plays: the ViewModel builds a `SimulatedRoute` (one point per second, with waits stored as timers rather than repeated points) and hands it to the service in-process, so long routes aren't limited by Android's ~1 MB Intent size. When the route finishes, the location stays at the destination until you press Stop.

---

##  Privacy

- Saved places stay on the device. They are excluded from Google cloud backup (they can contain addresses like "Home") but move with a direct phone-to-phone transfer.
- Search text, route coordinates and points you tap on the map (to look up their street name) are sent to the public OpenStreetMap services listed above, identified only by the app name and version.
- No analytics, no accounts, no ads.

---

##  How to Build & Run

### Prerequisites
- Android Studio Ladybug (2024.2.1) or newer
- JDK 11 or higher
- Android SDK 35/37
- Physical Android device or Emulator running Android 7.0 (API level 24) or higher

### Steps to Run

1. **Clone the Repository:**
   ```bash
   git clone https://github.com/dani-uiu/alibi.git
   cd alibi/android
   ```

2. **Enable Developer Options on Android Device:**
   - Go to **Settings > About Phone** and tap **Build Number** 7 times.
   - Go to **Settings > System > Developer Options**.
   - Scroll down to **Select mock location app** and select **Alibi**.

3. **Build and Run via Gradle:**
   ```bash
   ./gradlew clean assembleDebug testDebugUnitTest
   ```
   Or open the `android/` folder in Android Studio and click **Run 'app'** (`Shift + F10`).

---

##  License

Distributed under the MIT License. See `LICENSE` for more details.
