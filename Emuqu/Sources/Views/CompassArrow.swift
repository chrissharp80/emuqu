// The Get Me Back arrow, faded and blurred by how uncertain the fix is.

import CoreLocation
import SwiftUI
import UIKit

struct CompassArrow: View {
    let opacity: Double
    let fuzz: CGFloat

    var body: some View {
        ZStack {
            // Soft outer glow grows with fuzz so poor fixes look less crisp
            // visually — a cue that the heading is not trustworthy to a degree.
            arrowShape
                .fill(Color.blue.opacity(0.25))
                .blur(radius: fuzz)
                .frame(width: 60, height: 180)

            arrowShape
                .fill(Color.blue.opacity(opacity))
                .frame(width: 60, height: 180)
        }
        .frame(width: 60, height: 180)
    }

    private var arrowShape: Path {
        Path { p in
            p.move(to: CGPoint(x: 0, y: -90))
            p.addLine(to: CGPoint(x: 28, y: 30))
            p.addLine(to: CGPoint(x: 0, y: 10))
            p.addLine(to: CGPoint(x: -28, y: 30))
            p.closeSubpath()
        }
    }
}
