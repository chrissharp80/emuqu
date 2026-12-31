// Building a Color from a #RRGGBB or #RGB hex string.

import Foundation
import SwiftUI

extension Color {
    /// `#RRGGBB` or the `#RGB` shorthand (the "#" optional). Anything else —
    /// another length, or a character that is not a hex digit — is nil
    /// rather than a guess.
    init?(hex: String) {
        var hexSanitized = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        hexSanitized = hexSanitized.replacingOccurrences(of: "#", with: "")
        if hexSanitized.count == 3 { hexSanitized = hexSanitized.map { "\($0)\($0)" }.joined() }

        var rgb: UInt64 = 0
        guard hexSanitized.count == 6, hexSanitized.allSatisfy(\.isHexDigit),
              Scanner(string: hexSanitized).scanHexInt64(&rgb) else { return nil }

        let r = Double((rgb & 0xFF0000) >> 16) / 255.0
        let g = Double((rgb & 0x00FF00) >> 8) / 255.0
        let b = Double(rgb & 0x0000FF) / 255.0

        self.init(red: r, green: g, blue: b)
    }

    var hexString: String {
        let uiColor = UIColor(self)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0

        // getRed handles both RGB and grayscale color spaces correctly.
        // Components are rounded, and clamped to 0…1 because an
        // extended-sRGB colour from ColorPicker can fall outside it.
        if uiColor.getRed(&r, green: &g, blue: &b, alpha: &a) {
            let byte = { (c: CGFloat) in Int((min(max(c, 0), 1) * 255).rounded()) }
            return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
        }

        // Fallback for colors that don't support getRed (rare)
        return "#000000"
    }
}
