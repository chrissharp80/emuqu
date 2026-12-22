// One cardinal letter on the Get Me Back compass rose.

import CoreLocation
import SwiftUI
import UIKit

struct CardinalLabel: View {
    let label: String
    /// Degrees clockwise from north.
    let angle: Double
    @ViewBuilder
    var body: some View {
        let offset: CGFloat = 110
        Text(verbatim: label)
            .font(.caption2.weight(.bold))
            .foregroundStyle(AppTheme.textSecondary)
            .offset(y: -offset)
            .rotationEffect(.degrees(angle))
    }
}
