import CoreLocation
import SwiftUI

@main
struct AlibiApp: App {
    @State private var bridge: BridgeServer
    @State private var model: SpooferModel
    @Environment(\.scenePhase) private var scenePhase
    private let location = LocationPermission()

    init() {
        let bridge = BridgeServer()
        _bridge = State(initialValue: bridge)
        _model = State(initialValue: SpooferModel(bridge: bridge))
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(model)
                .tint(.indigo)
                .onAppear {
                    bridge.start()
                    location.requestIfNeeded()
                }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { bridge.restartIfNeeded() }
        }
    }
}

/// Asks for "while in use" location so the map can show where iOS thinks the phone is,
/// which is the quickest way to see that the simulation is working.
final class LocationPermission {
    private let manager = CLLocationManager()

    func requestIfNeeded() {
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
    }
}
