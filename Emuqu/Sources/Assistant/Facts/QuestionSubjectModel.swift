import CoreML
import Foundation

/// The bundled model that sorts an English question by subject
/// (`QuestionSubject`) and reads what it asks of the records (`RecordSorting`). It runs on the phone and sends nothing.
///
/// Nothing waits for it: until it has loaded, and whenever anything goes
/// wrong, it has no opinion and the tools are chosen without it. It was
/// trained and tested on English, so it has none on other text either.
actor QuestionSubjectModel {
    /// Helps choose the tools a question to Apple's model gets; loaded by
    /// `AppleFoundationProvider.prewarm()`.
    static let forAppleTools = QuestionSubjectModel()

    private struct SorterParts {
        let model: MLModel
        let tokenizer: QuestionSubjectTokenizer
    }

    private var sorterParts: SorterParts?
    private var hasTriedLoading = false

    /// Loads the model once, ahead of the first question.
    func prepare() {
        guard !hasTriedLoading else { return }
        hasTriedLoading = true
        sorterParts = attempt("QuestionSubjectModel.load") { try Self.load() } ?? nil
    }

    /// The subject the model is sure of, or nil.
    func certainSubject(of question: String) -> QuestionSubject? {
        guard let sorterParts, Self.isEnglish(question) else { return nil }
        return attempt("QuestionSubjectModel.predict") { try Self.probabilities(of: question, sorterParts) }.flatMap { QuestionSubject(certainIn: Array($0.prefix(QuestionSubject.allCases.count))) }
    }

    /// What the message asks of the user's records; `.notRecords` until the model has loaded.
    func sorting(of message: String) -> RecordSorting {
        guard let sorterParts, Self.isEnglish(message) else { return .notRecords }
        return attempt("QuestionSubjectModel.sorting") { try Self.probabilities(of: message, sorterParts) }.map(RecordSorting.init) ?? .notRecords
    }

    /// English in the app's language setting, and plain letters: the word
    /// pieces cover nothing else.
    static func isEnglish(_ question: String, appLocale: Locale = LanguageManager.appLocale) -> Bool {
        appLocale.language.languageCode == .english
            && question.precomposedStringWithCompatibilityMapping.unicodeScalars.allSatisfy { $0.isASCII || $0 == "’" }
    }

    /// On the processor only: the graphics path stopped the process while the
    /// model was being converted.
    private static func load() throws -> SorterParts? {
        guard let modelURL = Bundle.main.url(forResource: "QuestionSorter", withExtension: "mlmodelc"),
              let vocabularyURL = Bundle.main.url(forResource: "QuestionSubjectVocabulary", withExtension: "json") else { return nil }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuOnly
        let vocabulary = try JSONDecoder().decode(QuestionSubjectTokenizer.Vocabulary.self, from: Data(contentsOf: vocabularyURL))
        return SorterParts(model: try MLModel(contentsOf: modelURL, configuration: configuration), tokenizer: QuestionSubjectTokenizer(vocabulary: vocabulary))
    }

    private static func probabilities(of question: String, _ sorterParts: SorterParts) throws -> [Float] {
        let pieces = sorterParts.tokenizer.questionPieces(question.replacingOccurrences(of: "’", with: "'"))
        let input = try MLDictionaryFeatureProvider(dictionary: [
            "ids": try sorterInputRow(pieces, fill: sorterParts.tokenizer.vocabulary.pad), "mask": try sorterInputRow(pieces.map { _ in 1 }, fill: 0)
        ])
        let output = try sorterParts.model.prediction(from: input).featureValue(for: "probabilities")?.multiArrayValue
        return output.map { values in (0 ..< values.count).map { values[$0].floatValue } } ?? []
    }

    /// One row of the model's fixed length, padded with `fill`.
    private static func sorterInputRow(_ values: [Int], fill: Int) throws -> MLMultiArray {
        let length = QuestionSubjectTokenizer.sorterPieceLimit
        let array = try MLMultiArray(shape: [1, NSNumber(value: length)], dataType: .int32)
        for index in 0 ..< length {
            array[index] = NSNumber(value: index < values.count ? values[index] : fill)
        }
        return array
    }
}
