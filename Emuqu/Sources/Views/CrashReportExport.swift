// Writes the previous crash report to a file for sharing.

import SwiftUI
import UIKit

/// The previous crash report, shared through `FileShareButton`. A report
/// that is gone or cannot be written throws, so the button says the export
/// failed instead of the tap doing nothing.
enum CrashReportExport {
    /// The share sheet's header.
    static var title: String {
        String(localized: "Share Crash Report", bundle: LanguageManager.appBundle)
    }

    /// Writes the scrubbed report to the export folder (`exportCrashLog`).
    static func makeFile(from manager: CrashLogManager) throws -> URL {
        guard let url = manager.exportCrashLog() else { throw CocoaError(.fileWriteUnknown) }
        return url
    }
}
