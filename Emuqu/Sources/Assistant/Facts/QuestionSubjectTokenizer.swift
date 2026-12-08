import Foundation

/// Splits English text into the word pieces `QuestionSubjectModel` was
/// trained on: the most likely split of each word, as SentencePiece's unigram
/// model makes it.
struct QuestionSubjectTokenizer: Sendable {
    struct Vocabulary: Decodable, Sendable {
        let pieces: [String]
        let scores: [Float]
        let bos: Int
        let eos: Int
        let pad: Int
        let unk: Int
    }

    private struct WordSplit {
        var score: Float
        var start: Int
        var piece: Int?
    }

    /// Pieces the model takes at once, start and end marks included.
    static let sorterPieceLimit = 64
    /// Starts every word, as in the training text.
    private static let wordMark: Character = "▁"
    /// An unknown character costs this much more than the rarest piece.
    private static let unknownPenalty: Float = 10

    let vocabulary: Vocabulary
    private let pieceIndex: [String: Int]
    private let unknownScore: Float
    private let longestPiece: Int

    init(vocabulary: Vocabulary) {
        self.vocabulary = vocabulary
        pieceIndex = Dictionary(zip(vocabulary.pieces, vocabulary.pieces.indices)) { first, _ in first }
        longestPiece = vocabulary.pieces.map(\.count).max() ?? 1
        unknownScore = (vocabulary.scores.min() ?? 0) - Self.unknownPenalty
    }

    /// The piece numbers of a question, marked as the training text was.
    func questionPieces(_ question: String) -> [Int] {
        let words = ("query: " + question.precomposedStringWithCompatibilityMapping).split(whereSeparator: \.isWhitespace)
        let pieces = words.flatMap { wordPieces(Array([Self.wordMark] + $0)) }
        return [vocabulary.bos] + pieces.prefix(Self.sorterPieceLimit - 2) + [vocabulary.eos]
    }

    private func wordPieces(_ word: [Character]) -> [Int] {
        var best = [WordSplit(score: 0, start: 0)]
        for end in 1 ... word.count {
            best.append(bestSplit(of: word, endingAt: end, after: best))
        }
        return path(through: best)
    }

    private func bestSplit(of word: [Character], endingAt end: Int, after best: [WordSplit]) -> WordSplit {
        var split = WordSplit(score: best[end - 1].score + unknownScore, start: end - 1)
        for start in max(0, end - longestPiece) ..< end {
            guard let piece = pieceIndex[String(word[start ..< end])] else { continue }
            let score = best[start].score + vocabulary.scores[piece]
            if score > split.score { split = WordSplit(score: score, start: start, piece: piece) }
        }
        return split
    }

    /// The pieces from the start of the word; unknown characters side by side
    /// count as one.
    private func path(through best: [WordSplit]) -> [Int] {
        var pieces: [Int] = []
        var end = best.count - 1
        while end > 0 {
            let piece = best[end].piece ?? vocabulary.unk
            if piece != vocabulary.unk || pieces.last != vocabulary.unk { pieces.append(piece) }
            end = best[end].start
        }
        return pieces.reversed()
    }
}
