import Foundation

public enum RouteMode: String, CaseIterable, Codable, Sendable {
    case simpleLine = "SIMPLE_LINE"
    case carRide = "CAR_RIDE"
    case walking = "WALKING"

    public var defaultSpeedKmH: Double {
        switch self {
        case .simpleLine, .carRide: 50
        case .walking: 5
        }
    }

    public var minSpeedKmH: Double {
        switch self {
        case .simpleLine: 10
        case .carRide: 20
        case .walking: 1
        }
    }

    public var maxSpeedKmH: Double {
        switch self {
        case .simpleLine: 150
        case .carRide: 120
        case .walking: 15
        }
    }
}

/// A stop on a planned route. A value type: edit a copy so observers always see a change.
public struct Waypoint: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    public var location: LatLng
    /// Optional human-readable name (e.g. from search results).
    public var label: String?
    /// Seconds to stay at this stop before leaving (ignored for the last stop).
    public var waitTimeSeconds: Int
    public var modeToNext: RouteMode
    public var speedKmHToNext: Double
    public var isSmartDrive: Bool

    /// Upper bound for a single stop's wait, so a typo can't create an absurd plan.
    public static let maxWaitSeconds = 24 * 60 * 60

    public init(
        id: UUID = UUID(),
        location: LatLng,
        label: String? = nil,
        waitTimeSeconds: Int = 0,
        modeToNext: RouteMode = .carRide,
        speedKmHToNext: Double = 50,
        isSmartDrive: Bool = false
    ) {
        self.id = id
        self.location = location
        self.label = label
        self.waitTimeSeconds = waitTimeSeconds
        self.modeToNext = modeToNext
        self.speedKmHToNext = speedKmHToNext
        self.isSmartDrive = isSmartDrive
    }
}

/// A route ready to play back, one point per second.
///
/// Waits are not stored as repeated points; `holdsAtIndex` says how many seconds to stay at a
/// given point index before moving on.
public struct SimulatedRoute: Equatable, Sendable {
    public var points: [LatLng]
    public var holdsAtIndex: [Int: Int]
    /// Indices of legs that fell back to a straight line because routing failed.
    public var fallbackLegs: Set<Int>
    public var distanceMeters: Double

    public init(points: [LatLng], holdsAtIndex: [Int: Int] = [:], fallbackLegs: Set<Int> = [], distanceMeters: Double = 0) {
        self.points = points
        self.holdsAtIndex = holdsAtIndex
        self.fallbackLegs = fallbackLegs
        self.distanceMeters = distanceMeters
    }

    public static let empty = SimulatedRoute(points: [])

    public var totalHoldSeconds: Int { holdsAtIndex.values.reduce(0, +) }
    /// Approximate playback duration: one second per point plus all waits.
    public var durationSeconds: Int { points.count + totalHoldSeconds }
    public var isEmpty: Bool { points.isEmpty }
}

/// What happens at a route node, taken from OSRM's turn-by-turn steps.
public enum NodeKind: Sendable { case turn, sharpTurn, uturn, roundabout, endOfRoad, crossing, merge }

/// A junction or manoeuvre on a routed leg. `branches` = roads meeting there (3+ = real intersection).
public struct RouteNode: Equatable, Sendable {
    public var location: LatLng
    public var kind: NodeKind
    public var branches: Int

    public init(location: LatLng, kind: NodeKind, branches: Int) {
        self.location = location
        self.kind = kind
        self.branches = branches
    }
}

/// Geometry for one leg.
public struct RoutePolyline: Equatable, Sendable {
    public var points: [LatLng]
    /// Optional per-segment average speed from OSRM (count = points.count - 1).
    public var speedsMps: [Double]?
    /// True when routing failed and this is just a straight line.
    public var isFallback: Bool
    /// Junctions and manoeuvres along the leg, in order (from OSRM steps).
    public var nodes: [RouteNode]

    public init(points: [LatLng], speedsMps: [Double]? = nil, isFallback: Bool = false, nodes: [RouteNode] = []) {
        self.points = points
        self.speedsMps = speedsMps
        self.isFallback = isFallback
        self.nodes = nodes
    }
}

public enum WanderStyle: String, CaseIterable, Codable, Sendable {
    /// Room to room: long stays, short slow walks.
    case home = "HOME"
    /// Up and down aisles, stopping at shelves.
    case store = "STORE"
    /// A relaxed stroll with the odd sit-down.
    case outdoors = "OUTDOORS"

    public var defaultRadiusM: Int {
        switch self {
        case .home: 12
        case .store: 35
        case .outdoors: 120
        }
    }

    public static let minRadiusM = 5
    public static let maxRadiusM = 500
}

public struct WanderZone: Equatable, Sendable {
    public var center: LatLng
    public var radiusM: Double
    public var style: WanderStyle

    public init(center: LatLng, radiusM: Double, style: WanderStyle) {
        self.center = center
        self.radiusM = radiusM
        self.style = style
    }
}
