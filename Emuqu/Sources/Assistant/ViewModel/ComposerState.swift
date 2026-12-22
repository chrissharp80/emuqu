// The chat input bar's narrow observable state.

import Combine
import Foundation
import os.log
import SwiftUI

/// Narrow observable surface for the chat input bar.
/// See doc on AssistantViewModel.composerState for context. Update
/// only happens when isStreaming toggles or keys change, so streaming
/// tokens don't trigger input-bar re-renders.
@Observable
@MainActor
final class ComposerState {
    var canSend: Bool = false

    /// Update only if the value actually changes. Without this guard
    /// the observable would still publish on identical values
    /// (an `@Observable` property notifies on every assignment, equal
    /// or not), defeating the optimization.
    func update(canSend newValue: Bool) {
        if canSend != newValue { canSend = newValue }
    }

    /// A typed message that was held for the provider consent sheet and
    /// then declined. The input bar puts it back into the field and clears
    /// this, so declining the sheet doesn't throw away what the user wrote.
    var returnedDraft: String?
}
