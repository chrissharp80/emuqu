import Foundation
import PDFKit

/// Joins PDFs into one, page by page, in the order given.
enum PDFMerge {
    /// Why the parts could not be joined.
    enum Failure: Error {
        /// A part could not be opened as a PDF; carries its file name.
        case unreadablePart(String)
        /// The joined document could not be written.
        case unwritable
    }

    /// Writes every page of `parts`, in order, as one PDF at `url` with
    /// complete protection (`ExportFile.protect`). Throws when a part cannot
    /// be opened or the result cannot be written.
    static func merge(_ parts: [URL], to url: URL) throws {
        let combined = PDFDocument()
        for part in parts {
            guard let document = PDFDocument(url: part) else { throw Failure.unreadablePart(part.lastPathComponent) }
            appendPages(of: document, to: combined)
        }
        guard combined.write(to: url) else { throw Failure.unwritable }
        ExportFile.protect(url)
    }

    private static func appendPages(of document: PDFDocument, to combined: PDFDocument) {
        for index in 0 ..< document.pageCount {
            guard let page = document.page(at: index) else { continue }
            combined.insert(page, at: combined.pageCount)
        }
    }
}
