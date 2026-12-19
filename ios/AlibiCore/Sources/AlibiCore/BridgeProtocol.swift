import Foundation

/// The app <-> bridge wire protocol: newline-delimited JSON over one TCP stream.
///
/// The app listens on `port` (loopback only); the bridge (a Raspberry Pi or a computer, on the
/// other end of the USB cable) connects in through usbmux. Keep this file in step with
/// `bridge/alibi_bridge/protocol.py` and `docs/bridge-protocol.md`.
public enum BridgeProtocol {
    public static let version = 1
    public static let port: UInt16 = 47800

    // MARK: - App -> bridge

    public enum Command: Equatable, Sendable {
        case hello(appVersion: String)
        case teleport(LatLng)
        case route(SimulatedRoute)
        case wander(WanderZone)
        case stop
        case settings(gpsNoise: Bool)
        case ping
    }

    /// One JSON line, including the trailing newline.
    public static func encode(_ command: Command) -> Data {
        var object: [String: Any]
        switch command {
        case let .hello(appVersion):
            object = ["type": "hello", "app": "Alibi iOS", "version": appVersion, "protocol": version]
        case let .teleport(p):
            object = ["type": "teleport", "lat": p.latitude, "lng": p.longitude]
        case let .route(route):
            var flat: [Double] = []
            flat.reserveCapacity(route.points.count * 2)
            for p in route.points {
                // 7 decimals is ~1 cm: plenty, and keeps long routes small.
                flat.append(round7(p.latitude))
                flat.append(round7(p.longitude))
            }
            let holds = route.holdsAtIndex.keys.sorted().map { [$0, route.holdsAtIndex[$0]!] }
            object = ["type": "route", "points": flat, "holds": holds]
        case let .wander(zone):
            object = [
                "type": "wander", "lat": zone.center.latitude, "lng": zone.center.longitude,
                "radius": zone.radiusM, "style": zone.style.rawValue,
            ]
        case .stop:
            object = ["type": "stop"]
        case let .settings(gpsNoise):
            object = ["type": "settings", "gpsNoise": gpsNoise]
        case .ping:
            object = ["type": "ping"]
        }
        var data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        data.append(0x0A)
        return data
    }

    private static func round7(_ v: Double) -> Double { (v * 1e7).rounded() / 1e7 }

    // MARK: - Bridge -> app

    public enum Phase: String, Sendable {
        case idle = "IDLE", pinned = "PINNED", moving = "MOVING", waiting = "WAITING"
        case arrived = "ARRIVED", wandering = "WANDERING"
    }

    /// Error codes the bridge reports. Unknown codes decode as `.other`.
    public enum ErrorCode: String, Sendable {
        case deviceNotFound = "DEVICE_NOT_FOUND"
        case notPaired = "NOT_PAIRED"
        case developerModeOff = "DEVELOPER_MODE_OFF"
        case ddiMountFailed = "DDI_MOUNT_FAILED"
        case tunnelFailed = "TUNNEL_FAILED"
        case deviceLost = "DEVICE_LOST"
        case badRequest = "BAD_REQUEST"
        case other = "OTHER"
    }

    public struct Device: Equatable, Sendable {
        public var name: String?
        public var iosVersion: String?
        public var model: String?
    }

    public struct State: Equatable, Sendable {
        public var running = false
        public var phase: Phase = .idle
        public var location: LatLng?
        public var index = 0
        public var total = 0
        public var secondsRemaining = 0
        public var waitSecondsRemaining = 0
        public var speedKmH = 0.0
        public var elapsedSeconds = 0
        public var lingering = false
        public var wander: WanderZone?
        public var error: ErrorCode?

        public init() {}

        public var progress: Double {
            total <= 1 ? 0 : min(max(Double(index) / Double(total - 1), 0), 1)
        }
    }

    public enum Event: Equatable, Sendable {
        case hello(bridgeVersion: String, protocolVersion: Int)
        case device(Device?, backend: String)
        case state(State)
        case error(ErrorCode, message: String)
        case pong
    }

    /// Decodes one line from the bridge; nil for anything unrecognised (forward compatible).
    public static func decode(_ line: Data) -> Event? {
        guard let o = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let type = o["type"] as? String else { return nil }
        switch type {
        case "hello":
            return .hello(bridgeVersion: o["bridge"] as? String ?? "?", protocolVersion: int(o["protocol"]) ?? 0)
        case "device":
            var device: Device?
            if let d = o["device"] as? [String: Any] {
                device = Device(name: d["name"] as? String, iosVersion: d["ios"] as? String, model: d["model"] as? String)
            }
            return .device(device, backend: o["backend"] as? String ?? "none")
        case "state":
            var s = State()
            s.running = o["running"] as? Bool ?? false
            s.phase = Phase(rawValue: o["phase"] as? String ?? "") ?? .idle
            if let lat = JSONNumbers.double(o["lat"]), let lng = JSONNumbers.double(o["lng"]) {
                s.location = LatLng(lat, lng)
            }
            s.index = int(o["index"]) ?? 0
            s.total = int(o["total"]) ?? 0
            s.secondsRemaining = int(o["secondsRemaining"]) ?? 0
            s.waitSecondsRemaining = int(o["waitSecondsRemaining"]) ?? 0
            s.speedKmH = JSONNumbers.double(o["speedKmH"]) ?? 0
            s.elapsedSeconds = int(o["elapsedSeconds"]) ?? 0
            s.lingering = o["lingering"] as? Bool ?? false
            if let w = o["wander"] as? [String: Any],
               let lat = JSONNumbers.double(w["lat"]), let lng = JSONNumbers.double(w["lng"]),
               let radius = JSONNumbers.double(w["radius"]),
               let style = WanderStyle(rawValue: w["style"] as? String ?? "") {
                s.wander = WanderZone(center: LatLng(lat, lng), radiusM: radius, style: style)
            }
            if let code = o["error"] as? String { s.error = ErrorCode(rawValue: code) ?? .other }
            return .state(s)
        case "error":
            let code = ErrorCode(rawValue: o["code"] as? String ?? "") ?? .other
            return .error(code, message: o["message"] as? String ?? "")
        case "pong":
            return .pong
        default:
            return nil
        }
    }

    private static func int(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        return JSONNumbers.double(value).map { Int($0) }
    }

    /// Splits a byte stream into lines. Feed it whatever arrives; it returns complete lines.
    public struct LineBuffer {
        private var buffer = Data()
        public static let maxLine = 1 << 20

        public init() {}

        public mutating func append(_ data: Data) -> [Data] {
            buffer.append(data)
            var lines: [Data] = []
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<newline]
                if !line.isEmpty { lines.append(Data(line)) }
                buffer.removeSubrange(buffer.startIndex...newline)
            }
            // A bridge never sends huge lines; drop garbage rather than grow forever.
            if buffer.count > Self.maxLine { buffer.removeAll() }
            return lines
        }
    }
}
