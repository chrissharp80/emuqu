@testable import Emuqu
import XCTest

/// The times a question names, as the days its records are filed under.
@MainActor
final class RecordTimesTests: XCTestCase {
    private let times = RecordTimes()

    private func days(_ question: String, on today: String) throws -> [String]? {
        let now = try XCTUnwrap(FactLocalDay.formatter().date(from: today)).addingTimeInterval(12 * 3600)
        guard case let .days(days) = times.reading(of: question, now: now) else { return nil }
        return days.map(\.period)
    }

    func testTimesPeopleName() throws {
        // Asked on a Wednesday.
        let expected: [(String, [String])] = [
            ("hrv last night", ["2026-12-09"]), ("my run yesterday", ["2026-12-08"]), ("yesterdays run", ["2026-12-08"]), ("tuesday’s run", ["2026-12-08"]),
            ("sleep this week", ["2026-12-07..2026-12-09"]), ("sleep last week", ["2026-11-30..2026-12-06"]), ("sleep the past week", ["2026-12-03..2026-12-09"]),
            ("sleep the past 7 days", ["2026-12-03..2026-12-09"]), ("the last 3 nights", ["2026-12-07..2026-12-09"]), ("this month", ["2026-12-01..2026-12-09"]),
            ("hrv in march", ["2026-03-01..2026-03-31"]), ("recovery on january 5th", ["2026-01-05"]), ("runs since december 2", ["2026-12-02..2026-12-09"]),
            ("feb 1 to feb 20", ["2026-02-01..2026-02-20"]), ("my hrv", []), ("recovery the first week of january", ["2026-01-01..2026-01-07"]), ("last night vs november 20", ["2026-12-09", "2026-11-20"])
        ]
        for (question, want) in expected { XCTAssertEqual(try days(question, on: "2026-12-09"), want, question) }
    }

    func testANightBelongsToTheMorningItEnded() throws {
        XCTAssertEqual(try days("sleep on friday night", on: "2026-12-09"), ["2026-12-05"])
        XCTAssertEqual(try days("the night of february 7", on: "2026-03-01"), ["2026-02-08"])
        XCTAssertEqual(try days("christmas night vs new years eve", on: "2026-01-05"), ["2025-12-26", "2026-01-01"])
    }

    func testLastMonthIsTheMonthBeforeOnEveryDay() throws {
        for (today, want) in [("2026-10-31", "2026-09-01..2026-09-30"), ("2026-03-29", "2026-02-01..2026-02-28"), ("2028-03-30", "2028-02-01..2028-02-29"), ("2026-12-31", "2026-11-01..2026-11-30")] {
            XCTAssertEqual(try days("hrv last month", on: today), [want], today)
        }
    }

    func testSeasonsWeekendsAndCountedNights() throws {
        XCTAssertEqual(try days("lowest hrv this winter", on: "2026-03-01"), ["2025-12-01..2026-02-28"])
        XCTAssertEqual(try days("my runs last summer", on: "2026-07-10"), ["2025-06-01..2025-08-31"])
        XCTAssertEqual(try days("the night before last", on: "2026-03-01"), ["2026-02-28"])
        XCTAssertEqual(try days("the night of feb 7 into feb 8", on: "2026-03-01"), ["2026-02-08"])
        XCTAssertEqual(try days("two nights ago", on: "2026-12-09"), ["2026-12-08"])
        XCTAssertEqual(try days("last night than the night before", on: "2026-12-09"), ["2026-12-09", "2026-12-08"])
        XCTAssertEqual(try days("over the weekend", on: "2026-12-09"), ["2026-12-05..2026-12-06"])
        let july = try XCTUnwrap(FactLocalDay.formatter().date(from: "2026-07-10"))
        XCTAssertEqual(RecordTimeWords.forRecognizer("this winter", now: july, region: .australia), "from 2026-06-01 to 2026-07-10")
    }

    func testGettingLaterIsAboutTheBedtime() throws {
        XCTAssertEqual(try days("is my bedtime getting later in march", on: "2026-03-24"), ["2026-03-01..2026-03-24"])
        XCTAssertEqual(try days("am i waking up earlier this month", on: "2026-12-09"), ["2026-12-01..2026-12-09"])
    }

    func testAMessageThatIsOnlyATime() throws {
        let now = try XCTUnwrap(FactLocalDay.formatter().date(from: "2026-12-09")).addingTimeInterval(12 * 3600)
        for message in ["and yesterday?", "What about last week?", "how about march 3rd"] { XCTAssertTrue(times.namesOnlyATime(message, now: now), message) }
        for message in ["and my sleep yesterday?", "what about my runs last week", "and deep sleep?"] { XCTAssertFalse(times.namesOnlyATime(message, now: now), message) }
    }

    func testATimeItCannotPlaceIsNotGuessed() throws {
        XCTAssertNil(try days("sleep next friday", on: "2026-03-01"))
    }
}
