// The full-screen list the Start page opens to pick a target zone.

import SwiftUI
import WatchKit

struct ZonePickerView: View {
    @Binding var selection: ZoneOption
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List(zoneOptions) { zone in
            Button {
                selection = zone
                dismiss()
            } label: {
                PickerRow(label: zone.label, isSelected: zone == selection)
            }
            .buttonStyle(.plain)
        }
        .navigationTitle(String(localized: "Target Zone"))
    }
}
