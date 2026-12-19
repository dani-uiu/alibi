import AlibiCore
import MapKit
import SwiftUI

struct ContentView: View {
    @Environment(SpooferModel.self) private var model
    @State private var camera: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var showSetup = false

    var body: some View {
        MapReader { proxy in
            Map(position: $camera) {
                UserAnnotation()
                mapContent
            }
            .mapControls {
                MapUserLocationButton()
                MapCompass()
                MapScaleView()
            }
            .onTapGesture(coordinateSpace: .local) { point in
                guard let c = proxy.convert(point, from: .local) else { return }
                model.selectPoint(LatLng(c))
            }
            .onMapCameraChange(frequency: .onEnd) { context in
                model.mapCenter = LatLng(context.region.center)
            }
        }
        .safeAreaInset(edge: .top) {
            SearchBar(showSetup: $showSetup)
                .padding(.horizontal)
        }
        .safeAreaInset(edge: .bottom) {
            ControlPanel(showSetup: $showSetup)
        }
        .overlay(alignment: .bottom) { toast }
        .sheet(isPresented: $showSetup) { SetupGuide() }
        .onChange(of: model.cameraRequest) { _, request in
            if let request { withAnimation { apply(request) } }
        }
    }

    @MapContentBuilder
    private var mapContent: some MapContent {
        if model.mode == .teleport {
            if let target = model.target {
                Marker(model.targetLabel ?? Format.coordinate(target), systemImage: "mappin", coordinate: target.coordinate)
                    .tint(.indigo)
            }
        } else if model.mode == .route {
            if model.route.points.count >= 2 {
                MapPolyline(coordinates: model.route.points.map(\.coordinate))
                    .stroke(.indigo, lineWidth: 5)
            }
            ForEach(Array(model.waypoints.enumerated()), id: \.element.id) { index, waypoint in
                Annotation(waypoint.label ?? "", coordinate: waypoint.location.coordinate) {
                    StopBadge(number: index + 1)
                }
            }
        } else {
            if let zone = model.wanderZone {
                MapCircle(center: zone.center.coordinate, radius: zone.radiusM)
                    .foregroundStyle(.indigo.opacity(0.15))
                    .stroke(.indigo, lineWidth: 2)
                Marker(model.wanderLabel ?? "", systemImage: "figure.walk", coordinate: zone.center.coordinate)
                    .tint(.indigo)
            }
        }
        // Where the bridge is putting the phone right now.
        if model.isRunning, let here = model.spoofState.location {
            Annotation("", coordinate: here.coordinate) {
                Circle()
                    .fill(.orange)
                    .stroke(.white, lineWidth: 3)
                    .frame(width: 18, height: 18)
                    .shadow(radius: 2)
            }
        }
    }

    @ViewBuilder
    private var toast: some View {
        if let text = model.toast {
            Text(text)
                .font(.callout)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .padding(.bottom, 8)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .onTapGesture { model.toast = nil }
        }
    }

    private func apply(_ request: CameraRequest) {
        switch request.kind {
        case let .center(p, meters):
            camera = .region(MKCoordinateRegion(center: p.coordinate, latitudinalMeters: meters, longitudinalMeters: meters))
        case let .zone(p, radius):
            let span = max(radius * 2.8, 60)
            camera = .region(MKCoordinateRegion(center: p.coordinate, latitudinalMeters: span, longitudinalMeters: span))
        case let .fit(points):
            guard let first = points.first else { return }
            var minLat = first.latitude, maxLat = first.latitude
            var minLng = first.longitude, maxLng = first.longitude
            for p in points {
                minLat = min(minLat, p.latitude); maxLat = max(maxLat, p.latitude)
                minLng = min(minLng, p.longitude); maxLng = max(maxLng, p.longitude)
            }
            let center = CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLng + maxLng) / 2)
            // Extra room at the bottom for the control panel.
            let span = MKCoordinateSpan(
                latitudeDelta: max((maxLat - minLat) * 1.8, 0.005),
                longitudeDelta: max((maxLng - minLng) * 1.3, 0.005)
            )
            camera = .region(MKCoordinateRegion(center: center, span: span))
        }
    }
}

struct StopBadge: View {
    let number: Int

    var body: some View {
        Text("\(number)")
            .font(.caption.bold())
            .foregroundStyle(.white)
            .frame(width: 24, height: 24)
            .background(Circle().fill(.indigo))
            .overlay(Circle().stroke(.white, lineWidth: 2))
            .shadow(radius: 1)
    }
}
