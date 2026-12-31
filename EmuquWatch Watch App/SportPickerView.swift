// The full-screen list the Start page opens to pick a sport.

import SwiftUI
import WatchKit

struct SportPickerView: View {
    @Binding var selection: SportOption
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List(sportOptions) { sport in
            Button {
                selection = sport
                dismiss()
            } label: {
                PickerRow(label: sport.label, isSelected: sport == selection)
            }
            .buttonStyle(.plain)
        }
        .navigationTitle(String(localized: "Sport"))
    }
}
