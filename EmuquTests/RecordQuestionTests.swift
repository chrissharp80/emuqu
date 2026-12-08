@testable import Emuqu
import XCTest

/// What the sorter reads in a question, and what may be shown as its answer.
final class RecordQuestionTests: XCTestCase {
    func testTheBundledSorterReadsWhatIsAsked() async {
        let model = QuestionSubjectModel()
        await model.prepare()
        let expected: [(String, RecordQuestion)] = [
            ("what was my hrv last night", .init(measure: .rmssd, work: .one)),
            ("what was my recovery score on january 5th", .init(measure: .recovery, work: .one)),
            ("average resting heart rate this month", .init(measure: .restingHR, work: .average)),
            ("my fastest run in march", .init(measure: .pace, work: .highest, activity: .run))
        ]
        for (question, want) in expected {
            guard case let .asks(read) = await model.sorting(of: question) else {
                XCTFail(question)
                continue
            }
            XCTAssertEqual([read.measure.rawValue, read.work.rawValue, read.activity.rawValue], [want.measure.rawValue, want.work.rawValue, want.activity.rawValue], question)
        }
        let compared = await model.sorting(of: "how does last night compare with Feb 20")
        XCTAssertEqual(compared, .asks(.init(measure: .overview, work: .compare)))
        for message in ["start a run", "what is a good hrv", "remind me to go to bed", "tell me a joke"] {
            let read = await model.sorting(of: message)
            XCTAssertEqual(read, .notRecords, message)
        }
    }

    func testAnUnsureReadingOffersTwoChoices() {
        typealias Question = RecordQuestion
        func outputs(_ measures: [Question.Measure: Float], other: Float = 0) -> [Float] {
            [Float](repeating: 0, count: QuestionSubject.allCases.count) + Question.Measure.allCases.map { measures[$0] ?? 0 } + [0, other]
                + [Question.Work.allCases.count, Question.Activity.allCases.count, Question.Logged.allCases.count].flatMap { [1] + [Float](repeating: 0, count: $0 - 1) }
        }
        XCTAssertEqual(RecordSorting(outputs([.rmssd: 0.9])), .asks(Question(measure: .rmssd, work: .one)))
        XCTAssertEqual(RecordSorting(outputs([.rmssd: 0.4, .recovery: 0.35], other: 0.2)), .either(.rmssd, .recovery))
        XCTAssertEqual(RecordSorting(outputs([.rmssd: 0.3], other: 0.7)), .notRecords)
        XCTAssertEqual(RecordSorting(outputs([.rmssd: 0.2, .recovery: 0.15], other: 0.3)), .unclear)
        XCTAssertEqual(RecordSorting([]), .notRecords)
    }

    /// "Total elevation this month": sure of the measure, unsure of the sport.
    func testASureMeasureIsAnsweredWhenTheSportOrTheSumIsUnsure() {
        typealias Question = RecordQuestion
        func sorting(_ measure: Question.Measure, _ works: [Question.Work: Float], _ sports: [Question.Activity: Float]) -> RecordSorting {
            RecordSorting([Float](repeating: 0, count: QuestionSubject.allCases.count) + Question.Measure.allCases.map { $0 == measure ? 0.93 : 0 } + [0, 0]
                + Question.Work.allCases.map { works[$0] ?? 0 } + Question.Activity.allCases.map { sports[$0] ?? 0 } + Question.Logged.allCases.map { $0 == .none ? 1 : 0 })
        }
        XCTAssertEqual(sorting(.elevation, [.total: 0.81], [.hike: 0.47, .any: 0.32]), .asks(Question(measure: .elevation, work: .total)))
        XCTAssertEqual(sorting(.recovery, [.trend: 0.28, .average: 0.26, .compare: 0.17], [.any: 0.81]), .asks(Question(measure: .recovery, work: .one)))
        XCTAssertEqual(sorting(.pace, [.average: 0.88], [.run: 0.6, .any: 0.2]), .asks(Question(measure: .pace, work: .average, activity: .run)))
    }

    func testAClockTimeAndALimitAreReadFromTheWords() {
        XCTAssertEqual(RecordWords.clock(in: "what was my heart rate at 3am on feb 20"), 180)
        XCTAssertEqual(RecordWords.clock(in: "my heart rate at three"), 180)
        XCTAssertEqual(RecordWords.clock(in: "how many nights was I in bed before eleven"), 1380)
        XCTAssertEqual(RecordWords.clock(in: "around midnight"), 0)
        XCTAssertNil(RecordWords.clock(in: "my sleep over the past 30 days"))
        XCTAssertEqual(RecordWords.limit(in: "how many nights over seven and a half hours in the last 30 days", for: .sleepTime), .init(amount: 450, isBelow: false))
        XCTAssertEqual(RecordWords.limit(in: "nights with hrv under forty five", for: .rmssd), .init(amount: 45, isBelow: true))
        XCTAssertEqual(RecordWords.limit(in: "runs over 10k this year", for: .distance), .init(amount: 10_000, isBelow: false))
        XCTAssertNil(RecordWords.limit(in: "how many nights in the last 30 days", for: .sleepTime))
        XCTAssertEqual(RecordWords.clock(in: "how many days did I wake up before 7", isMorning: true), 420)
        XCTAssertEqual(RecordWords.clock(in: "my heart rate at 7 this morning"), 420)
        XCTAssertEqual(RecordWords.clock(in: "nights in the past 7 days I was in bed before 11"), 1380)
        XCTAssertEqual(RecordWords.withoutClock("my bedtime over the past 7 days"), "my bedtime over the past 7 days")
        XCTAssertEqual(RecordWords.limit(in: "nights since March 3 my hrv was over 60", for: .rmssd), .init(amount: 60, isBelow: false))
        XCTAssertEqual(RecordWords.limit(in: "runs over an hour in 2026", for: .duration), .init(amount: 3600, isBelow: false))
    }

    /// Apple's model wrote the second from the first.
    func testARewordingMayNotSayWhatANumberCountsInNewWords() {
        let answer = "Your recovery score averaged 74 from Sun Feb 1 to Sat Feb 28 (27 nights)."
        XCTAssertFalse(RecordWording.keepsTheFacts("You tagged alcohol on 27 nights in February, with a recovery score averaging 74 from Sun Feb 1 to Sat Feb 28.", of: answer))
        XCTAssertFalse(RecordWording.keepsTheFacts("Your alcohol score averaged 74 from Sun Feb 1 to Sat Feb 28 (27 nights).", of: answer))
        XCTAssertTrue(RecordWording.keepsTheFacts("From Sun Feb 1 to Sat Feb 28, your recovery score averaged 74 (27 nights).", of: "Your recovery score from Sun Feb 1 to Sat Feb 28 averaged 74 (27 nights)."))
    }

    func testARewordingMayNotChangeANumber() {
        let answer = "Your HRV (RMSSD) was 52.8 ms last night."
        XCTAssertTrue(RecordWording.keepsTheFacts("Last night your HRV was 52.8 ms.", of: answer))
        XCTAssertFalse(RecordWording.keepsTheFacts("Last night your HRV was 56.5 ms.", of: answer))
        XCTAssertFalse(RecordWording.keepsTheFacts("Your HRV was good.", of: answer))
        XCTAssertFalse(RecordWording.keepsTheFacts("Your HRV was 52.8 ms the night the clocks changed.", of: answer))
        XCTAssertFalse(RecordWording.keepsTheFacts("Your HRV was 52.8 ms, up 3 ms.", of: answer))
    }
}
