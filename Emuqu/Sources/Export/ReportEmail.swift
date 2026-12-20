import Foundation

/// How every report leaves the app by email: who it is addressed to, its
/// subject, and the `mailto:` link that opens the user's own mail app when
/// Apple Mail cannot send (`MailRoute`).
enum ReportEmail {
    /// The To and Cc a report is addressed to.
    struct Addresses: Equatable {
        let to: [String]
        let cc: [String]
    }

    /// Each report's own defaults from Settings: the recovery report goes to
    /// the recovery recipients (`resolvedDefaultEmailRecipient`), the workout
    /// and daily reports, which carry the day's training, to the training
    /// recipients (`resolvedTrainingEmailRecipient`).
    static func addresses(for kind: ReportKind, settings: UserSettings) -> Addresses {
        switch kind {
        case .recovery:
            Addresses(to: settings.resolvedDefaultEmailRecipient.map { [$0] } ?? [], cc: settings.resolvedDefaultEmailCC)
        case .workout, .daily:
            Addresses(to: settings.resolvedTrainingEmailRecipient.map { [$0] } ?? [], cc: settings.resolvedTrainingEmailCC)
        }
    }

    /// The subject line: the report's name and its date in the app's
    /// language; a workout report names its sport.
    static func subject(for kind: ReportKind, date: Date, sport: String?) -> String {
        let day = date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(LanguageManager.appLocale))
        switch kind {
        case .recovery:
            return String(localized: "Recovery Report – \(day)", bundle: LanguageManager.appBundle)
        case .workout:
            let name = sport ?? String(localized: "Workout", bundle: LanguageManager.appBundle)
            return "Emuqu — \(name), \(day)"
        case .daily:
            return String(localized: "Daily Report – \(day)", bundle: LanguageManager.appBundle)
        }
    }

    /// A `mailto:` link (RFC 6068) carrying the To, Cc, subject and body.
    /// Every character outside the unreserved set is percent-encoded, so an
    /// `&`, `=` or `+` in the subject or body stays text; the body's line
    /// breaks are sent as CRLF (`%0D%0A`). Nil when a part
    /// cannot be percent-encoded (text that is not valid Unicode) or the
    /// parts do not form a URL.
    static func mailtoURL(addresses: Addresses, subject: String, body: String) -> URL? {
        guard let to = encodedList(addresses.to), let cc = encodedList(addresses.cc),
              let subject = encoded(subject), let body = encoded(crlfLineBreaks(body)) else { return nil }
        let fields = (cc.isEmpty ? [] : ["cc=\(cc)"]) + ["subject=\(subject)", "body=\(body)"]
        return URL(string: "mailto:\(to)?\(fields.joined(separator: "&"))")
    }

    /// Every line break as CRLF, the line break RFC 6068 §5 asks a `mailto:`
    /// body for.
    private static func crlfLineBreaks(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n")
    }

    /// RFC 3986 unreserved characters, plus `@`, which an address keeps.
    private static let mailtoAllowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~@")

    private static func encoded(_ text: String) -> String? {
        text.addingPercentEncoding(withAllowedCharacters: mailtoAllowed)
    }

    /// The addresses, each encoded, comma-separated; nil when one cannot be.
    private static func encodedList(_ addresses: [String]) -> String? {
        let parts = addresses.compactMap(encoded)
        return parts.count == addresses.count ? parts.joined(separator: ",") : nil
    }
}
