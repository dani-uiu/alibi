import AlibiCore
import SwiftUI

/// Bottom panel: bridge status, what's playing now, and the editor for the current mode.
struct ControlPanel: View {
    @Environment(SpooferModel.self) private var model
    @Binding var showSetup: Bool
    @State private var expanded = true

    var body: some View {
        VStack(spacing: 12) {
            Capsule()
                .fill(.secondary.opacity(0.5))
                .frame(width: 36, height: 5)
                .padding(.top, 6)
                .onTapGesture { withAnimation(.snappy) { expanded.toggle() } }
                .accessibilityLabel(expanded ? Text("Collapse panel") : Text("Expand panel"))

            BridgeStatusRow(showSetup: $showSetup)

            if model.isRunning {
                RunningCard()
            }

            if expanded {
                Picker("Mode", selection: Binding(get: { model.mode }, set: { model.mode = $0 })) {
                    Text("Teleport").tag(SpoofMode.teleport)
                    Text("Route").tag(SpoofMode.route)
                    Text("Wander").tag(SpoofMode.wander)
                }
                .pickerStyle(.segmented)

                ScrollView {
                    switch model.mode {
                    case .teleport: TeleportSection()
                    case .route: RouteEditor()
                    case .wander: WanderSection()
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 340)
            }
        }
        .padding(.horizontal)
        .padding(.bottom, 8)
        .background(.regularMaterial, in: UnevenRoundedRectangle(topLeadingRadius: 20, topTrailingRadius: 20))
    }
}

// MARK: - Status

struct BridgeStatusRow: View {
    @Environment(SpooferModel.self) private var model
    @Binding var showSetup: Bool

    var body: some View {
        let bridge = model.bridge
        HStack(spacing: 10) {
            Circle().fill(color).frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
            }
            Spacer(minLength: 0)
            if bridge.issue != nil {
                Button {
                    bridge.dismissIssue()
                } label: {
                    Image(systemName: "xmark").font(.caption)
                }
                .accessibilityLabel(Text("Dismiss"))
            } else if !bridge.isConnected {
                Button("Help") { showSetup = true }
                    .font(.subheadline)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var color: Color {
        let bridge = model.bridge
        if bridge.issue != nil { return .red }
        if bridge.isConnected && bridge.deviceReady { return .green }
        if bridge.isConnected { return .yellow }
        return .gray
    }

    private var title: String {
        let bridge = model.bridge
        if let issue = bridge.issue { return issueTitle(issue.code) }
        switch bridge.link {
        case .starting: return String(localized: "Starting…")
        case .waiting: return String(localized: "Waiting for the bridge")
        case .failed: return String(localized: "Can't listen for the bridge")
        case .connected:
            return bridge.deviceReady
                ? String(localized: "Bridge connected")
                : String(localized: "Bridge connected, preparing iPhone…")
        }
    }

    private var detail: String? {
        let bridge = model.bridge
        if let issue = bridge.issue { return issue.message.isEmpty ? nil : issue.message }
        switch bridge.link {
        case .waiting: return String(localized: "Plug in the Pi (or a computer running alibi-bridge).")
        case let .failed(why): return why
        case .connected:
            guard bridge.deviceReady, let device = bridge.device else { return nil }
            let name = device.name ?? "iPhone"
            return device.iosVersion.map { "\(name) · iOS \($0)" } ?? name
        case .starting: return nil
        }
    }

    private func issueTitle(_ code: BridgeProtocol.ErrorCode) -> String {
        switch code {
        case .deviceNotFound: String(localized: "The bridge can't see this iPhone")
        case .notPaired: String(localized: "Tap Trust on the iPhone")
        case .developerModeOff: String(localized: "Turn on Developer Mode")
        case .ddiMountFailed: String(localized: "Couldn't prepare developer tools")
        case .tunnelFailed: String(localized: "Couldn't open the developer connection")
        case .deviceLost: String(localized: "Lost the iPhone; retrying")
        case .badRequest, .other: String(localized: "Bridge problem")
        }
    }
}

struct RunningCard: View {
    @Environment(SpooferModel.self) private var model

    var body: some View {
        let s = model.spoofState
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(phaseText(s), systemImage: phaseIcon(s.phase))
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button(role: .destructive) {
                    model.stop()
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(!model.bridge.isConnected)
            }
            if s.total > 0 {
                ProgressView(value: s.progress)
                HStack {
                    Text(Format.duration(s.secondsRemaining))
                    Spacer()
                    Text("\(Int(s.speedKmH.rounded())) km/h")
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            } else if s.phase == .wandering {
                Text(Format.clock(s.elapsedSeconds))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if !model.bridge.isConnected {
                Text("The bridge keeps playing while it's disconnected.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(.indigo.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
    }

    private func phaseText(_ s: BridgeProtocol.State) -> String {
        switch s.phase {
        case .idle: String(localized: "Stopped")
        case .pinned: String(localized: "Holding a fixed location")
        case .moving: String(localized: "Following the route")
        case .waiting: String(localized: "Waiting at a stop · \(Format.clock(s.waitSecondsRemaining))")
        case .arrived: String(localized: "Arrived")
        case .wandering: s.lingering ? String(localized: "Wandering · staying put") : String(localized: "Wandering")
        }
    }

    private func phaseIcon(_ phase: BridgeProtocol.Phase) -> String {
        switch phase {
        case .idle: "stop.circle"
        case .pinned: "mappin.circle.fill"
        case .moving: "location.north.circle.fill"
        case .waiting: "hourglass.circle.fill"
        case .arrived: "flag.checkered.circle.fill"
        case .wandering: "figure.walk.circle.fill"
        }
    }
}

// MARK: - Teleport

struct TeleportSection: View {
    @Environment(SpooferModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let target = model.target {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.targetLabel ?? String(localized: "Dropped pin")).font(.headline)
                        Text(Format.coordinate(target))
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    Spacer()
                    Button {
                        model.clearTarget()
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .accessibilityLabel(Text("Clear"))
                }
                Button {
                    model.startTeleport()
                } label: {
                    Label("Teleport here", systemImage: "location.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            } else {
                Hint(text: String(localized: "Tap the map or search for a place to choose where the iPhone should be."))
            }
        }
    }
}

// MARK: - Wander

struct WanderSection: View {
    @Environment(SpooferModel.self) private var model
    @State private var radius: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Style", selection: Binding(get: { model.wanderStyle }, set: { model.setWanderStyle($0) })) {
                Text("Home").tag(WanderStyle.home)
                Text("Store").tag(WanderStyle.store)
                Text("Outdoors").tag(WanderStyle.outdoors)
            }
            .pickerStyle(.segmented)

            Text(styleDescription).font(.caption).foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 4) {
                Text("Area size: \(Int((radius ?? model.wanderRadiusM).rounded())) m").font(.subheadline)
                Slider(
                    value: Binding(get: { radius ?? model.wanderRadiusM }, set: { radius = $0 }),
                    in: Double(WanderStyle.minRadiusM)...Double(WanderStyle.maxRadiusM),
                    step: 1
                ) { editing in
                    if !editing, let r = radius {
                        model.wanderRadiusM = r
                        radius = nil
                    }
                }
            }

            if let center = model.wanderCenter {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.wanderLabel ?? String(localized: "Wander area")).font(.headline)
                        Text(Format.coordinate(center)).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        model.clearWanderCenter()
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .accessibilityLabel(Text("Clear"))
                }
                Button {
                    model.startWander()
                } label: {
                    Label("Wander here", systemImage: "figure.walk")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            } else {
                Hint(text: String(localized: "Tap the map or search to set the center of the area, then choose how to move around in it."))
            }
        }
    }

    private var styleDescription: String {
        switch model.wanderStyle {
        case .home: String(localized: "Moves between a few rooms and stays a while in each, like a normal day at home.")
        case .store: String(localized: "Walks up and down the aisles, stopping at shelves and now and then for longer.")
        case .outdoors: String(localized: "A relaxed stroll around the area with the occasional stop.")
        }
    }
}

struct Hint: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "hand.tap")
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
    }
}
