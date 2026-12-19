import XCTest
@testable import AlibiCore

final class CoordinateParserTests: XCTestCase {
    private func assertParses(_ input: String, _ lat: Double, _ lng: Double, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(CoordinateParser.parse(input), LatLng(lat, lng), "parsing '\(input)'", file: file, line: line)
    }

    func testDotDecimals() {
        assertParses("19.4326, -99.1332", 19.4326, -99.1332)
        assertParses("19.4326,-99.1332", 19.4326, -99.1332)
        assertParses("19.4326 -99.1332", 19.4326, -99.1332)
        assertParses("  -33.8688 ; 151.2093 ", -33.8688, 151.2093)
        assertParses("+40.4168, -3.7038", 40.4168, -3.7038)
    }

    func testCommaDecimals() {
        assertParses("19,4326; -99,1332", 19.4326, -99.1332)
        assertParses("19,4326 -99,1332", 19.4326, -99.1332)
    }

    func testMapLinks() {
        assertParses("https://www.google.com/maps/@19.4326,-99.1332,15z", 19.4326, -99.1332)
        assertParses("https://maps.google.com/?q=19.4326,-99.1332", 19.4326, -99.1332)
        assertParses("https://maps.google.com/?q=19.4326%2C-99.1332", 19.4326, -99.1332)
        assertParses("geo:19.4326,-99.1332?z=12", 19.4326, -99.1332)
        assertParses("https://maps.apple.com/?ll=19.4326,-99.1332&q=Pin", 19.4326, -99.1332)
    }

    func testRejectsNonCoordinates() {
        XCTAssertNil(CoordinateParser.parse("Starbucks Reforma"))
        XCTAssertNil(CoordinateParser.parse("123 Main Street"))
        XCTAssertNil(CoordinateParser.parse(""))
        XCTAssertNil(CoordinateParser.parse("19.4326"))
    }

    func testRejectsOutOfRange() {
        XCTAssertNil(CoordinateParser.parse("91.0, 10.0"))
        XCTAssertNil(CoordinateParser.parse("10.0, 181.0"))
        XCTAssertNil(CoordinateParser.parse("999, 999"))
    }

    func testParsesSingleNumbersWithEitherDecimalMark() {
        XCTAssertEqual(CoordinateParser.parseNumber("19,43")!, 19.43, accuracy: 1e-9)
        XCTAssertEqual(CoordinateParser.parseNumber(" -99.13 ")!, -99.13, accuracy: 1e-9)
        XCTAssertNil(CoordinateParser.parseNumber("abc"))
    }
}

final class PlaceSearchTests: XCTestCase {
    override func tearDown() { Http.stub = nil }

    func testParsesPhotonFeatures() throws {
        let json = #"""
        {"features":[
          {"geometry":{"coordinates":[-99.1332,19.4326]},
           "properties":{"name":"Zócalo","city":"Ciudad de México","country":"México","type":"house"}},
          {"geometry":{"coordinates":[-3.7038,40.4168]},
           "properties":{"street":"Calle Mayor","housenumber":"1","city":"Madrid","type":"house"}},
          {"geometry":{"coordinates":[500,500]},"properties":{"name":"Broken"}}
        ]}
        """#
        let places = try XCTUnwrap(PlaceSearch.parsePhoton(Data(json.utf8)))
        XCTAssertEqual(places.count, 2)
        XCTAssertEqual(places[0].primaryText, "Zócalo")
        XCTAssertEqual(places[0].secondaryText, "Ciudad de México, México")
        XCTAssertEqual(places[1].primaryText, "Calle Mayor 1")
        XCTAssertEqual(places[1].kind, .address)
    }

    func testParsesNominatimResults() throws {
        let json = #"""
        [{"lat":"40.4168","lon":"-3.7038","name":"Puerta del Sol","addresstype":"square",
          "display_name":"Puerta del Sol, Madrid, España",
          "address":{"city":"Madrid","state":"Comunidad de Madrid","country":"España"}},
         {"lat":"x","lon":"1"}]
        """#
        let places = try XCTUnwrap(PlaceSearch.parseNominatim(Data(json.utf8)))
        XCTAssertEqual(places.count, 1)
        XCTAssertEqual(places[0].primaryText, "Puerta del Sol")
        XCTAssertEqual(places[0].secondaryText, "Madrid, Comunidad de Madrid, España")
    }

    func testBadJsonReturnsNil() {
        XCTAssertNil(PlaceSearch.parsePhoton(Data("nope".utf8)))
        XCTAssertNil(PlaceSearch.parseNominatim(Data("{}".utf8)))
    }

    func testCoordinatesResolveWithoutNetwork() async {
        Http.stub = { url in XCTFail("unexpected request to \(url)"); return .failed(.offline) }
        guard case let .results(places) = await PlaceSearch.autocomplete("19.4326, -99.1332", near: nil) else {
            return XCTFail("expected results")
        }
        XCTAssertEqual(places.first?.kind, .coordinate)
        XCTAssertEqual(places.first?.primaryText, "19.432600, -99.133200")
    }

    func testShortQueriesDontHitTheNetwork() async {
        Http.stub = { url in XCTFail("unexpected request to \(url)"); return .failed(.offline) }
        guard case let .results(places) = await PlaceSearch.autocomplete("ab", near: nil) else {
            return XCTFail("expected results")
        }
        XCTAssertTrue(places.isEmpty)
    }
}

final class BridgeProtocolTests: XCTestCase {
    private func json(_ data: Data) throws -> [String: Any] {
        XCTAssertEqual(data.last, 0x0A, "each message ends with a newline")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data.dropLast()) as? [String: Any])
    }

    func testEncodesRouteAsFlatPointsAndSortedHolds() throws {
        let route = SimulatedRoute(
            points: [LatLng(19.43260001, -99.1332), LatLng(19.4327, -99.1333), LatLng(19.4328, -99.1334)],
            holdsAtIndex: [2: 5, 0: 30]
        )
        let o = try json(BridgeProtocol.encode(.route(route)))
        XCTAssertEqual(o["type"] as? String, "route")
        let points = try XCTUnwrap(JSONNumbers.doubles(o["points"]))
        XCTAssertEqual(points.count, 6)
        XCTAssertEqual(points[0], 19.4326, accuracy: 1e-9)
        let holds = try XCTUnwrap(o["holds"] as? [[Any]]).map { $0.compactMap(JSONNumbers.double) }
        XCTAssertEqual(holds, [[0, 30], [2, 5]])
    }

    func testEncodesWanderAndTeleport() throws {
        let w = try json(BridgeProtocol.encode(.wander(WanderZone(center: LatLng(1, 2), radiusM: 35, style: .store))))
        XCTAssertEqual(w["style"] as? String, "STORE")
        XCTAssertEqual(JSONNumbers.double(w["radius"]), 35)
        let t = try json(BridgeProtocol.encode(.teleport(LatLng(19.5, -99.25))))
        XCTAssertEqual(JSONNumbers.double(t["lat"]), 19.5)
        XCTAssertEqual(JSONNumbers.double(t["lng"]), -99.25)
        let h = try json(BridgeProtocol.encode(.hello(appVersion: "0.1")))
        XCTAssertEqual(JSONNumbers.double(h["protocol"]), Double(BridgeProtocol.version))
    }

    func testDecodesStateFromBridge() {
        // Exactly what bridge/alibi_bridge/player.py State.to_json() sends.
        let line = #"{"type":"state","running":true,"phase":"WAITING","index":3,"total":11,"secondsRemaining":40,"waitSecondsRemaining":7,"speedKmH":0.0,"elapsedSeconds":0,"lingering":false,"error":null,"lat":19.4326,"lng":-99.1332}"#
        guard case let .state(s) = BridgeProtocol.decode(Data(line.utf8)) else { return XCTFail("not a state") }
        XCTAssertTrue(s.running)
        XCTAssertEqual(s.phase, .waiting)
        XCTAssertEqual(s.location, LatLng(19.4326, -99.1332))
        XCTAssertEqual(s.waitSecondsRemaining, 7)
        XCTAssertEqual(s.progress, 0.3, accuracy: 1e-9)
        XCTAssertNil(s.error)
    }

    func testDecodesErrorsHelloAndUnknown() {
        XCTAssertEqual(
            BridgeProtocol.decode(Data(#"{"type":"error","code":"DEVELOPER_MODE_OFF","message":"turn it on"}"#.utf8)),
            .error(.developerModeOff, message: "turn it on")
        )
        XCTAssertEqual(
            BridgeProtocol.decode(Data(#"{"type":"error","code":"SOMETHING_NEW","message":""}"#.utf8)),
            .error(.other, message: "")
        )
        XCTAssertEqual(
            BridgeProtocol.decode(Data(#"{"type":"hello","bridge":"0.1.0","protocol":1}"#.utf8)),
            .hello(bridgeVersion: "0.1.0", protocolVersion: 1)
        )
        XCTAssertNil(BridgeProtocol.decode(Data(#"{"type":"future-thing"}"#.utf8)))
        XCTAssertNil(BridgeProtocol.decode(Data("garbage".utf8)))
    }

    func testLineBufferSplitsAcrossChunks() {
        var buffer = BridgeProtocol.LineBuffer()
        XCTAssertEqual(buffer.append(Data("{\"a\":1}\n{\"b\"".utf8)), [Data("{\"a\":1}".utf8)])
        XCTAssertEqual(buffer.append(Data(":2}\n\n".utf8)), [Data("{\"b\":2}".utf8)])
    }
}
