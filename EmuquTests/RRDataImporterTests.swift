@testable import Emuqu
import os
import XCTest

final class RRDataImporterTests: XCTestCase {
    /// Capture-and-restore, not fire-and-forget.
    ///
    /// `NSTimeZone.default` is **process-global**. A class that sets it to UTC
    /// in `class setUp()` and does not put it back leaks UTC into every test
    /// class that runs after it in the same process. `LiveReadinessTests`
    /// computes "today" from `Date()` against the current calendar, so between
    /// 19:00 and midnight US-Central (when the UTC date is already tomorrow)
    /// its tests would fail.
    private static let savedDefaultTimeZone = OSAllocatedUnfairLock<TimeZone?>(initialState: nil)
    override class func setUp() {
        super.setUp()
        // Pin to UTC so the imported recordingDate / parsed CSV rows
        // resolve to the same calendar day on every machine.
        savedDefaultTimeZone.withLock { $0 = NSTimeZone.default }
        NSTimeZone.default = TestTimeZone.utc
    }

    override class func tearDown() {
        if let saved = savedDefaultTimeZone.withLock({ $0 }) { NSTimeZone.default = saved }
        savedDefaultTimeZone.withLock { $0 = nil }
        super.tearDown()
    }

    // Stored properties rather than implicitly-unwrapped optionals:
    // XCTest builds the test class once per test method, so these are
    // already fresh for every test.
    private var importer = RRDataImporter()

    // MARK: - isEliteHRVSummary

    func testIsEliteHRVSummary_oldFormat() {
        let content = "datetime,rmssd_clean_ms,rmssd_raw_ms,removed_rr_pct,n_rr,rr_min_ms,rr_max_ms,file\n2024-01-15,45.2,48.1,3.2,300,600,1200,session1.csv"
        XCTAssertTrue(importer.isEliteHRVSummary(content))
    }

    func testIsEliteHRVSummary_newFormat() {
        let content = "Member,Type,Position,Date Time Start,Duration,HRV,HR,Rmssd\nJohn,Morning,Seated,2024-01-15 06:30,60,65,58,42.5"
        XCTAssertTrue(importer.isEliteHRVSummary(content))
    }

    func testIsEliteHRVSummary_nonEliteContent() {
        let content = "timestamp,rr_ms\n0,800\n800,750"
        XCTAssertFalse(importer.isEliteHRVSummary(content))
    }

    // MARK: - isFlowHRVMultiSession

    func testIsFlowHRVMultiSession_validFormat() {
        let content = "session_date,timestamp_ms,rr_ms\n2024-01-15_0630,0,800\n2024-01-15_0630,800,750"
        XCTAssertTrue(importer.isFlowHRVMultiSession(content))
    }

    func testIsFlowHRVMultiSession_missingColumns() {
        let content = "timestamp_ms,rr_ms\n0,800\n800,750"
        XCTAssertFalse(importer.isFlowHRVMultiSession(content))
    }

    // MARK: - convertToMilliseconds

    func testConvertToMilliseconds_secondsValue() {
        // Values < 10 are in seconds
        XCTAssertEqual(importer.convertToMilliseconds(0.8), 800)
        XCTAssertEqual(importer.convertToMilliseconds(1.0), 1000)
        XCTAssertEqual(importer.convertToMilliseconds(0.5), 500)
    }

    func testConvertToMilliseconds_alreadyMs() {
        // Values >= 10 are already milliseconds
        XCTAssertEqual(importer.convertToMilliseconds(800.0), 800)
        XCTAssertEqual(importer.convertToMilliseconds(1000.0), 1000)
    }

    func testConvertToMilliseconds_boundaryValue() {
        XCTAssertEqual(importer.convertToMilliseconds(10.0), 10)
        XCTAssertEqual(importer.convertToMilliseconds(9.9), 9900)
    }

    // MARK: - parseJSON

    func testParseJSON_arrayOfNumbers() throws {
        let json = "[800, 750, 810, 790, 800]"
        let (intervals, _, _) = try importer.parseJSON(json)
        XCTAssertEqual(intervals, [800, 750, 810, 790, 800])
    }

    func testParseJSON_arrayOfSeconds() throws {
        let json = "[0.8, 0.75, 0.81]"
        let (intervals, _, _) = try importer.parseJSON(json)
        XCTAssertEqual(intervals, [800, 750, 810])
    }

    func testParseJSON_structuredWithRRKey() throws {
        let json = """
        {"rr": [800, 750, 810], "device": "Polar H10"}
        """
        let (intervals, metadata, _) = try importer.parseJSON(json)
        XCTAssertEqual(intervals, [800, 750, 810])
        XCTAssertEqual(metadata["device"], "Polar H10")
    }

    func testParseJSON_arrayOfDicts() throws {
        let json = """
        [{"rr_ms": 800}, {"rr_ms": 750}, {"rr_ms": 810}]
        """
        let (intervals, _, _) = try importer.parseJSON(json)
        XCTAssertEqual(intervals, [800, 750, 810])
    }

    func testParseJSON_invalidContent() throws {
        XCTAssertThrowsError(try importer.parseJSON("not json at all"))
    }

    // MARK: - parseCSV

    func testParseCSV_singleColumn() throws {
        let csv = "800\n750\n810\n790"
        let (intervals, _, _) = try importer.parseCSV(csv)
        XCTAssertEqual(intervals, [800, 750, 810, 790])
    }

    func testParseCSV_withHeader() throws {
        let csv = "rr_ms\n800\n750\n810"
        let (intervals, _, _) = try importer.parseCSV(csv)
        XCTAssertEqual(intervals, [800, 750, 810])
    }

    func testParseCSV_twoColumnsTimestampAndRR() throws {
        let csv = "timestamp,rr\n0,800\n800,750\n1550,810"
        let (intervals, _, _) = try importer.parseCSV(csv)
        XCTAssertEqual(intervals, [800, 750, 810])
    }

    /// An empty field before the RR column keeps its place, so the RR value
    /// is read from the RR column and not from the one after it.
    func testParseCSV_anEmptyFieldDoesNotShiftTheRRColumn() throws {
        let csv = "time,marker,rr_ms,rr_corrected_ms\n0,,812,790\n812,,830,805\n1642,start,845,820"
        let (intervals, _, _) = try importer.parseCSV(csv)
        XCTAssertEqual(intervals, [812, 830, 845])
    }

    /// A row too short to reach the header's RR column is skipped: its
    /// other columns are not RR.
    func testParseCSV_aRowShortOfTheRRColumnIsSkipped() throws {
        let csv = "time,marker,rr_ms\n0,a,812\n812,790\n1602,b,830"
        let (intervals, _, _) = try importer.parseCSV(csv)
        XCTAssertEqual(intervals, [812, 830])
    }

    /// A quoted field holding the separator is one field.
    func testParseCSV_aQuotedSeparatorStaysInItsField() throws {
        let csv = "note,rr_ms\n\"walk, easy\",812\n\"rest\",830"
        let (intervals, _, _) = try importer.parseCSV(csv)
        XCTAssertEqual(intervals, [812, 830])
    }

    func testParseCSV_emptyContent() throws {
        XCTAssertThrowsError(try importer.parseCSV(""))
    }

    /// A European export separates columns with semicolons. Split on commas,
    /// each row would be one unparseable column ("0;800") and the file would
    /// import no beats, so the exact values prove the ';' separator was used.
    func testParseCSV_semicolonSeparator() throws {
        let csv = "timestamp;rr\n0;800\n800;750\n1550;810"
        let (intervals, _, _) = try importer.parseCSV(csv)
        XCTAssertEqual(intervals, [800, 750, 810])
    }

    /// A comment before the header is not taken for the header: the RR
    /// column is still the one the header names, not a guess at the second
    /// numeric column (here heart rate, then a plausible-looking column).
    func testParseCSV_aLeadingCommentDoesNotHideTheHeader() throws {
        let csv = "# exported 2026-11-20\ntimestamp,hr_bpm,rr_ms\n0,60,812\n812,61,830"
        XCTAssertEqual(try importer.parseCSV(csv).0, [812, 830])
        let decoy = "# exported 2026-11-20\ntimestamp,cadence_spm,rr_ms\n0,700,812\n812,710,830"
        XCTAssertEqual(try importer.parseCSV(decoy).0, [812, 830])
    }

    /// One stray quote mark (here in a comment) does not join every line
    /// after it into one record: the file still imports its beats.
    func testParseCSV_aStrayQuoteDoesNotSwallowTheFile() throws {
        let csv = "# Polar \"H10 export\nrr_ms\n812\n830\n845"
        XCTAssertEqual(try importer.parseCSV(csv).0, [812, 830, 845])
    }

    /// A quote that opens a field and never closes (a note cut off by the
    /// exporting app) leaves the quotes unpaired, so the file is read line
    /// by line: the rows after it still import.
    func testParseCSV_anUnclosedQuotedFieldDoesNotSwallowTheRowsAfterIt() throws {
        let csv = "rr_ms,note\n812,\"strap slipped\n830,ok\n845,ok"
        XCTAssertEqual(try importer.parseCSV(csv).0, [812, 830, 845])
    }

    /// A quote that opens an Elite HRV note and never closes loses only its
    /// own row: the sessions after it still import.
    func testParseEliteHRV_anUnclosedQuoteDoesNotSwallowLaterSessions() throws {
        let csv = """
        Member,Type,Position,Date Time Start,Duration,Notes,HRV,HR,lnRmssd,Rmssd,Nn50,Pnn50,Sdnn
        John,Morning,Seated,2024-01-15 06:30:00,120,"tall,65,60,3.75,42.5,30,18.2,55.1
        John,Morning,Seated,2024-01-16 06:30:00,120,fine,66,59,3.80,44.0,31,18.9,56.0
        John,Morning,Seated,2024-01-17 06:30:00,120,fine,64,61,3.70,41.0,29,17.5,54.2
        """
        let sessions = try importer.parseEliteHRVSummary(csv, fileName: "e.csv").sessions
        XCTAssertEqual(sessions.map(\.rmssd), [44.0, 41.0])
    }

    /// Quotes inside values (heights in a note) are part of the value, so
    /// every row imports, the ones holding them included.
    func testParseEliteHRV_quotesInsideValuesAreKept() throws {
        let csv = """
        Member,Type,Position,Date Time Start,Duration,Notes,HRV,HR,lnRmssd,Rmssd,Nn50,Pnn50,Sdnn
        John,Morning,Seated,2024-01-15 06:30:00,120,5'10",65,60,3.75,42.5,30,18.2,55.1
        John,Morning,Seated,2024-01-16 06:30:00,120,fine,66,59,3.80,44.0,31,18.9,56.0
        John,Morning,Seated,2024-01-17 06:30:00,120,6'1",64,61,3.70,41.0,29,17.5,54.2
        """
        let sessions = try importer.parseEliteHRVSummary(csv, fileName: "e.csv").sessions
        XCTAssertEqual(sessions.map(\.rmssd), [42.5, 44.0, 41.0])
    }

    func testParseCSV_anIntervalMsHeaderNamesTheRRColumn() throws {
        let csv = "Interval (ms),Time (s)\n812,0.0\n830,0.812"
        XCTAssertEqual(try importer.parseCSV(csv).0, [812, 830])
    }

    func testParseCSV_skipsCommentLines() throws {
        let csv = "# This is a comment\nrr\n800\n// Another comment\n750"
        let (intervals, _, _) = try importer.parseCSV(csv)
        XCTAssertEqual(intervals, [800, 750])
    }

    // MARK: - parseCSV: the three load-bearing asymmetries
    //
    // `rrValue`'s doc comment calls these out as easy to "tidy away" by
    // accident. Nothing asserted them until three mutations
    // — range-checking the header column, un-range-checking the two-column
    // guess, and un-range-checking the fallback — all survived a green suite.

    /// A header names the RR column, so the file is unambiguous: the value is
    /// taken verbatim, even outside the physiological range. Filtering here
    /// would silently drop rows the user can see in their own file, with no
    /// explanation.
    func testParseCSV_headerNamedColumnIsTrustedOutsideThePhysiologicalRange() throws {
        let csv = "timestamp,rr\n0,2500\n2500,800"
        let (intervals, _, _) = try importer.parseCSV(csv)
        XCTAssertEqual(intervals, [2500, 800])
    }

    /// A single-column file is equally unambiguous and equally trusted.
    func testParseCSV_singleColumnIsTrustedOutsideThePhysiologicalRange() throws {
        let csv = "2500\n800"
        let (intervals, _, _) = try importer.parseCSV(csv)
        XCTAssertEqual(intervals, [2500, 800])
    }

    /// With no header, "the second column is RR" is only a guess about
    /// `timestamp,rr` exports. A wrong guess must not inject garbage, so this
    /// path IS range-checked: 5000 ms (12 bpm) is dropped, 850 survives.
    func testParseCSV_unheaderedTwoColumnGuessIsRangeChecked() throws {
        let csv = "1,5000\n2,850"
        let (intervals, _, _) = try importer.parseCSV(csv)
        XCTAssertEqual(intervals, [850])
    }

    /// The fallback to column 0 fires when column 1 fails to PARSE — not when
    /// it parses and then fails the range check. Here column 1 parses as 120
    /// (out of range), so the row is dropped; column 0's perfectly valid 850
    /// is deliberately NOT reached.
    func testParseCSV_fallbackDoesNotFireOnARangeFailure() throws {
        let csv = "850,120"
        let (intervals, _, _) = try importer.parseCSV(csv)
        XCTAssertTrue(intervals.isEmpty)
    }

    /// When column 1 genuinely fails to parse, column 0 is tried — and that
    /// path is range-checked, because reaching it means the shape was not what
    /// the file claimed.
    func testParseCSV_fallbackToFirstColumnIsRangeChecked() throws {
        let outOfRange = "5000,xyz"
        XCTAssertTrue(try importer.parseCSV(outOfRange).0.isEmpty)
        let inRange = "850,xyz"
        XCTAssertEqual(try importer.parseCSV(inRange).0, [850])
    }

    // MARK: - parsePlainText

    func testParsePlainText_onePerLine() throws {
        let text = "800\n750\n810\n790"
        let intervals = try importer.parsePlainText(text)
        XCTAssertEqual(intervals, [800, 750, 810, 790])
    }

    func testParsePlainText_spaceSeparated() throws {
        let text = "800 750 810 790"
        let intervals = try importer.parsePlainText(text)
        XCTAssertEqual(intervals, [800, 750, 810, 790])
    }

    func testParsePlainText_skipsComments() throws {
        let text = "# Header\n800\n750\n// Comment\n810"
        let intervals = try importer.parsePlainText(text)
        XCTAssertEqual(intervals, [800, 750, 810])
    }

    /// Plain text drops what is not a beat at all, as CSV does.
    func testParsePlainText_dropsWhatIsNotABeat() throws {
        let text = "800\n0\n750\n-20\n1e30\n810"
        XCTAssertEqual(try importer.parsePlainText(text), [800, 750, 810])
    }

    /// The same beats import the same from plain text and from a CSV
    /// column: an artifact interval outside the physiological range is kept
    /// by both, for validation and artifact detection to judge, so neither
    /// format shortens the timeline the other keeps.
    func testPlainTextAndCSVKeepTheSameBeats() throws {
        let beats = [800, 2600, 750, 250, 810]
        let text = beats.map(String.init).joined(separator: "\n")
        let (fromCSV, _, _) = try importer.parseCSV("rr_ms\n" + text)
        XCTAssertEqual(try importer.parsePlainText(text), beats)
        XCTAssertEqual(fromCSV, beats)
    }

    // MARK: - parseEliteHRVSummary

    func testParseEliteHRVSummary_oldFormat() throws {
        let csv = """
        datetime,rmssd_clean_ms,rmssd_raw_ms,removed_rr_pct,n_rr,rr_min_ms,rr_max_ms,file
        2024-01-15 06:30:00,45.2,48.1,3.2,300,600,1200,session1.csv
        2024-01-16 06:45:00,52.1,55.3,2.8,320,580,1150,session2.csv
        """
        let result = try importer.parseEliteHRVSummary(csv, fileName: "test.csv")
        XCTAssertEqual(result.sessions.count, 2)
        XCTAssertEqual(result.sessions[0].rmssd, 45.2)
        XCTAssertEqual(result.sessions[1].rmssd, 52.1)
        XCTAssertEqual(result.originalFileName, "test.csv")
    }

    func testParseEliteHRVSummary_tooFewLines() throws {
        let csv = "datetime,rmssd_clean_ms"
        XCTAssertThrowsError(try importer.parseEliteHRVSummary(csv, fileName: "test.csv"))
    }

    // MARK: - Elite HRV measured and estimated metrics

    private static let eliteNewFormat = """
    Member,Type,Position,Date Time Start,Duration,HRV,HR,lnRmssd,Rmssd,Nn50,Pnn50,Sdnn
    John,Morning,Seated,2024-01-15 06:30:00,120,65,60,3.75,42.5,30,18.2,55.1
    """

    private static let eliteOldFormat = """
    datetime,rmssd_clean_ms,rmssd_raw_ms,removed_rr_pct,n_rr,rr_min_ms,rr_max_ms,file
    2024-01-15 06:30:00,45.2,48.1,3.2,300,600,1200,session1.csv
    """

    func testEliteNewFormatReadsTheFilesSDNNAndPNN50() throws {
        let summary = try XCTUnwrap(importer.parseEliteHRVSummary(Self.eliteNewFormat, fileName: "e.csv").sessions.first)
        XCTAssertEqual(summary.sdnn, 55.1)
        XCTAssertEqual(summary.pnn50, 18.2)
        XCTAssertFalse(summary.rrRangeStated, "The new format states mean HR, not the RR extremes")

        let result = try XCTUnwrap(importer.createAnalyzedSession(from: summary, originalFileName: "e.csv").analysisResult)
        XCTAssertEqual(result.timeDomain.sdnn, 55.1)
        XCTAssertEqual(result.timeDomain.pnn50, 18.2)
        XCTAssertEqual(result.measuredSDNN, 55.1)
        XCTAssertEqual(result.measuredPNN50, 18.2)
        XCTAssertFalse(result.isEstimated(.sdnn))
        XCTAssertFalse(result.isEstimated(.pnn50))
        XCTAssertTrue(result.isEstimated(.hrRange))
        XCTAssertTrue(result.isEstimated(.sdsd))
        XCTAssertTrue(result.isEstimated(.sd2))
    }

    func testEliteOldFormatMarksWhatTheFileDoesNotState() throws {
        let summary = try XCTUnwrap(importer.parseEliteHRVSummary(Self.eliteOldFormat, fileName: "e.csv").sessions.first)
        XCTAssertNil(summary.sdnn)
        XCTAssertNil(summary.pnn50)
        XCTAssertTrue(summary.rrRangeStated)

        let session = importer.createAnalyzedSession(from: summary, originalFileName: "e.csv")
        let result = try XCTUnwrap(session.analysisResult)
        XCTAssertEqual(result.timeDomain.rmssd, 45.2, "RMSSD is the file's own value")
        XCTAssertTrue(result.isEstimated(.sdnn))
        XCTAssertTrue(result.isEstimated(.pnn50))
        XCTAssertFalse(result.isEstimated(.hrRange), "Both RR extremes are stated")
        XCTAssertNil(result.measuredSDNN)
        XCTAssertNil(result.measuredPNN50)
        XCTAssertNil(result.ansMetrics, "No stress index or readiness is made from RMSSD")
        XCTAssertNil(session.stressIndex)
        XCTAssertEqual(session.importedMetrics?.source, HRVSession.ImportedMetrics.eliteHRVSource)
    }

    func testEliteRowWithNoHeartRateIsSkippedNotGivenOne() {
        let csv = """
        Member,Type,Date Time Start,HRV,Rmssd
        John,Morning,2024-01-15 06:30:00,65,42.5
        """
        XCTAssertThrowsError(try importer.parseEliteHRVSummary(csv, fileName: "e.csv"), "No mean HR and no RR extremes")
    }

    func testEliteRowWithNoBeatCountGetsNoMadeUpCount() throws {
        let csv = """
        datetime,rmssd_clean_ms,rr_min_ms,rr_max_ms
        2024-01-15 06:30:00,45.2,600,1200
        """
        let summary = try XCTUnwrap(importer.parseEliteHRVSummary(csv, fileName: "e.csv").sessions.first)
        XCTAssertNil(summary.beatCount)

        let session = importer.createAnalyzedSession(from: summary, originalFileName: "e.csv")
        let result = try XCTUnwrap(session.analysisResult)
        XCTAssertTrue(result.isEstimated(.beatCount))
        XCTAssertNil(result.measuredCleanBeatCount)
        XCTAssertEqual(result.cleanBeatCountText, "—")
        XCTAssertEqual(session.endDate, session.startDate, "No beat count, no length")
        XCTAssertFalse(session.notes?.contains("100") ?? true)
    }

    func testEliteRowWithABeatCountKeepsIt() throws {
        let summary = try XCTUnwrap(importer.parseEliteHRVSummary(Self.eliteOldFormat, fileName: "e.csv").sessions.first)
        let result = try XCTUnwrap(importer.createAnalyzedSession(from: summary, originalFileName: "e.csv").analysisResult)
        XCTAssertEqual(summary.beatCount, 300)
        XCTAssertFalse(result.isEstimated(.beatCount))
        XCTAssertEqual(result.measuredCleanBeatCount, Int(300 * (1.0 - 3.2 / 100.0)))
    }

    func testEstimatedValueIsMarkedForDisplayAndMeasuredOneIsNot() throws {
        let old = try XCTUnwrap(importer.parseEliteHRVSummary(Self.eliteOldFormat, fileName: "e.csv").sessions.first)
        let estimated = try XCTUnwrap(importer.createAnalyzedSession(from: old, originalFileName: "e.csv").analysisResult)
        let new = try XCTUnwrap(importer.parseEliteHRVSummary(Self.eliteNewFormat, fileName: "e.csv").sessions.first)
        let measured = try XCTUnwrap(importer.createAnalyzedSession(from: new, originalFileName: "e.csv").analysisResult)

        XCTAssertNotEqual(estimated.markingEstimate("81.4 ms", for: .sdnn), "81.4 ms")
        XCTAssertTrue(estimated.markingEstimate("81.4 ms", for: .sdnn).hasPrefix("81.4 ms ("))
        XCTAssertEqual(measured.markingEstimate("55.1 ms", for: .sdnn), "55.1 ms")
    }

    @MainActor func testEstimatedMetricsStayOutOfTheAssistantsHRVRecord() throws {
        let old = try XCTUnwrap(importer.parseEliteHRVSummary(Self.eliteOldFormat, fileName: "e.csv").sessions.first)
        let session = importer.createAnalyzedSession(from: old, originalFileName: "e.csv")
        guard case .record(let fields) = HRVNamespace.hrvRecord(for: session) else {
            return XCTFail("Expected a record")
        }
        XCTAssertNotNil(fields["rmssd_ms"])
        for key in ["sdnn_ms", "pnn50_percent", "sdsd_ms", "sd_hr_bpm", "sd1_ms", "sd2_ms", "sd1_sd2_ratio"] {
            XCTAssertNil(fields[key], "\(key) is an estimate")
        }
        XCTAssertNotNil(fields["window_min_hr_bpm"], "The old format states the RR extremes")
    }

    @MainActor
    func testEstimatedSDNNIsNoPointOnTheSDNNTrendChart() throws {
        let importer = RRDataImporter()
        let old = try XCTUnwrap(importer.parseEliteHRVSummary(Self.eliteOldFormat, fileName: "e.csv").sessions.first)
        let new = try XCTUnwrap(importer.parseEliteHRVSummary(Self.eliteNewFormat, fileName: "e.csv").sessions.first)
        let estimated = importer.createAnalyzedSession(from: old, originalFileName: "e.csv")
        let measured = importer.createAnalyzedSession(from: new, originalFileName: "e.csv")

        XCTAssertNil(TrendsV2View.metricValue(.sdnn, in: estimated))
        XCTAssertEqual(TrendsV2View.metricValue(.sdnn, in: measured), 55.1)
        XCTAssertEqual(TrendsV2View.metricValue(.rmssd, in: estimated), 45.2)
    }

    // MARK: - resolveEliteHRVColumns

    func testResolveEliteHRVColumns_newFormatSDNNAndPNN50() {
        let headers = ["member", "type", "date time start", "hr", "lnrmssd", "rmssd", "nn50", "pnn50", "sdnn"]
        let indices = importer.resolveEliteHRVColumns(headers: headers)
        XCTAssertEqual(indices.rmssd, 5)
        XCTAssertEqual(indices.pnn50, 7)
        XCTAssertEqual(indices.sdnn, 8)
        XCTAssertEqual(indices.hr, 3)
    }

    func testResolveEliteHRVColumns_oldFormat() {
        let headers = ["datetime", "rmssd_clean_ms", "rmssd_raw_ms", "removed_rr_pct", "n_rr", "rr_min_ms", "rr_max_ms", "file"]
        let indices = importer.resolveEliteHRVColumns(headers: headers)
        XCTAssertEqual(indices.date, 0)
        XCTAssertEqual(indices.rmssd, 1)
        XCTAssertEqual(indices.artifactPct, 3)
        XCTAssertEqual(indices.beatCount, 4)
        XCTAssertEqual(indices.rrMin, 5)
        XCTAssertEqual(indices.rrMax, 6)
        XCTAssertEqual(indices.fileName, 7)
    }

    // MARK: - parseFlowHRVMultiSession

    func testParseFlowHRVMultiSession_validData() throws {
        var lines = ["session_date,timestamp_ms,rr_ms"]
        // Generate 70 data points for one session (above 60 beat minimum)
        for i in 0 ..< 70 {
            lines.append("2026-01-25_0443,\(i * 800),800")
        }
        let csv = lines.joined(separator: "\n")
        let result = try importer.parseFlowHRVMultiSession(csv, fileName: "export.csv")
        XCTAssertEqual(result.sessions.count, 1)
        XCTAssertEqual(result.sessions[0].rrIntervals.count, 70)
        XCTAssertEqual(result.sessions[0].sessionDate, "2026-01-25_0443")
    }

    func testParseFlowHRVMultiSession_skipsSmallSessions() throws {
        var lines = ["session_date,timestamp_ms,rr_ms"]
        // Only 10 points — below 60 beat minimum
        for i in 0 ..< 10 {
            lines.append("2026-01-25_0443,\(i * 800),800")
        }
        let csv = lines.joined(separator: "\n")
        XCTAssertThrowsError(try importer.parseFlowHRVMultiSession(csv, fileName: "export.csv"))
    }

    func testParseFlowHRVMultiSession_multipleSessions() throws {
        var lines = ["session_date,timestamp_ms,rr_ms"]
        for i in 0 ..< 70 {
            lines.append("2026-01-25_0443,\(i * 800),800")
        }
        for i in 0 ..< 70 {
            lines.append("2026-01-26_0530,\(i * 750),750")
        }
        let csv = lines.joined(separator: "\n")
        let result = try importer.parseFlowHRVMultiSession(csv, fileName: "export.csv")
        XCTAssertEqual(result.sessions.count, 2)
    }

    // MARK: - Crafted timelines

    /// An Emuqu export of `count` beats of 800 ms for one session, with each
    /// beat's `timestamp_ms` column from `timestamp`.
    private func flowHRVExport(count: Int = 70, timestamp: (Int) -> String) -> String {
        var lines = ["session_date,timestamp_ms,rr_ms"]
        for i in 0 ..< count {
            lines.append("2026-01-25_0443,\(timestamp(i)),800")
        }
        return lines.joined(separator: "\n")
    }

    private func assertRejectsTimestamps(_ csv: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try importer.parseFlowHRVMultiSession(csv, fileName: "export.csv"), file: file, line: line) { error in
            guard case let RRDataImporter.ImportError.invalidTimestamps(session) = error else {
                return XCTFail("expected invalidTimestamps, got \(error)", file: file, line: line)
            }
            XCTAssertEqual(session, "2026-01-25_0443", file: file, line: line)
        }
    }

    /// The defect this pins: a timestamp near the limit of `Int64` was
    /// taken as given, and the synthesised timestamp after it, and the
    /// analysis's `end - start`, overflowed and trapped.
    func testParseFlowHRVMultiSession_rejectsATimestampNearTheInt64Limit() {
        assertRejectsTimestamps(flowHRVExport { i in i == 30 ? "9223372036854775000" : "\(i * 800)" })
    }

    /// Epoch and relative timestamps in one session made a span of decades,
    /// which the frequency-domain resample tried to fill with samples.
    func testParseFlowHRVMultiSession_rejectsEpochTimestampsMixedWithRelativeOnes() {
        assertRejectsTimestamps(flowHRVExport { i in i < 35 ? "\(i * 800)" : "\(1_769_300_000_000 + i * 800)" })
    }

    func testParseFlowHRVMultiSession_rejectsNegativeAndNonIntegerTimestamps() {
        assertRejectsTimestamps(flowHRVExport { i in i == 10 ? "-800" : "\(i * 800)" })
        assertRejectsTimestamps(flowHRVExport { i in i == 10 ? "1e30" : "\(i * 800)" })
        assertRejectsTimestamps(flowHRVExport { i in i == 10 ? "nan" : "\(i * 800)" })
    }

    func testParseFlowHRVMultiSession_acceptsTimestampsUpToAWeek() throws {
        let lastAllowed = RRDataImporter.maximumRecordingSpanMs
        let csv = flowHRVExport { i in i == 69 ? "\(lastAllowed)" : "\(i * 800)" }
        let result = try importer.parseFlowHRVMultiSession(csv, fileName: "export.csv")
        XCTAssertEqual(result.sessions.first?.timestamps.last, lastAllowed)
    }

    /// Older exports have no timestamp column: timestamps are built from the
    /// running RR sum, starting at zero.
    func testParseFlowHRVMultiSession_buildsTimestampsWhenTheExportHasNone() throws {
        let rows = (0 ..< 70).map { _ in "2026-01-25_0443,800" }
        let csv = (["session_date,rr_ms"] + rows).joined(separator: "\n")
        let result = try importer.parseFlowHRVMultiSession(csv, fileName: "export.csv")
        XCTAssertEqual(result.sessions.first?.timestamps.prefix(3), [0, 800, 1_600])
    }

    /// The formats without timestamps get them from the running RR sum, so
    /// that sum must fit one recording too.
    func testValidate_rejectsRRIntervalsAddingUpToMoreThanAWeek() {
        let overAWeek = Array(repeating: 1_000, count: Int(RRDataImporter.maximumRecordingSpanMs / 1_000) + 1)
        XCTAssertThrowsError(try importer.validate(overAWeek)) { error in
            guard case RRDataImporter.ImportError.recordingTooLong = error else {
                return XCTFail("expected recordingTooLong, got \(error)")
            }
        }
        XCTAssertNoThrow(try importer.validate(Array(repeating: 1_000, count: 3_600)))
    }

    func testTimelineErrorsReadAsSentences() {
        XCTAssertFalse((RRDataImporter.ImportError.recordingTooLong.errorDescription ?? "").isEmpty)
        let session = RRDataImporter.ImportError.invalidTimestamps(session: "2026-01-25_0443").errorDescription ?? ""
        XCTAssertTrue(session.contains("2026-01-25_0443"))
    }

    // MARK: - parseDate

    func testParseDate_iso8601() {
        let date = importer.parseDate("2024-01-15T06:30:00Z")
        XCTAssertNotNil(date)
    }

    func testParseDate_dateOnly() {
        let date = importer.parseDate("2024-01-15")
        XCTAssertNotNil(date)
    }

    func testParseDate_invalidString() {
        let date = importer.parseDate("not a date")
        XCTAssertNil(date)
    }

    // MARK: - createSession

    func testCreateSession_setsCorrectFields() {
        let result = RRDataImporter.ImportResult(
            rrIntervals: [800, 750, 810],
            sourceFormat: .csv,
            originalFileName: "test.csv",
            recordingDate: Date(timeIntervalSince1970: 1_700_000_000),
            metadata: [:]
        )
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let session = importer.createSession(from: result, startingAt: start)
        XCTAssertEqual(session.startDate, start)
        XCTAssertNotNil(session.rrSeries)
        XCTAssertEqual(session.rrSeries?.points.count, 3)
        XCTAssertEqual(session.rrSeries?.points[0].rr_ms, 800)
        XCTAssertEqual(session.rrSeries?.points[1].rr_ms, 750)
        XCTAssertEqual(session.rrSeries?.points[2].rr_ms, 810)
        XCTAssertNotNil(session.notes)
        XCTAssertTrue(session.notes?.contains("test.csv") == true)
    }

    func testCreateSession_cumulativeTimestamps() throws {
        let result = RRDataImporter.ImportResult(
            rrIntervals: [800, 750, 810],
            sourceFormat: .csv,
            originalFileName: "test.csv",
            recordingDate: nil,
            metadata: [:]
        )
        let session = importer.createSession(from: result, startingAt: Date(timeIntervalSince1970: 1_700_000_000))
        let points = try XCTUnwrap(session.rrSeries?.points)
        XCTAssertEqual(points[0].t_ms, 0)
        XCTAssertEqual(points[1].t_ms, 800)
        XCTAssertEqual(points[2].t_ms, 1550)
    }

    /// An Emuqu export edited in a spreadsheet can leave a blank timestamp:
    /// the RR value stays in its column and the timestamp is worked out from
    /// the beats before it.
    func testEmuquExportWithABlankTimestampKeepsItsBeats() throws {
        let columns = try RRDataImporter.flowHRVColumns(fromHeaderLine: "session_date,timestamp_ms,rr_ms,session_type")
        let rows: ArraySlice<String> = ["d1,,812,overnight", "d1,,830,overnight"]
        let groups = try RRDataImporter.groupBeatsBySession(dataLines: rows, columns: columns)
        XCTAssertEqual(groups[.init(sessionDate: "d1")]?.map(\.rr), [812, 830])
        XCTAssertEqual(RRDataImporter.sessionTypesBySession(dataLines: rows, columns: columns)[.init(sessionDate: "d1")], .overnight)
    }

    /// A file past the import limit is refused from its size, before any of
    /// it is read into memory.
    func testAFileOverTheLimitIsRefusedBeforeItIsRead() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rr-\(UUID().uuidString).csv")
        try Data(repeating: 0x31, count: 2048).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertNoThrow(try RRDataImporter.requireImportableSize(at: url, maxBytes: 4096))
        XCTAssertThrowsError(try RRDataImporter.requireImportableSize(at: url, maxBytes: 1024)) { error in
            guard case .tooLarge = error as? RRDataImporter.ImportError else { return XCTFail("threw \(error)") }
        }
    }

    // MARK: - parseCSVLine (quoted values)

    func testParseCSVLine_quotedValues() {
        let line = "\"John Doe\",Morning,\"2024-01-15\",45.2"
        let columns = importer.parseCSVLine(line)
        XCTAssertEqual(columns.count, 4)
        XCTAssertEqual(columns[0], "John Doe")
        XCTAssertEqual(columns[2], "2024-01-15")
    }

    func testParseCSVLine_commaInsideQuotes() {
        let line = "\"Doe, John\",Morning,42.5"
        let columns = importer.parseCSVLine(line)
        XCTAssertEqual(columns.count, 3)
        XCTAssertEqual(columns[0], "Doe, John")
    }
}

// MARK: - Bounded reading

extension RRDataImporterTests {
    /// A file whose size cannot be read is refused, not loaded whole.
    func testAFileWhoseSizeCannotBeReadIsRefused() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID().uuidString).csv")
        XCTAssertThrowsError(try RRDataImporter.requireImportableSize(at: url))
    }

    /// One beat more than a single recording can hold, as `count` lines of `row`.
    private static func rows(_ row: String, count: Int = 2_688_001) -> String {
        String(repeating: row + "\n", count: count)
    }

    private func assertTooLarge<T>(_ expression: @autoclosure () throws -> T, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try expression(), file: file, line: line) { error in
            guard case .tooLarge = error as? RRDataImporter.ImportError else {
                return XCTFail("threw \(error)", file: file, line: line)
            }
        }
    }

    /// Text with more beats than one recording can hold is refused while it
    /// is read, instead of being collected whole and judged afterwards.
    func testPlainTextWithMoreBeatsThanOneRecordingIsRefused() {
        assertTooLarge(try importer.parsePlainText(Self.rows("800")))
    }

    func testCSVWithMoreBeatsThanOneRecordingIsRefused() {
        assertTooLarge(try importer.parseCSV("rr_ms\n" + Self.rows("800")))
    }

    /// Timestamps that all sit at zero pass the span check, so the session's
    /// beat count is what stops the read.
    func testAnEmuquSessionWithMoreBeatsThanOneRecordingIsRefused() {
        let csv = "session_date,timestamp_ms,rr_ms\n" + Self.rows("2026-01-25_0443,0,800")
        assertTooLarge(try importer.parseFlowHRVMultiSession(csv, fileName: "export.csv"))
    }

    func testAnEliteSummaryWithMoreRowsThanTheLimitIsRefused() {
        let csv = "datetime,rmssd_clean_ms,rmssd_raw_ms,removed_rr_pct,n_rr\n" + Self.rows("x", count: 350_401)
        assertTooLarge(try importer.parseEliteHRVSummary(csv, fileName: "e.csv"))
    }

    /// The beat bound is the most a recording `validate` accepts can hold:
    /// a week of beats at the shortest physiological interval, with up to a
    /// quarter more outside the range.
    func testTheBeatBoundIsWhatTheLongestAcceptedRecordingHolds() {
        XCTAssertEqual(RRDataImporter.maxBeatsPerRecording, 2_688_000)
        XCTAssertEqual(RRDataImporter.maxSingleRecordingBytes, 2_688_000 * 64)
    }

    func testJSONWithMoreValuesThanTheBoundIsRefusedBeforeDecoding() {
        assertTooLarge(try RRDataImporter.requireJSONValueCount("[800,810,820,830]", maxValues: 3))
        XCTAssertNoThrow(try RRDataImporter.requireJSONValueCount("[800,810,820,830]", maxValues: 5))
    }

    func testSingleRecordingTextPastTheByteCapIsRefused() {
        assertTooLarge(try RRDataImporter.requireSingleRecordingSize("800\n810\n", maxBytes: 7))
        XCTAssertNoThrow(try RRDataImporter.requireSingleRecordingSize("800\n810\n", maxBytes: 8))
    }

    /// The record reader splits quote-aware records the way the parsers
    /// read them: a line break inside a quoted field stays in its record.
    func testRecordsKeepALineBreakInsideAQuotedField() {
        let records = Array(RRDataImporter.ImportRecords(content: "a,\"x\ny\"\r\nb", quoteAware: true))
        XCTAssertEqual(records, ["a,\"x\ny\"", "", "b"])
        XCTAssertEqual(Array(RRDataImporter.ImportRecords(content: "a\nb\n", quoteAware: false)), ["a", "b", ""])
    }
}

// MARK: - Emuqu RR export identity

extension RRDataImporterTests {
    /// A recording of `count` beats of 800 ms starting at `start`, as the
    /// archive holds it.
    private func recordedSession(start: Date, count: Int = 70, type: SessionType = .overnight) -> (HRVSession, RRSeries) {
        var session = HRVSession(startDate: start, sessionType: type)
        let points = (0 ..< count).map { RRPoint(t_ms: Int64($0 * 800), rr_ms: 800) }
        let series = RRSeries(points: points, sessionId: session.id, startDate: start)
        session.rrSeries = series
        return (session, series)
    }

    /// The export file the RR CSV export writes for `sessions`, as the
    /// exporting phone in `timeZone` writes it.
    private func exportedRRCSV(_ sessions: [(HRVSession, RRSeries)], in timeZone: TimeZone) -> String {
        RRDataImporter.emuquRRExportHeader + "\n"
            + sessions.map { ExportDataView.rrCSVRows(for: $0.0, series: $0.1, timeZone: timeZone) }.joined()
    }

    /// Parses `csv` as a phone in `timeZone` would.
    private func importRRCSV(_ csv: String, in timeZone: TimeZone) throws -> RRDataImporter.FlowHRVMultiSessionResult {
        let saved = NSTimeZone.default
        NSTimeZone.default = timeZone
        defer { NSTimeZone.default = saved }
        return try importer.parseFlowHRVMultiSession(csv, fileName: "export.csv")
    }

    private static let losAngeles = TimeZone(identifier: "America/Los_Angeles") ?? .gmt

    /// A recording exported in New York and imported in Los Angeles keeps its
    /// start to the second, rather than moving by the zones' difference.
    func testAnRRExportImportedInAnotherTimeZoneKeepsTheExactStart() throws {
        let start = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-01-25T04:31:15Z"))
        let csv = exportedRRCSV([recordedSession(start: start)], in: TestTimeZone.newYork)
        let result = try importRRCSV(csv, in: Self.losAngeles)
        XCTAssertEqual(result.sessions.count, 1)
        XCTAssertEqual(result.sessions.first?.date, start)
        XCTAssertEqual(result.sessions.first?.rrIntervals.count, 70)
    }

    /// The two 01:30s of the night New York's clocks go back are two
    /// recordings, each at its own instant, not one with both sets of beats.
    func testTwoRecordingsAtTheSameLocalTimeOnAFallBackNightImportAsTwo() throws {
        let first = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-01T01:30:00-04:00"))
        let second = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-01T01:30:00-05:00"))
        let csv = exportedRRCSV([recordedSession(start: first), recordedSession(start: second)], in: TestTimeZone.newYork)
        let result = try importRRCSV(csv, in: TestTimeZone.newYork)
        XCTAssertEqual(result.sessions.map(\.date), [first, second])
        XCTAssertEqual(Set(result.sessions.map(\.sessionDate)).count, 2, "Each row names its own recording's instant")
        XCTAssertEqual(result.sessions.map(\.rrIntervals.count), [70, 70])
        XCTAssertEqual(result.sessions.map { $0.timestamps.first }, [0, 0])
    }

    /// A row costs the 10 characters the offset instant adds to the legacy
    /// minute, the wall-clock cell and the removed-beat cell (both empty for
    /// a beat the sensor recorded itself with nothing removed before it), and
    /// nothing more.
    func testAnRRExportRowGrowsOnlyByTheOffsetInstantAndTheTwoBeatCells() throws {
        let (session, series) = recordedSession(start: Date(timeIntervalSince1970: 1_793_511_000), count: 1)
        let row = ExportDataView.rrCSVRows(for: session, series: series, timeZone: TestTimeZone.newYork)
        XCTAssertEqual(row, "2026-11-01T01:30:00-04:00,0,800,overnight,,\n")
        XCTAssertEqual(row.utf8.count - "2026-11-01_0130,0,800,overnight\n".utf8.count, 12)
    }

    /// A file from an older export (local minute, no offset) still
    /// imports, read in the importing phone's time zone.
    func testALegacyRRExportStillImports() throws {
        let rows = (0 ..< 70).map { "2026-01-25_0443,\($0 * 800),800,nap" }
        let csv = (["session_date,timestamp_ms,rr_ms,session_type"] + rows).joined(separator: "\n")
        let result = try importRRCSV(csv, in: TestTimeZone.newYork)
        let session = try XCTUnwrap(result.sessions.first)
        XCTAssertEqual(result.sessions.count, 1)
        XCTAssertEqual(session.date, ISO8601DateFormatter().date(from: "2026-01-25T04:43:00-05:00"))
        XCTAssertEqual(session.sessionType, .nap)
        XCTAssertEqual(session.timestamps.prefix(3), [0, 800, 1_600])
    }

    /// Two recordings an older export wrote under one `session_date` (the
    /// fall-back night's two 01:30s) are split where the timestamps restart,
    /// each starting at its own 01:30, not sorted together into one.
    func testALegacyRRExportWithTwoRecordingsUnderOneKeyIsSplit() throws {
        let first = (0 ..< 70).map { "2026-11-01_0130,\($0 * 800),800,overnight" }
        let second = (0 ..< 80).map { "2026-11-01_0130,\($0 * 750),750,overnight" }
        let csv = (["session_date,timestamp_ms,rr_ms,session_type"] + first + second).joined(separator: "\n")
        let result = try importRRCSV(csv, in: TestTimeZone.newYork)
        XCTAssertEqual(result.sessions.map(\.rrIntervals.count), [70, 80])
        XCTAssertEqual(result.sessions.map { Set($0.rrIntervals) }, [[800], [750]])
        let starts = ["2026-11-01T01:30:00-04:00", "2026-11-01T01:30:00-05:00"].compactMap { ISO8601DateFormatter().date(from: $0) }
        XCTAssertEqual(result.sessions.map(\.date), starts)
    }
}

// MARK: - Elite HRV mean RR, mean HR and length

extension RRDataImporterTests {
    /// The older format states no mean HR: mean RR is the midpoint of the RR
    /// extremes, and it, the mean HR and the length made from it are marked.
    func testEliteMeanRRMeanHRAndLengthFromTheRRExtremesAreMarkedEstimated() throws {
        let summary = try XCTUnwrap(importer.parseEliteHRVSummary(Self.eliteOldFormatForMeans, fileName: "e.csv").sessions.first)
        let session = importer.createAnalyzedSession(from: summary, originalFileName: "e.csv")
        let result = try XCTUnwrap(session.analysisResult)
        XCTAssertTrue(result.isEstimated(.meanRR))
        XCTAssertTrue(result.isEstimated(.meanHR))
        XCTAssertTrue(result.isEstimated(.duration))
        XCTAssertTrue(result.markingEstimate("900 ms", for: .meanRR).hasPrefix("900 ms ("))
        XCTAssertTrue(result.markingEstimate("67 bpm", for: .meanHR).hasPrefix("67 bpm ("))
        XCTAssertNil(result.measured(result.timeDomain.meanHR, as: .meanHR))
        XCTAssertNil(VitalsDetailV2View.strapMeanHR(of: session), "An estimated mean HR is no point on the HR chart")
    }

    /// A row that states mean HR and duration is read as stated: its mean HR,
    /// not one from the midpoint of its RR extremes, and its own length.
    func testEliteRowWithAMeanHRAndDurationUsesThem() throws {
        let csv = """
        Date Time Start,Duration,HR,Rmssd,rr_min_ms,rr_max_ms,n_rr
        2024-01-15 06:30:00,300,60,42.5,600,1200,100
        """
        let summary = try XCTUnwrap(importer.parseEliteHRVSummary(csv, fileName: "e.csv").sessions.first)
        let session = importer.createAnalyzedSession(from: summary, originalFileName: "e.csv")
        let result = try XCTUnwrap(session.analysisResult)
        XCTAssertEqual(result.timeDomain.meanHR, 60, accuracy: 1e-9)
        XCTAssertEqual(result.timeDomain.meanRR, 1_000, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(session.endDate).timeIntervalSince(session.startDate), 300, accuracy: 1e-6)
        XCTAssertNil(result.estimatedMetrics?.first { ["meanRR", "meanHR", "duration"].contains($0) })
    }

    private static let eliteOldFormatForMeans = """
    datetime,rmssd_clean_ms,rmssd_raw_ms,removed_rr_pct,n_rr,rr_min_ms,rr_max_ms,file
    2024-01-15 06:30:00,45.2,48.1,3.2,300,600,1200,session1.csv
    """
}

// MARK: - Slash date order

extension RRDataImporterTests {
    /// The day and month of a row's date, in UTC (the class pins it).
    private func dayAndMonth(_ date: Date) -> [Int] {
        let parts = Calendar.current.dateComponents(in: TestTimeZone.utc, from: date)
        return [parts.day ?? 0, parts.month ?? 0]
    }

    /// One date in the file with a first field over 12 makes the whole file
    /// day/month: the 13th of May imports, and 05/04 in the same file is the
    /// 5th of April, not the 4th of May.
    func testParseEliteHRV_aDayOver12MakesTheWholeFileDayMonth() throws {
        let csv = """
        Date Time Start,HR,Rmssd
        05/04/2024 06:30:00,60,40.0
        13/05/2024 06:30:00,61,41.0
        """
        let sessions = try importer.parseEliteHRVSummary(csv, fileName: "e.csv").sessions
        XCTAssertEqual(sessions.map(\.rmssd), [40.0, 41.0], "the 13/05 row must import")
        XCTAssertEqual(sessions.map { dayAndMonth($0.date) }, [[5, 4], [13, 5]])
    }

    /// A file whose slash dates are all ambiguous keeps the month/day order
    /// of Elite HRV, a US app.
    func testParseEliteHRV_anAllAmbiguousFileKeepsMonthDay() throws {
        let csv = """
        Date Time Start,HR,Rmssd
        05/04/2024 06:30:00,60,40.0
        12/11/2024 06:30:00,61,41.0
        """
        let sessions = try importer.parseEliteHRVSummary(csv, fileName: "e.csv").sessions
        XCTAssertEqual(sessions.map { dayAndMonth($0.date) }, [[4, 5], [11, 12]])
    }

    /// A JSON file's one date decides its own order.
    func testParseDate_aDayOver12IsReadDayMonth() throws {
        let date = try XCTUnwrap(importer.parseDate("13/05/2024", slashOrder: RRDataImporter.slashDateOrder(of: ["13/05/2024"])))
        XCTAssertEqual(dayAndMonth(date), [13, 5])
    }

    /// The debug log, kept on disk and exported from Settings, names a picked
    /// file's type and never its name, which is the user's own text. A
    /// file-system error, whose description names the file, is logged by its
    /// domain and code.
    func testTheImportLogNeverNamesThePickedFile() {
        let url = URL(fileURLWithPath: "/tmp/Jane Doe night.csv")
        XCTAssertEqual(ImportErrorLog.file(url), "a .csv file")
        XCTAssertEqual(ImportErrorLog.file(URL(fileURLWithPath: "/tmp/Jane.Doe")), "a file of another type", "a name's tail is not a type")
        XCTAssertEqual(ImportErrorLog.file(named: "Jane.Doe"), "a file of another type")
        let quoted = RRDataImporter.ImportError.invalidTimestamps(session: "Jane Doe's night")
        XCTAssertFalse(ImportErrorLog.describe(quoted).contains("Jane"), "an import error's text taken from the file is not logged")
        let error = NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoSuchFileError, userInfo: [NSFilePathErrorKey: url.path])
        XCTAssertTrue(error.localizedDescription.contains("Jane Doe"), "Sanity: the error's description names the file")
        let logged = ImportErrorLog.describe(error)
        XCTAssertFalse(logged.contains("Jane"), logged)
        XCTAssertTrue(logged.hasSuffix("code \(NSFileReadNoSuchFileError)"), logged)
    }
}
