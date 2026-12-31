// Writes the PHI-scrubbed error catalog to a file for sharing.

import SwiftUI
import UIKit

/// The error catalog, shared through `FileShareButton`. The PHI-scrubbed
/// text (`DebugLogger.exportErrorCatalog`) is written to one fixed file in
/// the export folder (`ExportFile`: complete protection, emptied at launch),
/// replaced on every export.
enum ErrorCatalogExport {
    /// The share sheet's header.
    static var title: String {
        String(localized: "Error Catalog", bundle: LanguageManager.appBundle)
    }

    /// Builds the catalog on the main actor and writes it; throws when it
    /// cannot be encoded or written.
    static func makeFile(from logger: DebugLogger) async throws -> URL {
        let content = await logger.exportErrorCatalog()
        guard let data = content.data(using: .utf8) else { throw CocoaError(.fileWriteInapplicableStringEncoding) }
        return try ExportFile.write(data, named: "Emuqu_Error_Catalog.txt")
    }
}
