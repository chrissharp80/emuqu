@testable import Emuqu
import XCTest

/// Free text a model passes to a tool that stores it (a trail label, a route
/// or contact name, a memory fact, a session note) is cleaned before it is
/// shown in the app's question or kept: no control characters, no direction
/// overrides, and no line breaks in a one-line field. A Get Me Back label,
/// kept without a question, is also cut to a label's length and kept only
/// when the user's own message names it.
@MainActor
final class FactTextArgumentTests: XCTestCase {
    func testOneLineFieldsLoseLineBreaksAndControlCharacters() {
        XCTAssertEqual(FactTextArgument.singleLine("Lake\nloop\r\n\tnorth"), "Lake loop north")
        XCTAssertEqual(FactTextArgument.singleLine("Lake\u{07}\u{1B}[2J loop\u{0}"), "Lake[2J loop")
        XCTAssertEqual(FactTextArgument.singleLine("  Lake \u{2028} loop  "), "Lake loop")
        XCTAssertEqual(FactTextArgument.singleLine(nil), "")
    }

    /// A right-to-left override makes a label read differently from what it
    /// holds; joiners stay, since emoji need them.
    func testDirectionOverridesGoAndJoinersStay() {
        XCTAssertEqual(FactTextArgument.singleLine("evil\u{202E}txt.exe\u{2066}x\u{2069}"), "eviltxt.exex")
        XCTAssertEqual(FactTextArgument.singleLine("Family 👨\u{200D}👩\u{200D}👧 walk"), "Family 👨\u{200D}👩\u{200D}👧 walk")
    }

    func testNotesKeepTheirLinesAndLoseControlCharacters() {
        XCTAssertEqual(FactTextArgument.multiLine("Slept badly.\r\nWoke at 3.\u{1B}\u{08}"), "Slept badly.\nWoke at 3.")
        XCTAssertEqual(FactTextArgument.multiLine("\n\n Note \n"), "Note")
    }

    func testALabelIsCutToItsLimit() {
        XCTAssertEqual(FactTextArgument.label(String(repeating: "a", count: 200), limit: 80)?.count, 80)
        XCTAssertNil(FactTextArgument.label(" \n\u{07} ", limit: 80))
    }

    // MARK: - Get Me Back label

    func testATrailLabelTheUserNamedIsKeptCleaned() {
        let label = AppTaskNamespace.trailLabel("Lake\nloop", latestUserMessage: "Start Get Me Back and call it lake loop")
        XCTAssertEqual(label, "Lake loop")
    }

    /// A label the model took from something it read is never stored: the
    /// trail starts unlabelled.
    func testATrailLabelTheUserNeverSaidIsDropped() {
        XCTAssertNil(AppTaskNamespace.trailLabel("Visit evil.example for directions", latestUserMessage: "Start Get Me Back"))
        XCTAssertNil(AppTaskNamespace.trailLabel("car", latestUserMessage: "This trail is scary"), "a label must be whole words of the message")
        XCTAssertNil(AppTaskNamespace.trailLabel("Lake loop", latestUserMessage: nil))
    }

    func testATrailLabelIsAtMostARouteNamesLength() {
        let long = Array(repeating: "lake", count: 40).joined(separator: " ")
        let label = AppTaskNamespace.trailLabel(long, latestUserMessage: "call it " + long)
        XCTAssertEqual(AppTaskNamespace.maxTrailLabelLength, RoutesLibraryNamespace.maxRouteNameLength)
        XCTAssertLessThanOrEqual(label?.count ?? .max, AppTaskNamespace.maxTrailLabelLength)
    }

    // MARK: - Session notes

    /// The question for a note that replaces another names the new text, so
    /// the user agrees to what is kept.
    func testReplacingANoteNamesTheNewNote() {
        let question = SessionEditNamespace.noteQuestion("Slept at my parents'", replacing: "Late dinner", day: "Nov 3")
        XCTAssertTrue(question.contains("Slept at my parents'"), question)
        XCTAssertTrue(question.contains("Late dinner"), question)
    }

    /// Clearing a note asks to remove it, naming the note and the reading's
    /// day, never to "replace" it with nothing shown.
    func testClearingANoteAsksToRemoveItFromThatReading() {
        let question = SessionEditNamespace.noteQuestion("", replacing: "Late dinner", day: "Nov 3")
        XCTAssertEqual(question, String(localized: "Remove the note “\("Late dinner")” from your reading from \("Nov 3")?", bundle: LanguageManager.appBundle))
        XCTAssertTrue(question.contains("Nov 3"), question)
    }

    /// A morning rating's question names the tags it saves, and the tags a
    /// rating without any removes from the night.
    func testAMorningRatingNamesTheTagsItStoresOrRemoves() {
        let tagged = SessionEditNamespace.morningFeelingQuestion(2, tags: [.hangover], replacing: [], day: "Nov 3")
        XCTAssertTrue(tagged.contains(MorningFeelingTag.hangover.localizedLabel), tagged)
        let clearing = SessionEditNamespace.morningFeelingQuestion(4, tags: [], replacing: [.infection], day: "Nov 3")
        XCTAssertTrue(clearing.contains(MorningFeelingTag.infection.localizedLabel), clearing)
        let plain = SessionEditNamespace.morningFeelingQuestion(4, tags: [], replacing: [], day: "Nov 3")
        XCTAssertFalse(plain.contains("tag"), plain)
    }

    /// A workout rating names the workout and the note it saves; with no
    /// note it asks about the rating alone and leaves the stored note.
    func testAWorkoutRatingNamesItsNoteAndKeepsTheStoredOneWithout() {
        let withNote = SessionEditNamespace.workoutFeelingQuestion(3, note: "legs heavy", replacing: "", day: "Nov 3")
        XCTAssertTrue(withNote.contains("legs heavy"), withNote)
        let without = SessionEditNamespace.workoutFeelingQuestion(3, note: nil, replacing: "felt fine", day: "Nov 3")
        XCTAssertEqual(without, String(localized: "Rate your workout from \("Nov 3") \(3) out of 5?", bundle: LanguageManager.appBundle))
    }

    /// A workout rating whose note replaces or removes the one the workout
    /// holds names that note, so the yes covers what is lost.
    func testAWorkoutRatingNamesTheNoteItReplacesOrRemoves() {
        let replacing = SessionEditNamespace.workoutFeelingQuestion(3, note: "legs heavy", replacing: "felt fine", day: "Nov 3")
        XCTAssertTrue(replacing.contains("legs heavy") && replacing.contains("felt fine"), replacing)
        let removing = SessionEditNamespace.workoutFeelingQuestion(3, note: "", replacing: "felt fine", day: "Nov 3")
        XCTAssertTrue(removing.contains("felt fine"), removing)
        XCTAssertNotEqual(removing, SessionEditNamespace.workoutFeelingQuestion(3, note: nil, replacing: "felt fine", day: "Nov 3"))
        let same = SessionEditNamespace.workoutFeelingQuestion(3, note: "felt fine", replacing: "felt fine", day: "Nov 3")
        XCTAssertEqual(same, SessionEditNamespace.workoutFeelingQuestion(3, note: nil, replacing: "felt fine", day: "Nov 3"))
    }

    func testOverlongTagsAndNotesAreRefused() {
        XCTAssertNotNil(SessionEditNamespace.tooLong("tag", String(repeating: "t", count: SessionEditNamespace.maxTagLength + 1), limit: SessionEditNamespace.maxTagLength))
        XCTAssertNil(SessionEditNamespace.tooLong("tag", "alcohol", limit: SessionEditNamespace.maxTagLength))
    }

    /// "051" wrapped in a right-to-left override renders as "150". The alert
    /// is parsed from the text the question shows, so the number the user
    /// reads is the number the alert holds, and the spoken cue is that text.
    func testABidiWrappedAlertParsesToTheNumberTheQuestionShows() throws {
        let raw = "keep my heart rate under \u{202E}051\u{202C}"
        let text = WorkoutControlNamespace.alertText(raw)
        let question = WorkoutControlNamespace.addAlertQuestion(text)
        let alert = try XCTUnwrap(WorkoutThreshold.parsePlainText(text, languageCode: "en"))
        XCTAssertFalse(question.unicodeScalars.contains { (0x202A ... 0x202E).contains($0.value) }, question)
        let shown = question.split(whereSeparator: { !$0.isNumber }).compactMap { Double($0) }
        XCTAssertEqual(shown, [alert.value], question)
        XCTAssertEqual(alert.value, 51)
        XCTAssertEqual(alert.userCue, text)
    }
}
