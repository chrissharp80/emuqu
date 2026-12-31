// Hands a pushed screen a closure that pops it.

import SwiftUI

/// Gives `content` the environment's dismiss action as a plain closure, for
/// a screen built to close through a callback (a Done button) that is shown
/// pushed rather than in a sheet.
struct DismissingHost<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    @ViewBuilder let content: (@escaping () -> Void) -> Content

    var body: some View {
        content { dismiss() }
    }
}
