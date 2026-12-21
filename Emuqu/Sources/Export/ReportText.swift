import Foundation
import PDFKit

/// A report's words as plain text, read from the PDF itself, so the text a
/// user copies or mails says exactly what the PDF says.
enum ReportText {
    /// Every page's text, in page order, pages separated by a blank line; nil
    /// when the file cannot be opened as a PDF or holds no text.
    static func fullText(ofPDFAt url: URL) -> String? {
        guard let document = PDFDocument(url: url) else { return nil }
        return joined(pageTexts(of: document))
    }

    /// The first page's text: every report opens with its summary page
    /// (recovery summary, workout executive summary, the day in one glance).
    /// Nil when the file cannot be opened as a PDF or that page holds no text.
    static func summary(ofPDFAt url: URL) -> String? {
        guard let document = PDFDocument(url: url) else { return nil }
        return joined(pageTexts(of: document).prefix(1))
    }

    private static func pageTexts(of document: PDFDocument) -> [String] {
        (0 ..< document.pageCount).compactMap { document.page(at: $0)?.string }
    }

    /// The pages' trimmed texts with a blank line between them; nil when none
    /// holds any text.
    static func joined(_ pages: some Sequence<String>) -> String? {
        let texts = pages
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return texts.isEmpty ? nil : texts.joined(separator: "\n\n")
    }
}
