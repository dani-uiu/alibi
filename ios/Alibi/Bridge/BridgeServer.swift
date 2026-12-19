import AlibiCore
import Foundation
import Network

/// The app's end of the bridge link.
///
/// iOS doesn't let an app fake its own location, so a small computer on the USB cable (a
/// Raspberry Pi or a laptop running `alibi-bridge`) does it through Apple's developer
/// location-simulation service. That computer connects *into* the phone over usbmux, which
/// lands on the phone's loopback interface, so we listen on 127.0.0.1 only: nothing on Wi-Fi
/// can reach this port, and iOS doesn't ask for Local Network permission.
@MainActor
@Observable
final class BridgeServer {
    enum Link: Equatable {
        case starting
        case waiting
        case connected
        case failed(String)
    }

    struct Issue: Equatable {
        var code: BridgeProtocol.ErrorCode
        var message: String
    }

    private(set) var link: Link = .starting
    private(set) var bridgeVersion: String? = nil
    private(set) var device: BridgeProtocol.Device? = nil
    /// The bridge has paired with this iPhone and can simulate its location.
    private(set) var deviceReady = false
    /// Last state the bridge reported. It keeps playing while we're disconnected.
    private(set) var state = BridgeProtocol.State()
    private(set) var issue: Issue? = nil
    /// Called on the main actor whenever a bridge connects (after our hello).
    @ObservationIgnored var onConnected: (() -> Void)? = nil
    @ObservationIgnored private var listener: NWListener? = nil
    @ObservationIgnored private var connection: NWConnection? = nil
    @ObservationIgnored private var lineBuffer = BridgeProtocol.LineBuffer()
    @ObservationIgnored private let queue = DispatchQueue(label: "com.alibi.bridge")

    static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    var isConnected: Bool { link == .connected }

    // MARK: - Listening

    func start() {
        guard listener == nil else { return }
        do {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            parameters.requiredLocalEndpoint = .hostPort(
                host: .ipv4(.loopback),
                port: NWEndpoint.Port(rawValue: BridgeProtocol.port)!
            )
            let listener = try NWListener(using: parameters)
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in self?.accept(connection) }
            }
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in self?.listenerChanged(state) }
            }
            self.listener = listener
            listener.start(queue: queue)
        } catch {
            link = .failed(error.localizedDescription)
        }
    }

    /// iOS can tear sockets down while the app is suspended; call when the app becomes active.
    func restartIfNeeded() {
        if case .failed = link {
            listener?.cancel()
            listener = nil
            start()
        } else if listener == nil {
            start()
        }
    }

    private func listenerChanged(_ state: NWListener.State) {
        switch state {
        case .ready:
            if connection == nil { link = .waiting }
        case let .failed(error):
            link = .failed(error.localizedDescription)
            listener?.cancel()
            listener = nil
        case .cancelled:
            listener = nil
        default:
            break
        }
    }

    // MARK: - Connection

    private func accept(_ new: NWConnection) {
        // Newest wins: a bridge that reconnects replaces its own stale connection.
        connection?.cancel()
        connection = new
        lineBuffer = .init()
        new.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in self?.connectionChanged(new, state) }
        }
        new.start(queue: queue)
        receive(on: new)
    }

    private func connectionChanged(_ conn: NWConnection, _ state: NWConnection.State) {
        guard conn === connection else { return }
        switch state {
        case .ready:
            link = .connected
            send(.hello(appVersion: Self.appVersion))
            onConnected?()
        case .failed, .cancelled:
            closed(conn)
        default:
            break
        }
    }

    private nonisolated func receive(on conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self, conn === self.connection else { return }
                if let data, !data.isEmpty {
                    for line in self.lineBuffer.append(data) { self.handle(line) }
                }
                if isComplete || error != nil {
                    self.closed(conn)
                } else {
                    self.receive(on: conn)
                }
            }
        }
    }

    private func closed(_ conn: NWConnection) {
        guard conn === connection else { return }
        conn.stateUpdateHandler = nil // the handler captures the connection; break the cycle
        conn.cancel()
        connection = nil
        deviceReady = false
        if listener != nil { link = .waiting }
    }

    func send(_ command: BridgeProtocol.Command) {
        guard let connection, link == .connected else { return }
        connection.send(content: BridgeProtocol.encode(command), completion: .contentProcessed { _ in })
    }

    // MARK: - Messages from the bridge

    private func handle(_ line: Data) {
        guard let event = BridgeProtocol.decode(line) else { return }
        switch event {
        case let .hello(version, protocolVersion):
            bridgeVersion = version
            if protocolVersion != BridgeProtocol.version {
                issue = Issue(
                    code: .badRequest,
                    message: String(localized: "The bridge speaks a different protocol version. Update the app and the bridge.")
                )
            }
        case let .device(device, _):
            self.device = device
            deviceReady = true
            if let code = issue?.code, Self.deviceSetupCodes.contains(code) { issue = nil }
        case let .state(state):
            self.state = state
        case let .error(code, message):
            issue = Issue(code: code, message: message)
            if Self.deviceSetupCodes.contains(code) { deviceReady = false }
        case .pong:
            break
        }
    }

    func dismissIssue() { issue = nil }

    private static let deviceSetupCodes: Set<BridgeProtocol.ErrorCode> = [
        .deviceNotFound, .notPaired, .developerModeOff, .ddiMountFailed, .tunnelFailed,
    ]
}
