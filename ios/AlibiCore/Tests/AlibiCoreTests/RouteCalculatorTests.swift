import XCTest
@testable import AlibiCore

/// Mirrors android/app/src/test/.../RouteCalculatorTest.kt and MotionSimulatorTest.kt.
final class RouteCalculatorTests: XCTestCase {
    let a = LatLng(37.7749, -122.4194)
    let b = LatLng(37.7760, -122.4180)
    let c = LatLng(37.7800, -122.4100)

    override func setUp() {
        RouteCalculator.clearCache()
        // Never hit the network from unit tests: unrouted legs become straight-line fallbacks.
        Http.stub = { _ in .failed(.offline) }
    }

    override func tearDown() {
        Http.stub = nil
    }

    private func speeds(_ track: [LatLng]) -> [Double] {
        zip(track, track.dropFirst()).map { Geo.distanceMeters($0, $1) }
    }

    func testRouteModeRanges() {
        XCTAssertEqual(RouteMode.simpleLine.minSpeedKmH, 10)
        XCTAssertEqual(RouteMode.simpleLine.maxSpeedKmH, 150)
        XCTAssertEqual(RouteMode.carRide.minSpeedKmH, 20)
        XCTAssertEqual(RouteMode.carRide.maxSpeedKmH, 120)
        XCTAssertEqual(RouteMode.walking.minSpeedKmH, 1)
        XCTAssertEqual(RouteMode.walking.maxSpeedKmH, 15)
    }

    func testSimpleLineRouteStartsAndEndsAtWaypoints() async throws {
        let route = try await RouteCalculator.calculateComplexRoute([
            Waypoint(location: a, modeToNext: .simpleLine, speedKmHToNext: 50),
            Waypoint(location: c),
        ])
        XCTAssertGreaterThan(route.points.count, 2)
        XCTAssertEqual(route.points.first!.latitude, a.latitude, accuracy: 1e-4)
        XCTAssertEqual(route.points.last!.latitude, c.latitude, accuracy: 1e-4)
        XCTAssertTrue(route.fallbackLegs.isEmpty)
        XCTAssertGreaterThan(route.distanceMeters, 900)
    }

    func testPointsAreSpacedByRequestedSpeed() {
        // 36 km/h = 10 m/s → consecutive points about 10 m apart on a straight line.
        let sampled = RouteCalculator.samplePolylineDynamically([a, c], baseSpeedKmH: 36, Rng(seed: 1))
        let gaps = speeds(sampled).dropLast()
        XCTAssertTrue(gaps.allSatisfy { (9.0...11.0).contains($0) }, "\(gaps)")
    }

    func testWaitsAreHoldsNotRepeatedPoints() async throws {
        let route = try await RouteCalculator.calculateComplexRoute([
            Waypoint(location: a, waitTimeSeconds: 30, modeToNext: .simpleLine),
            Waypoint(location: b, waitTimeSeconds: 3 * 3600, modeToNext: .simpleLine),
            Waypoint(location: c, waitTimeSeconds: 600),
        ])
        // A 3-hour wait must not add 10,800 points.
        XCTAssertLessThan(route.points.count, 1000)
        XCTAssertEqual(route.holdsAtIndex[0], 30)
        let bIndex = try XCTUnwrap(route.holdsAtIndex.first { $0.value == 3 * 3600 }?.key)
        XCTAssertEqual(route.points[bIndex].latitude, b.latitude, accuracy: 1e-6)
        // The destination's wait is ignored: playback holds there anyway.
        XCTAssertNil(route.holdsAtIndex[route.points.count - 1])
        XCTAssertEqual(route.durationSeconds, route.points.count + 30 + 3 * 3600)
    }

    func testWaitIsCappedAt24Hours() async throws {
        let route = try await RouteCalculator.calculateComplexRoute([
            Waypoint(location: a, waitTimeSeconds: 999 * 3600, modeToNext: .simpleLine),
            Waypoint(location: c),
        ])
        XCTAssertEqual(route.holdsAtIndex[0], Waypoint.maxWaitSeconds)
    }

    func testFailedRoutingFallsBackToAStraightLine() async throws {
        let route = try await RouteCalculator.calculateComplexRoute([
            Waypoint(location: a, modeToNext: .carRide),
            Waypoint(location: c),
        ])
        XCTAssertEqual(route.fallbackLegs, [0])
        XCTAssertEqual(route.points.last!.latitude, c.latitude, accuracy: 1e-6)
    }

    func testSmartDriveAndSmartWalkReachDestination() async throws {
        for mode in [RouteMode.simpleLine, .walking] {
            RouteCalculator.putInCache(RouteCalculator.cacheKey(a, c, mode), RoutePolyline(points: [a, b, c]))
            let route = try await RouteCalculator.calculateComplexRoute(
                [Waypoint(location: a, modeToNext: mode, isSmartDrive: true), Waypoint(location: c)],
                isSmartDrive: true
            )
            XCTAssertEqual(route.points.first!.latitude, a.latitude, accuracy: 1e-4)
            XCTAssertEqual(route.points.last!.latitude, c.latitude, accuracy: 1e-4)
        }
    }

    func testSmartDriveUsesRoutedSpeeds() {
        // A long straight road with an OSRM speed of 25 m/s (90 km/h).
        let start = LatLng(40.0, -3.0)
        let end = LatLng(40.0, -2.9) // ~8.5 km
        for seed in 0..<5 {
            let sampled = RouteCalculator.sampleSmartPolyline([start, end], mode: .carRide, speedsMps: [25], random: Rng(seed: UInt64(seed)))
            let cruising = Array(speeds(sampled).dropFirst(30).prefix(50))
            let average = cruising.reduce(0, +) / Double(cruising.count)
            XCTAssertTrue((22.5...28.0).contains(average), "seed \(seed): \(average)")
        }
    }

    func testCachedRouteIsReused() async {
        let cached = RoutePolyline(points: [a, b, c])
        RouteCalculator.putInCache(RouteCalculator.cacheKey(a, c, .carRide), cached)
        let fetched = await RouteCalculator.fetchPolyline(a, c, .carRide)
        XCTAssertEqual(fetched, cached)
    }

    func testCacheKeyRoundsToFiveDecimals() {
        let key = RouteCalculator.cacheKey(LatLng(37.7749281, -122.4194182), LatLng(37.7849219, -122.4094111), .carRide)
        XCTAssertEqual(key, "CAR_RIDE_37.77493_-122.41942_37.78492_-122.40941")
    }

    func testDecodePolyline() {
        let decoded = RouteCalculator.decodePolyline("_p~iF~ps|U_ulLnnqC_mqNvxq`@")
        XCTAssertEqual(decoded.count, 3)
        XCTAssertEqual(decoded[0].latitude, 38.5, accuracy: 0.001)
        XCTAssertEqual(decoded[0].longitude, -120.2, accuracy: 0.001)
        XCTAssertEqual(decoded[2].latitude, 43.252, accuracy: 0.001)
        XCTAssertEqual(decoded[2].longitude, -126.453, accuracy: 0.001)
    }

    func testParsesOsrmResponseWithSpeeds() throws {
        let json = #"{"code":"Ok","routes":[{"geometry":"_p~iF~ps|U_ulLnnqC_mqNvxq`@","legs":[{"annotation":{"speed":[10.5, 20]}}]}]}"#
        let parsed = try XCTUnwrap(RouteCalculator.parseOsrmResponse(Data(json.utf8)))
        XCTAssertEqual(parsed.points.count, 3)
        XCTAssertEqual(parsed.speedsMps, [10.5, 20.0])
    }

    func testIgnoresMismatchedOsrmSpeeds() throws {
        let json = #"{"code":"Ok","routes":[{"geometry":"_p~iF~ps|U_ulLnnqC_mqNvxq`@","legs":[{"annotation":{"speed":[10.5]}}]}]}"#
        XCTAssertNil(try XCTUnwrap(RouteCalculator.parseOsrmResponse(Data(json.utf8))).speedsMps)
    }

    func testRejectsOsrmErrorResponse() {
        XCTAssertNil(RouteCalculator.parseOsrmResponse(Data(#"{"code":"NoRoute","routes":[]}"#.utf8)))
    }

    func testParsesJunctionsFromOsrmSteps() throws {
        let json = #"""
        {"legs":[{"steps":[
          {"maneuver":{"type":"depart","location":[-3.0,40.0]},
           "intersections":[{"location":[-3.0,40.0],"bearings":[90]},
                            {"location":[-2.999,40.0],"bearings":[0,90,180,270]}]},
          {"maneuver":{"type":"turn","modifier":"left","location":[-2.998,40.0]},
           "intersections":[{"location":[-2.998,40.0],"bearings":[0,90,270]}]},
          {"maneuver":{"type":"roundabout","location":[-2.998,40.001]},
           "intersections":[{"location":[-2.998,40.001],"bearings":[0,180]},
                            {"location":[-2.998,40.0012],"bearings":[0,90,180]}]},
          {"maneuver":{"type":"arrive","location":[-2.997,40.002]},
           "intersections":[{"location":[-2.997,40]}]}
        ]}]}
        """#
        let route = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let nodes = RouteCalculator.parseNodes(route)
        XCTAssertEqual(nodes.map(\.kind), [.crossing, .turn, .roundabout])
        XCTAssertEqual(nodes[0].branches, 4)
    }

    func testLongRouteSamplingIsFast() {
        // ~5,000-node polyline: sampling used to rescan from the start each second.
        let poly = (0..<5000).map { i in LatLng(40.0 + Double(i) * 0.0002, -3.0 + Double(i % 2) * 0.0001) }
        let started = Date()
        _ = RouteCalculator.sampleSmartPolyline(poly, mode: .carRide, random: Rng(seed: 1))
        _ = MotionSimulator.walk(RoutePolyline(points: poly), Rng(seed: 2))
        XCTAssertLessThan(Date().timeIntervalSince(started), 10, "debug builds are slow, but not this slow")
    }
}

final class MotionSimulatorTests: XCTestCase {
    private func speeds(_ track: [LatLng]) -> [Double] {
        zip(track, track.dropFirst()).map { Geo.distanceMeters($0, $1) }
    }

    /// 600 m east, then a 90° corner, then 600 m north.
    let corner = LatLng(40.0, -3.0)
    lazy var lShape = [
        LatLng(40.0, -3.0 - 600 / 85_200.0),
        corner,
        LatLng(40.0 + 600 / 111_320.0, -3.0),
    ]

    func testCarAccelerationAndBrakingStayPhysical() {
        for seed in 0..<10 {
            let track = MotionSimulator.drive(RoutePolyline(points: lShape, speedsMps: [15, 15]), Rng(seed: UInt64(seed)))
            let v = Array(speeds(track).dropLast()) // last step snaps onto the destination
            let maxChange = zip(v, v.dropFirst()).map { abs($1 - $0) }.max()!
            XCTAssertLessThanOrEqual(maxChange, 3.5, "seed \(seed)")
            XCTAssertLessThan(v.first!, 3.0, "starts from rest")
        }
    }

    func testCarSlowsDownForASharpCorner() {
        for seed in 0..<10 {
            let track = MotionSimulator.drive(RoutePolyline(points: lShape, speedsMps: [15, 15]), Rng(seed: UInt64(seed)))
            let v = speeds(track)
            let nearCorner = track.indices.filter { Geo.distanceMeters(track[$0], corner) < 8 }
            let cornerSpeed = nearCorner.compactMap { $0 < v.count ? v[$0] : nil }.min() ?? 0
            XCTAssertLessThan(cornerSpeed, 7.0, "seed \(seed)")
            XCTAssertGreaterThan(v.max()!, 13.0, "reaches road speed on the straight")
        }
    }

    func testCarOftenStopsAtAnEndOfRoadJunction() {
        let nodes = [RouteNode(location: corner, kind: .endOfRoad, branches: 3)]
        let stopped = (0..<20).filter { seed in
            let track = MotionSimulator.drive(RoutePolyline(points: lShape, speedsMps: [12, 12], nodes: nodes), Rng(seed: UInt64(seed)))
            let v = speeds(track)
            return track.indices.contains { i in i < v.count && v[i] < 0.01 && Geo.distanceMeters(track[i], corner) < 3 }
        }.count
        XCTAssertGreaterThanOrEqual(stopped, 12, "stopped in \(stopped) of 20 runs")
    }

    func testWalkingPaceIsHuman() {
        let straight = [LatLng(40.0, -3.0), LatLng(40.0, -3.0 + 1500 / 85_200.0)]
        for seed in 0..<10 {
            let track = MotionSimulator.walk(RoutePolyline(points: straight), Rng(seed: UInt64(seed)))
            let v = Array(speeds(track).dropLast())
            let moving = v.filter { $0 > 0.3 }
            let average = moving.reduce(0, +) / Double(moving.count)
            XCTAssertLessThan(v.max()!, 2.6, "seed \(seed)")
            XCTAssertTrue((1.0...1.7).contains(average), "seed \(seed): avg \(average)")
            XCTAssertEqual(track.last!.latitude, straight[1].latitude, accuracy: 1e-9)
        }
    }

    func testSmartLineCruisesAtTheChosenSpeed() {
        let a = LatLng(40.0, -3.0)
        let b = LatLng(40.0, -2.95)
        let track = MotionSimulator.line([a, b], cruiseKmH: 36, Rng(seed: 1))
        let cruise = Array(speeds(track).dropFirst(15).dropLast(15))
        let average = cruise.reduce(0, +) / Double(cruise.count)
        XCTAssertTrue((9.3...10.7).contains(average), "\(average)")
        XCTAssertEqual(track.last!.longitude, b.longitude, accuracy: 1e-9)
    }

    func testRollingThroughAStopKeepsSomeSpeed() {
        let track = MotionSimulator.line([LatLng(40.0, -3.0), LatLng(40.0, -2.99)], cruiseKmH: 50, Rng(seed: 3), startSpeedMps: 0, endSpeedMps: 5)
        let last = speeds(track).dropLast().last!
        XCTAssertTrue((3.0...8.0).contains(last), "arrives at \(last) m/s")
    }
}
