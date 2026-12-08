@testable import Emuqu
import XCTest

/// The question sorter may only add the tool a question needs. Everything
/// else about the tools Apple's model gets stays with the word ranking.
final class QuestionSubjectTests: XCTestCase {
    private func tool(_ name: String) -> ToolSpec {
        ToolSpec(name: name, description: name, inputSchema: .init(properties: [:], required: []))
    }

    private var ranked: [ToolSpec] { ["find_data", "get_today", "get_tags", "get_sleep"].map(tool) }
    private let firstThree: ([ToolSpec]) -> [ToolSpec] = { Array($0.prefix(3)) }

    func testWithNoSubjectTheWordRankingStands() {
        XCTAssertEqual(ToolRetriever.ranked(ranked, ensuring: nil, fits: firstThree), ranked)
        XCTAssertEqual(ToolRetriever.ranked(ranked, ensuring: .otherSubject, fits: firstThree), ranked)
    }

    func testAToolAlreadyInChangesNothing() {
        XCTAssertEqual(ToolRetriever.ranked(ranked, ensuring: .overviewSubject, fits: firstThree), ranked)
    }

    func testALeftOutToolIsMovedInAndNoneIsLost() {
        let result = ToolRetriever.ranked(ranked, ensuring: .sleepSubject, fits: firstThree)
        XCTAssertEqual(result.first?.name, "get_sleep")
        XCTAssertEqual(Set(result), Set(ranked))
    }

    @MainActor
    func testEverySubjectNamesAToolTheAppHas() {
        let names = Set(CompactToolRouter.bareValueOption.keys).union(["get_today"])
        for subject in QuestionSubject.allCases where subject != .otherSubject {
            XCTAssertTrue(names.contains(subject.readToolName ?? ""), "\(subject)")
        }
    }

    func testAnUnsureAnswerIsNoAnswer() {
        var probabilities = [Float](repeating: 0, count: 11)
        probabilities[QuestionSubject.sleepSubject.rawValue] = 0.85
        probabilities[QuestionSubject.otherSubject.rawValue] = 0.15
        XCTAssertNil(QuestionSubject(certainIn: probabilities))
        XCTAssertNil(QuestionSubject(certainIn: []))
        probabilities[QuestionSubject.sleepSubject.rawValue] = 0.97
        probabilities[QuestionSubject.otherSubject.rawValue] = 0.03
        XCTAssertEqual(QuestionSubject(certainIn: probabilities), .sleepSubject)
    }

    func testOnlyEnglishIsRead() {
        let english = Locale(identifier: "en_US")
        XCTAssertTrue(QuestionSubjectModel.isEnglish("how’s my sleep", appLocale: english))
        XCTAssertFalse(QuestionSubjectModel.isEnglish("昨日の睡眠", appLocale: english))
        XCTAssertFalse(QuestionSubjectModel.isEnglish("wie war mein schlaf", appLocale: Locale(identifier: "de_DE")))
    }

    func testTheBundledModelSortsPlainQuestionsAndHasNoOpinionBeforeItLoads() async {
        let model = QuestionSubjectModel()
        let early = await model.certainSubject(of: "how did i sleep last night")
        XCTAssertNil(early)
        await model.prepare()
        let asked = await model.certainSubject(of: "how did i sleep last night")
        XCTAssertEqual(asked, .sleepSubject)
        let command = await model.certainSubject(of: "start a run")
        XCTAssertNil(command)
    }

    /// The same pieces the model was trained on.
    func testTextIsSplitAsInTraining() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "QuestionSubjectVocabulary", withExtension: "json"))
        let tokenizer = QuestionSubjectTokenizer(vocabulary: try JSONDecoder().decode(QuestionSubjectTokenizer.Vocabulary.self, from: Data(contentsOf: url)))
        let expected: [(String, [Int])] = [
            ("does app track the swimming also", [0, 36, 785, 12, 6738, 2085, 10150, 55, 28477, 1551, 2]),
            ("eight hours you're having a laugh are you sure", [0, 36, 785, 12, 24893, 8688, 286, 25, 86, 8051, 10, 20682, 418, 286, 4369, 2]),
            ("good morning how are we looking", [0, 36, 785, 12, 2128, 12874, 1920, 418, 427, 7291, 2]),
            ("am i peaking for sunday or am i flat", [0, 36, 785, 12, 313, 17, 7245, 3012, 81, 2197, 2823, 462, 313, 17, 14300, 2]),
            ("can it pick up the baby's heartbeat", [0, 36, 785, 12, 532, 311, 12377, 768, 55, 7041, 25, 7, 9718, 21476, 2]),
            ("i'm off to bed start the night", [0, 36, 785, 12, 17, 25, 34, 2888, 40, 5597, 2090, 55, 7529, 2]),
            ("my vo2 max please", [0, 36, 785, 12, 493, 1255, 227, 7762, 8936, 2]),
            ("what time is it in new york", [0, 36, 785, 12, 1321, 1009, 67, 311, 23, 1854, 17542, 74, 2]),
            ("came off nights on tuesday have i caught up yet", [0, 36, 785, 12, 8553, 2888, 7529, 7, 79, 270, 72, 2823, 499, 17, 26442, 768, 6642, 2]),
            ("feeling good today what've you got for me", [0, 36, 785, 12, 11405, 2128, 7895, 1321, 25, 204, 286, 2145, 81, 131, 2]),
            ("can stress make your hrv drop even if you sleep well", [0, 36, 785, 12, 532, 5362, 1729, 591, 5175, 249, 11678, 2008, 1220, 286, 16046, 2661, 2]),
            ("up all night with the baby, still ok to ride hard", [0, 36, 785, 12, 768, 490, 7529, 447, 55, 7041, 4, 3617, 1929, 40, 14653, 3838, 2])
        ]
        for (question, pieces) in expected { XCTAssertEqual(tokenizer.questionPieces(question), pieces, question) }
    }
}
