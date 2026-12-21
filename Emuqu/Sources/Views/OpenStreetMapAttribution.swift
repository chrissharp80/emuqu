// The credit the OpenStreetMap licence asks for wherever its data is shown.

@preconcurrency import CoreLocation
import MapKit
import SwiftUI

/// The credit the OpenStreetMap licence (ODbL) asks for wherever its data is
/// shown, linked to openstreetmap.org/copyright.
struct OpenStreetMapAttribution: View {
    let text: String

    var body: some View {
        if let url = URL(string: "https://www.openstreetmap.org/copyright") {
            Link(destination: url) {
                Text(text)
                    .font(.caption2)
                    .foregroundStyle(AppTheme.sageText)
                    .underline()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
        }
    }
}
