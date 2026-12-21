import MessageUI
import SwiftUI
import UniformTypeIdentifiers

/// Where a mail draft opens: Apple's composer when Mail can send on this
/// device, else the system share sheet (Messages, Files, AirDrop, Mail).
enum MailRoute: Equatable {
    case composer
    case shareSheet

    /// The route for this device: the composer only when
    /// `MFMailComposeViewController.canSendMail()`; without a Mail account
    /// the composer would present but do nothing on Send.
    @MainActor static var current: MailRoute {
        MFMailComposeViewController.canSendMail() ? .composer : .shareSheet
    }
}

/// An attachment read before the composer opens.
struct MailAttachment {
    let data: Data
    let mimeType: String
    let fileName: String
}

/// Why a mail draft could not be built.
enum MailDraftError: Error, Equatable {
    /// The file to attach could not be read; carries the read error's text.
    case attachmentUnreadable(String)
    /// The share sheet was asked to share no file and an empty body.
    case nothingToShare

    /// The text the caller's alert shows.
    var message: String {
        switch self {
        case .attachmentUnreadable(let detail):
            String(localized: "The report file couldn't be read, so the email was not opened. \(detail)", bundle: LanguageManager.appBundle)
        case .nothingToShare:
            String(localized: "There was nothing to share.", bundle: LanguageManager.appBundle)
        }
    }
}

/// Everything a mail sheet shows, built (and its attachment read) before the
/// sheet is presented, so the sheet itself cannot fail to open. Equal by `id`
/// only: two drafts are the same presentation, not the same bytes.
struct MailDraft: Identifiable, Equatable {
    let id = UUID()
    let route: MailRoute
    let subject: String
    let body: String
    let recipients: [String]
    let ccRecipients: [String]
    /// The file the draft carries; kept so a caller can delete it once the
    /// sheet has closed.
    let attachmentURL: URL?
    /// The file's bytes, read for the composer route only.
    let attachment: MailAttachment?

    static func == (lhs: MailDraft, rhs: MailDraft) -> Bool { lhs.id == rhs.id }

    /// Builds a draft for `route`. The composer route reads the attachment
    /// and throws `.attachmentUnreadable` when it cannot; an empty body with
    /// no attachment is a valid composer. The share route throws
    /// `.nothingToShare` when there is no file and the body is empty.
    static func make(
        route: MailRoute, subject: String, body: String = "",
        recipients: [String] = [], ccRecipients: [String] = [], attachmentURL: URL? = nil
    ) throws(MailDraftError) -> MailDraft {
        if route == .shareSheet, attachmentURL == nil, body.isEmpty { throw .nothingToShare }
        let attachment = try route == .composer ? readAttachment(attachmentURL) : nil
        return MailDraft(
            route: route, subject: subject, body: body, recipients: recipients,
            ccRecipients: ccRecipients, attachmentURL: attachmentURL, attachment: attachment
        )
    }

    /// The attachment's bytes, typed by its extension; nil without a file.
    private static func readAttachment(_ url: URL?) throws(MailDraftError) -> MailAttachment? {
        guard let url else { return nil }
        do {
            let data = try Data(contentsOf: url)
            return MailAttachment(data: data, mimeType: MailComposerView.mimeType(of: url), fileName: url.lastPathComponent)
        } catch {
            debugLog("[MailDraft] Attachment unreadable (\(url.lastPathComponent)): \(error.localizedDescription)", level: .error)
            throw .attachmentUnreadable(error.localizedDescription)
        }
    }
}

/// How a mail sheet ended: closed (sent, saved, cancelled or shared), or
/// Mail reported the send failed, with its message.
enum MailFinish: Equatable {
    case closed
    case failed(String)

    /// The outcome for Mail's result: `.failed` carries the error's text,
    /// every other result is `.closed`.
    static func of(_ result: MFMailComposeResult, error: Error?) -> MailFinish {
        guard result == .failed else { return .closed }
        return .failed(error?.localizedDescription ?? String(localized: "Email failed", bundle: LanguageManager.appBundle))
    }
}

/// SwiftUI wrapper for MFMailComposeViewController, or the system share sheet
/// when the draft's route is `.shareSheet`.
///
/// Supports two callers:
///   • A report's Email on the Reports screen (`ReportDetailView`), composer
///     route only — a subject, the report's summary and the PDF attached.
///   • The assistant's email paths — a subject, a body (plain text or
///     inline Markdown, flattened to plain text) and recipients.
///
/// The draft is built before the sheet is presented (`MailDraft.make`), so
/// opening cannot fail; a send that fails is reported through `onFinish`.
/// Apple's MFMailComposeViewController owns the actual send — Emuqu never
/// sends mail directly; the user always reviews before tapping Send.
struct MailComposerView: UIViewControllerRepresentable {
    let draft: MailDraft
    /// Called once the sheet has closed itself, with how it ended.
    let onFinish: (MailFinish) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator {
        Coordinator(dismiss: dismiss, onFinish: onFinish)
    }

    func makeUIViewController(context: Context) -> UIViewController {
        switch draft.route {
        case .composer: composer(delegate: context.coordinator)
        case .shareSheet: shareSheet()
        }
    }

    private func composer(delegate: Coordinator) -> UIViewController {
        let composer = MFMailComposeViewController()
        composer.mailComposeDelegate = delegate
        composer.setSubject(draft.subject)
        if !draft.recipients.isEmpty { composer.setToRecipients(draft.recipients) }
        if !draft.ccRecipients.isEmpty { composer.setCcRecipients(draft.ccRecipients) }
        if !draft.body.isEmpty {
            // Plain-text body, so it reads the same in every mail client.
            composer.setMessageBody(Self.plainText(fromMarkdown: draft.body), isHTML: false)
        }
        if let file = draft.attachment {
            composer.addAttachmentData(file.data, mimeType: file.mimeType, fileName: file.fileName)
        }
        return composer
    }

    /// The MIME type for the file's extension (`application/pdf` for the
    /// reports); generic binary when the extension names no type, since the
    /// assistant's attachment is not constrained to PDF.
    nonisolated static func mimeType(of url: URL) -> String {
        UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    }

    /// The share sheet with the file and the plain-text body. `MailDraft.make`
    /// guarantees at least one of them.
    private func shareSheet() -> UIViewController {
        var items: [Any] = []
        if let url = draft.attachmentURL { items.append(url) }
        if !draft.body.isEmpty { items.append(Self.plainText(fromMarkdown: draft.body)) }
        let activity = UIActivityViewController(activityItems: items, applicationActivities: nil)
        activity.completionWithItemsHandler = { [dismiss, onFinish] _, _, _, _ in
            dismiss()
            onFinish(.closed)
        }
        return activity
    }

    func updateUIViewController(_: UIViewController, context _: Context) {}

    /// Flo writes inline Markdown, which a plain-text body would show as
    /// literal `*` and `_`. Parses it and keeps the text, with each link's
    /// address in parentheses after its words. Unparseable text is sent as
    /// written.
    static func plainText(fromMarkdown markdown: String) -> String {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        do {
            let parsed = try AttributedString(markdown: markdown, options: options)
            return parsed.runs.map { plainText(of: $0, in: parsed) }.joined()
        } catch {
            debugLog("[MailComposerView] Markdown parse failed, sending body as written: \(error)")
            return markdown
        }
    }

    private static func plainText(of run: AttributedString.Runs.Run, in text: AttributedString) -> String {
        let words = String(text[run.range].characters)
        guard let link = run.link, link.absoluteString != words else { return words }
        return "\(words) (\(link.absoluteString))"
    }

    // `@preconcurrency`: MessageUI calls back on the main thread; the
    // protocol is not annotated, so the conformance says so.
    @MainActor
    final class Coordinator: NSObject, @preconcurrency MFMailComposeViewControllerDelegate {
        let dismiss: DismissAction
        let onFinish: (MailFinish) -> Void

        init(dismiss: DismissAction, onFinish: @escaping (MailFinish) -> Void) {
            self.dismiss = dismiss
            self.onFinish = onFinish
        }

        /// Closes the composer and reports how it ended (`MailFinish.of`). A
        /// failed send is logged as well.
        func mailComposeController(_: MFMailComposeViewController, didFinishWith result: MFMailComposeResult, error: Error?) {
            dismiss()
            let finish = MailFinish.of(result, error: error)
            if case .failed(let message) = finish {
                debugLog("[MailComposerView] Mail reported the send failed: \(message)", level: .error)
            }
            onFinish(finish)
        }
    }
}
