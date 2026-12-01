import Foundation

/// Unit words in the app's languages other than English, Japanese, Chinese
/// and Korean (`cjkUnits`), each read as the English unit word the
/// conversions take (`storedValueFactors`): hours, minutes, kilometres,
/// miles, feet and percent. Flo replies in the user's language, so "7,5
/// Stunden" is hours as "7.5 hours" is, and converts from stored minutes the
/// same way and no further. A word is read only whole: "7 Stunden", not
/// "7 Stundenplan".
///
/// Left as written: the Scandinavian "mil", ten kilometres and not a mile,
/// and abbreviations and singulars that are English words too ("time",
/// "tim", "std").
extension ReplyNumberGrounding {
    static let localizedUnits: [(written: String, unit: String)] = [
        ("stunden", "hours"), ("stunde", "hours"), ("heures", "hours"), ("heure", "hours"), ("horas", "hours"),
        ("hora", "hours"), ("ore", "hours"), ("ora", "hours"), ("uren", "hours"), ("uur", "hours"), ("timer", "hours"),
        ("timmar", "hours"), ("timme", "hours"), ("tuntia", "hours"), ("tunti", "hours"),
        ("klukkustundir", "hours"), ("klukkustund", "hours"), ("klst", "hours"), ("часов", "hours"), ("часа", "hours"),
        ("час", "hours"), ("ч", "hours"), ("ساعات", "hours"), ("ساعة", "hours"), ("ساعتين", "hours"),
        ("minuten", "min"), ("minutos", "min"), ("minuto", "min"), ("minuti", "min"), ("minuut", "min"), ("minutter", "min"),
        ("minutt", "min"), ("minuter", "min"), ("minut", "min"), ("minuuttia", "min"), ("minuutti", "min"), ("mínútur", "min"),
        ("mínúta", "min"), ("mín", "min"), ("минут", "min"), ("минуты", "min"), ("минута", "min"), ("мин", "min"),
        ("دقيقة", "min"), ("دقائق", "min"), ("دقيقتين", "min"),
        ("kilomètres", "km"), ("kilomètre", "km"), ("kilómetros", "km"), ("kilómetro", "km"), ("quilômetros", "km"),
        ("quilômetro", "km"), ("chilometri", "km"), ("chilometro", "km"), ("kilometern", "km"), ("kilometriä", "km"),
        ("kilometri", "km"), ("kílómetrar", "km"), ("kílómetra", "km"), ("километров", "km"), ("километра", "km"),
        ("километр", "km"), ("км", "km"), ("كيلومترات", "km"), ("كيلومتر", "km"), ("كم", "km"),
        ("meilen", "mi"), ("meile", "mi"), ("millas", "mi"), ("milla", "mi"), ("milhas", "mi"), ("milha", "mi"), ("miglia", "mi"),
        ("miglio", "mi"), ("mijlen", "mi"), ("mijl", "mi"), ("mailia", "mi"), ("maili", "mi"), ("mílur", "mi"), ("míla", "mi"),
        ("миль", "mi"), ("мили", "mi"), ("миля", "mi"), ("أميال", "mi"), ("ميل", "mi"),
        ("fuß", "ft"), ("pieds", "ft"), ("pied", "ft"), ("pies", "ft"), ("pés", "ft"), ("piedi", "ft"), ("piede", "ft"),
        ("voet", "ft"), ("fod", "ft"), ("fot", "ft"), ("jalkaa", "ft"), ("jalka", "ft"), ("fet", "ft"), ("футов", "ft"),
        ("фута", "ft"), ("фут", "ft"), ("أقدام", "ft"), ("قدم", "ft"),
        ("prozent", "%"), ("pour cent", "%"), ("pourcent", "%"), ("por ciento", "%"), ("por cento", "%"), ("per cento", "%"),
        ("procent", "%"), ("prosent", "%"), ("prosenttia", "%"), ("prósent", "%"), ("процентов", "%"), ("процента", "%"),
        ("процент", "%"), ("٪", "%"), ("بالمئة", "%"), ("بالمائة", "%"), ("في المئة", "%"), ("في المائة", "%")
    ]

    /// The English unit word for the localized unit `text` (lowercased)
    /// opens with, read whole; nil when it opens with none.
    static func localizedUnit(openingWith text: Substring) -> String? {
        localizedUnits.first { entry in
            text.hasPrefix(entry.written) && !(text.dropFirst(entry.written.count).first?.isLetter ?? false)
        }?.unit
    }

    /// The hour and minute words of `localizedUnits`, as alternatives a
    /// compound duration ("7 Stunden 30 Minuten") reads.
    static func localizedDurationWords(_ unit: String) -> String {
        localizedUnits.filter { $0.unit == unit }.map(\.written).joined(separator: "|")
    }
}
