import AlibiCore
import SwiftUI

/// Place search with as-you-type suggestions (Photon) and a deeper search on submit (Nominatim).
/// Also accepts typed coordinates and map links.
struct SearchBar: View {
    @Environment(SpooferModel.self) private var model
    @Binding var showSetup: Bool
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(
                    "Search places or paste coordinates",
                    text: Binding(get: { model.search.query }, set: { model.onSearchQueryChange($0) })
                )
                .focused($focused)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .onSubmit { model.onSearchSubmit() }
                if model.search.isLoading {
                    ProgressView()
                } else if !model.search.query.isEmpty {
                    Button {
                        model.clearSearch()
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .accessibilityLabel(Text("Clear search"))
                }
                Menu {
                    Button {
                        showSetup = true
                    } label: {
                        Label("How to connect", systemImage: "cable.connector")
                    }
                    Toggle(isOn: Binding(get: { model.gpsNoise }, set: { model.gpsNoise = $0 })) {
                        Label("Realistic GPS jitter", systemImage: "waveform.path")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").imageScale(.large)
                }
                .accessibilityLabel(Text("More"))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))

            if focused || !model.search.results.isEmpty || model.search.error != nil || model.search.submitted {
                results
            }
        }
    }

    @ViewBuilder
    private var results: some View {
        let s = model.search
        if let error = s.error {
            message(errorText(error))
        } else if s.results.isEmpty {
            if s.submitted && !s.isLoading { message(String(localized: "No places found")) }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(s.results) { place in
                        Button {
                            focused = false
                            model.pick(place)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: icon(for: place.kind))
                                    .frame(width: 22)
                                    .foregroundStyle(.indigo)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(place.primaryText).foregroundStyle(.primary)
                                    if !place.secondaryText.isEmpty {
                                        Text(place.secondaryText).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Divider().padding(.leading, 48)
                    }
                }
            }
            .frame(maxHeight: 320)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    private func errorText(_ error: NetworkError) -> String {
        switch error {
        case .offline: String(localized: "You're offline")
        case .timeout: String(localized: "The search took too long. Try again.")
        case .rateLimited: String(localized: "Too many searches. Wait a moment and try again.")
        case .server, .badResponse: String(localized: "Search isn't available right now")
        }
    }

    private func icon(for kind: PlaceKind) -> String {
        switch kind {
        case .coordinate: "scope"
        case .address: "house"
        case .street: "road.lanes"
        case .city: "building.2"
        case .region: "map"
        case .poi: "mappin"
        }
    }
}
