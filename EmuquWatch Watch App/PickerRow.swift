// One row of the Watch's full-screen pickers, checked when selected.

import SwiftUI
import WatchKit

/// One row of a picker: its label, with a tick when it is the chosen one.
struct PickerRow: View {
    let label: String
    let isSelected: Bool

    var body: some View {
        HStack {
            Text(label)
                .font(.body)
            Spacer()
            if isSelected {
                Image(systemName: "checkmark")
                    .foregroundStyle(.green)
            }
        }
    }
}
