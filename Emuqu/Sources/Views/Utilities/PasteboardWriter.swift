import UIKit
import UniformTypeIdentifiers

/// The single place the app writes to the pasteboard.
///
/// Every write sets `[.localOnly: true]`, except a report's Copy as text
/// (`copyReportText`), which the user asks for to paste the report elsewhere. A 60-second expiry is added only
/// when the caller passes the user's `preserveClipboardForPaste` as false;
/// that setting is on by default, so by default the copy does not expire. Scattered write
/// sites drift: a bare
/// `UIPasteboard.general.string = …` hands the content to the Universal
/// Clipboard — synced to the user's other Apple devices over iCloud, with no
/// expiry. Both of those carry health data: overnight RMSSD and DFA α1 in the
/// first case, the whole debug log in the second.
enum PasteboardWriter {
    /// Copy `text` local-only, with the user-configurable expiry.
    /// `preserveForPaste` is the user's `preserveClipboardForPaste` setting.
    ///
    /// `.localOnly` keeps it off the Universal Clipboard. The expiry is skipped
    /// while `preserveForPaste` is true, which is the default — some people
    /// copy a report and paste it minutes later into another app, and a
    /// clipboard that empties itself reads as a bug to them.
    @MainActor
    static func copy(_ text: String, preserveForPaste: Bool) {
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]],
                                      options: pasteboardOptions(preserveForPaste: preserveForPaste))
    }

    /// The options `copy` writes with, split out so they can be asserted.
    ///
    /// Removing `.localOnly` must fail a test.
    /// That flag is the entire reason this type exists: without
    /// it the clipboard contents go to the Universal Clipboard, synced to the
    /// user's other devices over iCloud with no expiry, and what gets copied
    /// here is overnight RMSSD, DFA α1 and the debug log. A security control
    /// nothing asserts is a comment.
    @MainActor
    static func pasteboardOptions(preserveForPaste: Bool) -> [UIPasteboard.OptionsKey: Any] {
        var options: [UIPasteboard.OptionsKey: Any] = [.localOnly: true]
        if !preserveForPaste {
            options[.expirationDate] = Date().addingTimeInterval(expirySeconds)
        }
        return options
    }

    /// Copy a report's text for the user's other Apple devices too: the one
    /// write without `.localOnly`, so Universal Clipboard can carry it. Only
    /// a report's Copy as text calls it, an explicit request to copy that
    /// report; every other copy stays local (`copy`). The expiry follows the
    /// same setting as `copy`.
    @MainActor
    static func copyReportText(_ text: String, preserveForPaste: Bool) {
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]],
                                      options: reportTextOptions(preserveForPaste: preserveForPaste))
    }

    /// The options `copyReportText` writes with: `pasteboardOptions` without
    /// `.localOnly`.
    @MainActor
    static func reportTextOptions(preserveForPaste: Bool) -> [UIPasteboard.OptionsKey: Any] {
        var options = pasteboardOptions(preserveForPaste: preserveForPaste)
        options.removeValue(forKey: .localOnly)
        return options
    }

    /// The security cap the two already-hardened sites used.
    private static let expirySeconds: TimeInterval = 60
}
