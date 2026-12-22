import UIKit
import UniformTypeIdentifiers

/// The single place the app writes to the pasteboard.
///
/// Every write is cleared after `expirySeconds`; every write but a report's
/// Copy as text (`copyReportText`), which the user asks for to paste the
/// report elsewhere, is `.localOnly`. Scattered write sites drift: a bare
/// `UIPasteboard.general.string = …` hands the content to the Universal
/// Clipboard — synced to the user's other Apple devices over iCloud, with no
/// expiry. What is copied here carries health data: overnight RMSSD and DFA
/// α1, chat replies, dictated words and the whole debug log.
enum PasteboardWriter {
    /// Copy `text` for this iPhone only (`.localOnly`), cleared after
    /// `expirySeconds`.
    @MainActor
    static func copy(_ text: String) {
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]], options: pasteboardOptions(now: Date()))
    }

    /// The options `copy` writes with at `now`, split out so they can be
    /// asserted.
    ///
    /// Removing `.localOnly` must fail a test.
    /// That flag is the entire reason this type exists: without
    /// it the clipboard contents go to the Universal Clipboard, synced to the
    /// user's other devices over iCloud, and what gets copied here is
    /// overnight RMSSD, DFA α1 and the debug log. A security control nothing
    /// asserts is a comment.
    @MainActor
    static func pasteboardOptions(now: Date) -> [UIPasteboard.OptionsKey: Any] {
        [.localOnly: true, .expirationDate: now.addingTimeInterval(expirySeconds)]
    }

    /// Copy a report's text for the user's other Apple devices too: the one
    /// write without `.localOnly`, so Universal Clipboard can carry it. Only
    /// a report's Copy as text calls it, an explicit request to copy that
    /// report; every other copy stays local (`copy`). It is cleared after
    /// the same `expirySeconds`.
    @MainActor
    static func copyReportText(_ text: String) {
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]], options: reportTextOptions(now: Date()))
    }

    /// The options `copyReportText` writes with at `now`:
    /// `pasteboardOptions` without `.localOnly`.
    @MainActor
    static func reportTextOptions(now: Date) -> [UIPasteboard.OptionsKey: Any] {
        var options = pasteboardOptions(now: now)
        options.removeValue(forKey: .localOnly)
        return options
    }

    /// Long enough to switch apps and paste, dictated words saved by an
    /// interrupting coach alert included; short enough that copied health
    /// data does not sit on the pasteboard.
    static let expirySeconds: TimeInterval = 10 * 60
}
