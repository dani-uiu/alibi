import AlibiCore
import Foundation
import MapKit
import SwiftUI

enum SpoofMode: String, CaseIterable, Identifiable {
    case teleport, route, wander
    var id: String { rawValue }
}

struct SearchState: Equatable {
    var query = ""
    var results: [PlaceResult] = []
    var isLoading = false
    var error: NetworkError? = nil
    /// True after an explicit "search", so "no results" can be shown confidently.
    var submitted = false
}

/// Something the map should do. A fresh `id` makes repeated requests distinct.
struct CameraRequest: Equatable {
    enum Kind: Equatable {
        case center(LatLng, meters: Double)
        case fit([LatLng])
        case zone(LatLng, radius: Double)
    }

    let id = UUID()
    let kind: Kind
}

/// All screen state and actions. Mirrors the Android `SpooferViewModel`: the UI calls these
/// methods, and only this class talks to the bridge.
@MainActor
@Observable
final class SpooferModel {
    let bridge: BridgeServer

    var mode: SpoofMode = .teleport
    var target: LatLng? = nil
    var targetLabel: String? = nil
    var waypoints: [Waypoint] = []
    var route: SimulatedRoute = .empty
    var isCalculatingRoute = false
    var routeError = false
    var isGlobalSmart: Bool {
        didSet { UserDefaults.standard.set(isGlobalSmart, forKey: "smartByDefault") }
    }

    var wanderCenter: LatLng? = nil
    var wanderLabel: String? = nil
    var wanderStyle: WanderStyle {
        didSet { UserDefaults.standard.set(wanderStyle.rawValue, forKey: "wanderStyle") }
    }
    var wanderRadiusM: Double {
        didSet { UserDefaults.standard.set(wanderRadiusM, forKey: "wanderRadius") }
    }

    var gpsNoise: Bool {
        didSet {
            UserDefaults.standard.set(gpsNoise, forKey: "gpsNoise")
            bridge.send(.settings(gpsNoise: gpsNoise))
        }
    }

    var search = SearchState()
    var cameraRequest: CameraRequest? = nil
    /// Short, one-off message shown at the bottom of the screen.
    var toast: String? = nil
    /// Last map centre, used to bias search toward what the user is looking at.
    @ObservationIgnored var mapCenter: LatLng? = nil
    @ObservationIgnored private var routeTask: Task<Void, Never>? = nil
    @ObservationIgnored private var searchTask: Task<Void, Never>? = nil
    @ObservationIgnored private var toastTask: Task<Void, Never>? = nil
    init(bridge: BridgeServer) {
        self.bridge = bridge
        let defaults = UserDefaults.standard
        isGlobalSmart = defaults.bool(forKey: "smartByDefault")
        gpsNoise = defaults.object(forKey: "gpsNoise") as? Bool ?? true
        let style = WanderStyle(rawValue: defaults.string(forKey: "wanderStyle") ?? "") ?? .home
        wanderStyle = style
        let radius = defaults.double(forKey: "wanderRadius")
        wanderRadiusM = radius > 0 ? radius : Double(style.defaultRadiusM)

        bridge.onConnected = { [weak self] in
            guard let self else { return }
            self.bridge.send(.settings(gpsNoise: self.gpsNoise))
        }
    }

    // MARK: - Derived

    var spoofState: BridgeProtocol.State { bridge.state }
    var isRunning: Bool { bridge.state.running }

    /// Route is calculated, up to date, and can be played.
    var canStartRoute: Bool { waypoints.count >= 2 && !isCalculatingRoute && !route.isEmpty }

    var wanderZone: WanderZone? {
        wanderCenter.map { WanderZone(center: $0, radiusM: wanderRadiusM, style: wanderStyle) }
    }

    var isSmartActive: Bool { isGlobalSmart || waypoints.contains { $0.isSmartDrive } }

    // MARK: - Points

    /// Tap on the map, a search result, or typed coordinates.
    func selectPoint(_ p: LatLng, label: String? = nil, center: Bool = false) {
        switch mode {
        case .teleport:
            target = p
            targetLabel = label
            if center { camera(.center(p, meters: 1500)) }
        case .wander:
            wanderCenter = p
            wanderLabel = label
            if center { camera(.zone(p, radius: wanderRadiusM)) }
        case .route:
            let previous = waypoints.last
            // New stops inherit how the previous leg was being travelled.
            let wp = Waypoint(
                location: p,
                label: label,
                modeToNext: previous?.modeToNext ?? .carRide,
                speedKmHToNext: previous?.speedKmHToNext ?? RouteMode.carRide.defaultSpeedKmH,
                isSmartDrive: previous?.isSmartDrive ?? isGlobalSmart
            )
            setWaypoints(waypoints + [wp])
            if center { camera(.center(p, meters: 1500)) }
        }
    }

    func clearTarget() {
        target = nil
        targetLabel = nil
    }

    // MARK: - Route editing

    func removeWaypoint(at index: Int) {
        guard waypoints.indices.contains(index) else { return }
        var list = waypoints
        list.remove(at: index)
        setWaypoints(list)
    }

    func moveWaypoint(from: Int, to: Int) {
        guard waypoints.indices.contains(from), waypoints.indices.contains(to), from != to else { return }
        var list = waypoints
        list.insert(list.remove(at: from), at: to)
        setWaypoints(list)
    }

    func setWait(_ index: Int, seconds: Int) {
        edit(index) { $0.waitTimeSeconds = min(max(seconds, 0), Waypoint.maxWaitSeconds) }
    }

    func setLegMode(_ index: Int, _ mode: RouteMode) {
        edit(index) {
            $0.modeToNext = mode
            $0.speedKmHToNext = min(max($0.speedKmHToNext, mode.minSpeedKmH), mode.maxSpeedKmH)
        }
    }

    /// Called when a speed slider is released, not on every drag tick (each change re-routes).
    func setLegSpeed(_ index: Int, _ kmh: Double) {
        edit(index) { $0.speedKmHToNext = kmh }
    }

    func setLegSmart(_ index: Int, _ smart: Bool) {
        edit(index) { $0.isSmartDrive = smart }
    }

    func setGlobalSmart(_ enabled: Bool) {
        isGlobalSmart = enabled
        setWaypoints(waypoints.map { var w = $0; w.isSmartDrive = enabled; return w })
    }

    func clearRoute() {
        routeTask?.cancel()
        waypoints = []
        route = .empty
        isCalculatingRoute = false
        routeError = false
    }

    func retryRoute() { scheduleRouteCalculation() }

    private func edit(_ index: Int, _ transform: (inout Waypoint) -> Void) {
        guard waypoints.indices.contains(index) else { return }
        var w = waypoints[index]
        transform(&w)
        guard w != waypoints[index] else { return }
        var list = waypoints
        list[index] = w
        setWaypoints(list)
    }

    private func setWaypoints(_ list: [Waypoint]) {
        waypoints = list
        scheduleRouteCalculation()
    }

    /// One calculation at a time: any edit cancels the in-flight one, so a slow, stale result
    /// can never overwrite a newer route.
    private func scheduleRouteCalculation() {
        routeTask?.cancel()
        let list = waypoints
        guard list.count >= 2 else {
            route = .empty
            isCalculatingRoute = false
            routeError = false
            return
        }
        isCalculatingRoute = true
        routeError = false
        let smart = isGlobalSmart
        routeTask = Task {
            try? await Task.sleep(nanoseconds: 250_000_000) // coalesce bursts of edits
            if Task.isCancelled { return }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try await RouteCalculator.calculateComplexRoute(list, isSmartDrive: smart)
                }.value
                if Task.isCancelled { return }
                route = result
                isCalculatingRoute = false
                routeError = result.isEmpty
                if result.points.count >= 2 { camera(.fit(result.points)) }
                if !result.fallbackLegs.isEmpty {
                    showToast(String(localized: "Couldn't find a road route for some legs; using a straight line there."))
                }
            } catch {
                if Task.isCancelled { return }
                route = .empty
                isCalculatingRoute = false
                routeError = true
            }
        }
    }

    // MARK: - Wander

    func setWanderStyle(_ style: WanderStyle) {
        guard style != wanderStyle else { return }
        // Each style has a sensible size: a flat, a supermarket, a park.
        wanderStyle = style
        wanderRadiusM = Double(style.defaultRadiusM)
        if let c = wanderCenter { camera(.zone(c, radius: wanderRadiusM)) }
    }

    func clearWanderCenter() {
        wanderCenter = nil
        wanderLabel = nil
    }

    // MARK: - Search

    func onSearchQueryChange(_ query: String) {
        searchTask?.cancel()
        search.query = query
        search.submitted = false
        search.error = nil
        let digits = query.filter(\.isNumber).count
        if query.trimmingCharacters(in: .whitespaces).count < PlaceSearch.minQueryLength && digits < 4 {
            search.results = []
            search.isLoading = false
            return
        }
        search.isLoading = true
        let near = mapCenter
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            if Task.isCancelled { return }
            let outcome = await PlaceSearch.autocomplete(query, near: near)
            if Task.isCancelled { return }
            apply(outcome, submitted: false)
        }
    }

    /// Keyboard "search" pressed: the deeper search (also queries Nominatim).
    func onSearchSubmit() {
        let query = search.query
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        searchTask?.cancel()
        search.isLoading = true
        search.error = nil
        let near = mapCenter
        searchTask = Task {
            let outcome = await PlaceSearch.search(query, near: near)
            if Task.isCancelled { return }
            apply(outcome, submitted: true)
        }
    }

    private func apply(_ outcome: SearchOutcome, submitted: Bool) {
        search.isLoading = false
        search.submitted = submitted
        switch outcome {
        case let .results(places):
            search.results = places
            search.error = nil
        case let .failed(error):
            search.error = error
        }
    }

    func pick(_ result: PlaceResult) {
        selectPoint(result.latLng, label: result.primaryText, center: true)
        clearSearch()
    }

    func clearSearch() {
        searchTask?.cancel()
        search = SearchState()
    }

    // MARK: - Spoofing

    func startTeleport() {
        guard let target, ensureBridge() else { return }
        bridge.send(.teleport(target))
    }

    func startRoute() {
        guard canStartRoute, ensureBridge() else { return }
        bridge.send(.route(route))
    }

    func startWander() {
        guard let zone = wanderZone, ensureBridge() else { return }
        bridge.send(.wander(zone))
    }

    func stop() {
        bridge.send(.stop)
    }

    private func ensureBridge() -> Bool {
        if !bridge.isConnected {
            showToast(String(localized: "Connect the bridge first (see How to connect)."))
            return false
        }
        return true
    }

    // MARK: - Helpers

    func camera(_ kind: CameraRequest.Kind) {
        cameraRequest = CameraRequest(kind: kind)
    }

    func showToast(_ text: String) {
        toastTask?.cancel()
        toast = text
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if !Task.isCancelled { toast = nil }
        }
    }
}

extension LatLng {
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
    init(_ c: CLLocationCoordinate2D) { self.init(c.latitude, c.longitude) }
}
