import AlibiCore
import SwiftUI

/// Stops and the legs between them. Each leg can be driven, walked or a straight line, with
/// its own speed and "smart" (realistic) pacing.
struct RouteEditor: View {
    @Environment(SpooferModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.waypoints.isEmpty {
                Hint(text: String(localized: "Tap the map or search to add stops. Add at least two."))
            }

            ForEach(Array(model.waypoints.enumerated()), id: \.element.id) { index, waypoint in
                StopRow(index: index, waypoint: waypoint, isLast: index == model.waypoints.count - 1)
                if index < model.waypoints.count - 1 {
                    LegRow(index: index, waypoint: waypoint)
                }
            }

            if model.waypoints.count >= 2 {
                Toggle(isOn: Binding(get: { model.isGlobalSmart }, set: { model.setGlobalSmart($0) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Smart pace")
                        Text("Speeds adapt to the road instead of staying fixed")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                summary
                HStack {
                    Button(role: .destructive) {
                        model.clearRoute()
                    } label: {
                        Label("Clear", systemImage: "trash")
                    }
                    .buttonStyle(.bordered)
                    Button {
                        model.startRoute()
                    } label: {
                        Label("Start route", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canStartRoute)
                }
                .controlSize(.large)
            }
        }
    }

    @ViewBuilder
    private var summary: some View {
        if model.isCalculatingRoute {
            HStack(spacing: 8) {
                ProgressView()
                Text("Calculating route…").font(.callout).foregroundStyle(.secondary)
            }
        } else if model.routeError {
            HStack {
                Text("Couldn't calculate the route.").font(.callout)
                Button("Retry") { model.retryRoute() }
            }
        } else if !model.route.isEmpty {
            Text("\(Format.distance(model.route.distanceMeters)) · about \(Format.duration(model.route.durationSeconds))")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}

private struct StopRow: View {
    @Environment(SpooferModel.self) private var model
    let index: Int
    let waypoint: Waypoint
    let isLast: Bool

    var body: some View {
        HStack(spacing: 10) {
            StopBadge(number: index + 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(waypoint.label ?? Format.coordinate(waypoint.location))
                    .font(.subheadline)
                    .lineLimit(1)
                if waypoint.waitTimeSeconds > 0 && !isLast {
                    Label(Format.duration(waypoint.waitTimeSeconds), systemImage: "hourglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Menu {
                if !isLast {
                    Menu {
                        ForEach(Self.waitChoices, id: \.self) { seconds in
                            Button(seconds == 0 ? String(localized: "No wait") : Format.duration(seconds)) {
                                model.setWait(index, seconds: seconds)
                            }
                        }
                    } label: {
                        Label("Wait here", systemImage: "hourglass")
                    }
                }
                if index > 0 {
                    Button {
                        model.moveWaypoint(from: index, to: index - 1)
                    } label: {
                        Label("Move up", systemImage: "arrow.up")
                    }
                }
                if !isLast {
                    Button {
                        model.moveWaypoint(from: index, to: index + 1)
                    } label: {
                        Label("Move down", systemImage: "arrow.down")
                    }
                }
                Button(role: .destructive) {
                    model.removeWaypoint(at: index)
                } label: {
                    Label("Remove stop", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis.circle").imageScale(.large)
            }
            .accessibilityLabel(Text("Stop options"))
        }
    }

    static let waitChoices = [0, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200]
}

private struct LegRow: View {
    @Environment(SpooferModel.self) private var model
    let index: Int
    let waypoint: Waypoint
    /// Local value while dragging; the model (and a new OSRM request) only sees the release.
    @State private var dragSpeed: Double?

    var body: some View {
        let mode = waypoint.modeToNext
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Picker("Travel", selection: Binding(get: { mode }, set: { model.setLegMode(index, $0) })) {
                    Label("Car", systemImage: "car.fill").tag(RouteMode.carRide)
                    Label("Walk", systemImage: "figure.walk").tag(RouteMode.walking)
                    Label("Line", systemImage: "line.diagonal").tag(RouteMode.simpleLine)
                }
                .labelsHidden()
                .pickerStyle(.menu)
                Spacer()
                if !model.isGlobalSmart {
                    Toggle(
                        "Smart",
                        isOn: Binding(get: { waypoint.isSmartDrive }, set: { model.setLegSmart(index, $0) })
                    )
                    .toggleStyle(.button)
                    .font(.caption)
                }
            }
            if showsSpeed {
                HStack {
                    Slider(
                        value: Binding(get: { dragSpeed ?? waypoint.speedKmHToNext }, set: { dragSpeed = $0 }),
                        in: mode.minSpeedKmH...mode.maxSpeedKmH,
                        step: 1
                    ) { editing in
                        if !editing, let v = dragSpeed {
                            model.setLegSpeed(index, v)
                            dragSpeed = nil
                        }
                    }
                    Text("\(Int((dragSpeed ?? waypoint.speedKmHToNext).rounded())) km/h")
                        .font(.caption.monospacedDigit())
                        .frame(width: 64, alignment: .trailing)
                }
            }
        }
        .padding(.leading, 34)
        .padding(.vertical, 2)
        .overlay(alignment: .leading) {
            Rectangle().fill(.indigo.opacity(0.4)).frame(width: 2).padding(.leading, 11)
        }
    }

    /// Smart driving and walking set their own pace from the road; the slider only matters otherwise.
    private var showsSpeed: Bool {
        let smart = model.isGlobalSmart || waypoint.isSmartDrive
        return !smart || waypoint.modeToNext == .simpleLine
    }
}
