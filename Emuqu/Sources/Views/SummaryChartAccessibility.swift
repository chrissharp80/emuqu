import SwiftUI

extension View {
    /// A workout-summary chart read by VoiceOver as one element, its card's
    /// title, in place of the element per mark Swift Charts would generate.
    func summaryChartAccessibility(_ label: String) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(label))
    }
}
