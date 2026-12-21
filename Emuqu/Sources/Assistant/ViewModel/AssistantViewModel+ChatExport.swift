// Exporting the thread as a Markdown file to share, and removing old exports.

import Combine
import Foundation
import os.log
import SwiftUI

@MainActor
extension AssistantViewModel {
    /// Serialize the current thread to Markdown and return a temporary file URL
    /// for sharing. Synchronous and on-main by design — a chat thread is tens
    /// of KB at most, so the write takes sub-millisecond. The point is to make
    /// the URL available at the moment `ShareLink` is instantiated so the
    /// native share sheet opens instantly instead of the UIActivityViewController
    /// cold-start path, which can hang 1–2 seconds (and up to a minute when
    /// the extension scan is cold — see shareRow in FitnessTabView).
    ///
    /// Earlier exports are deleted first, so at most one copy of the chat
    /// sits in the temporary directory; `clearConversation()` deletes that one,
    /// and the next launch deletes any left behind (`init`). The share target
    /// has to read the file, so it cannot be sealed with the app's key; it is
    /// written with complete file protection instead, unreadable whenever the
    /// phone is locked. It holds the whole thread, including the turns that
    /// never left the device.
    func exportConversation() -> URL? {
        guard !turns.isEmpty else { return nil }
        Self.removeChatExports()
        let filename = "\(Self.chatExportPrefix)\(Int(Date().timeIntervalSince1970)).md"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        do {
            try Data(conversationMarkdown().utf8).write(to: url, options: [.atomic, .completeFileProtection])
            return url
        } catch {
            // Log the write error rather than swallowing it: a silent
            // failure leaves the ShareLink UI with no reason the
            // export produced no file.
            debugLog("[Assistant] exportConversation write failed: \(error.localizedDescription)", level: .warning)
            return nil
        }
    }

    private static let chatExportPrefix = "EmuquChat-"

    /// Delete every chat export (`EmuquChat-*.md`) left in the temporary
    /// directory, trying each one. True when none is left; a failure is
    /// logged, and a leftover file is retried next time.
    @discardableResult
    static func removeChatExports() -> Bool {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory
        let names: [String]
        do {
            names = try fileManager.contentsOfDirectory(atPath: directory.path)
        } catch {
            debugLog("[Assistant] listing old chat exports failed: \(error.localizedDescription)", level: .warning)
            return false
        }
        let exports = names.filter { $0.hasPrefix(chatExportPrefix) && $0.hasSuffix(".md") }
        return !exports.map { removeChatExport(directory.appendingPathComponent($0)) }.contains(false)
    }

    private static func removeChatExport(_ url: URL) -> Bool {
        do {
            try FileManager.default.removeItem(at: url)
            return true
        } catch {
            debugLog("[Assistant] removing an old chat export failed: \(error.localizedDescription)", level: .warning)
            return false
        }
    }

    /// The thread as Markdown: a titled header with a generation stamp, then
    /// one `## You` / `## Assistant` section per turn.
    private func conversationMarkdown() -> String {
        let stamp = Date().formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(LanguageManager.appLocale))
        let you = String(localized: "You", bundle: LanguageManager.appBundle)
        let assistant = String(localized: "Assistant", bundle: LanguageManager.appBundle)
        var lines = [
            "# " + String(localized: "Emuqu — Chat Export", bundle: LanguageManager.appBundle),
            "_" + String(localized: "Generated: \(stamp)", bundle: LanguageManager.appBundle) + "_",
            ""
        ]
        for turn in turns {
            lines.append(turn.role == .user ? "## \(you)" : "## \(assistant)")
            lines.append(turn.text.trimmingCharacters(in: .whitespacesAndNewlines))
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}
