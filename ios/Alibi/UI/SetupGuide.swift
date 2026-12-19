import SwiftUI

/// One-time setup: why a bridge is needed and how to connect it.
struct SetupGuide: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("iOS doesn't let apps change the location of the phone they run on. Alibi plans the trip; a small computer on the USB cable (a Raspberry Pi Zero 2 W, or any computer) tells the iPhone where it is, using Apple's developer location tools.")
                        .font(.callout)
                }
                Section("Once") {
                    Step(number: 1, text: String(localized: "Turn on Developer Mode: Settings › Privacy & Security › Developer Mode, then restart the iPhone."))
                    Step(number: 2, text: String(localized: "Install alibi-bridge on the Pi or computer (see bridge/README.md)."))
                    Step(number: 3, text: String(localized: "Connect the iPhone by USB, unlock it and tap Trust."))
                }
                Section("Every time") {
                    Step(number: 1, text: String(localized: "Plug the iPhone into the Pi (or run `alibi-bridge serve` on the computer)."))
                    Step(number: 2, text: String(localized: "Open Alibi. The status turns green when the bridge is ready."))
                    Step(number: 3, text: String(localized: "Pick a place, a route or a wander zone, and start."))
                }
                Section {
                    Text("Stopping in Alibi returns the iPhone to its real location. Restarting the iPhone always does.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("How to connect")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

private struct Step: View {
    let number: Int
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)")
                .font(.callout.bold())
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(Circle().fill(.indigo))
            Text(text).font(.callout)
        }
    }
}
