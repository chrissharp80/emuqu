@testable import Emuqu
import SwiftUI
import XCTest

/// Snapshot coverage for the two largest screens in the app.
///
/// `MorningResultsView` (2,558 lines) and `FitnessPostSummaryView` (2,774) are
/// what a user actually looks at after a reading or a workout, and between them
/// they are a meaningful slice of the ~73,000-line view layer that is otherwise
/// barely covered. Three view types were split out of the fitness
/// summary on a "behaviour-preserving by construction" argument;
/// these pin the assembled screen those pieces sit in.
///
/// The environment objects come from a container of each test's own (fresh
/// settings, an empty archive and baseline in a temporary folder), which is
/// also put in force for the test, so a snapshot does not depend on whatever
/// state the app or a previous test left behind.
@MainActor
final class BigScreenSnapshotTests: XCTestCase {
    /// A container over fresh stores in a temporary folder
    /// (`SnapshotTesting.isolatedDependencies`), in force until the test
    /// ends, when the folder is removed.
    private func isolatedDependencies() -> AppDependencies {
        let isolated = SnapshotTesting.isolatedDependencies()
        let installed = AppDependencies.install(isolated.dependencies)
        addTeardownBlock { @MainActor in
            installed.end()
            isolated.discard()
        }
        return isolated.dependencies
    }

    /// Wrapped in a `NavigationStack`: these bodies are scroll content that
    /// lays out to nothing without a container, which the blank guard catches
    /// rather than letting a uniform reference be recorded.
    private func environment(_ view: some View) -> some View {
        let dependencies = isolatedDependencies()
        return NavigationStack { view }
            .environment(\.dependencies, dependencies)
            .environment(collector(over: dependencies))
            .environment(dependencies.app.settingsManager)
            .environment(dependencies.collection.archiveSignal)
            .environment(MorningCoordination())
    }

    /// A collector over `dependencies`, wired as `RRCollector(dependencies:)`
    /// wires the app's, with its raw beat backups in a temporary folder of
    /// the test's own rather than the app's backup store.
    private func collector(over dependencies: AppDependencies) -> RRCollector {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("BigScreenSnapshotTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            do {
                try FileManager.default.removeItem(at: directory)
            } catch {
                // swallow-ok: the folder is temporary and may never have been created.
            }
        }
        let collection = dependencies.collection
        return RRCollector(
            polarManager: PolarManager(), healthKit: collection.healthKitManager,
            archive: dependencies.storage.sessionArchive, rawBackup: TestCollectorStores.rawBackup(in: directory),
            baselineTracker: collection.baselineTracker, settingsManager: dependencies.app.settingsManager,
            archiveSignal: collection.archiveSignal, scoring: collection.sessionScoring,
            services: CollectorServices(dependencies)
        )
    }

    /// Tall enough to hold the trend and history cards below the score: the
    /// part a populated history and a first morning draw differently. At the
    /// device height both captures stop above it and are the same picture.
    private let fullLength = CGSize(width: SnapshotTesting.defaultSize.width, height: 2_400)

    /// The fixture's objects are the container's own, never the app's.
    func testTheFixtureBuildsItsOwnInstances() {
        let dependencies = isolatedDependencies()
        XCTAssertFalse(dependencies.app.settingsManager === AppDependencies.live.app.settingsManager)
        XCTAssertFalse(dependencies.storage.sessionArchive === AppDependencies.live.storage.sessionArchive)
        XCTAssertFalse(dependencies.collection.archiveSignal === AppDependencies.live.collection.archiveSignal)
        XCTAssertTrue(AppDependencies.current.app.settingsManager === dependencies.app.settingsManager)
    }

    /// An accepted overnight as the report opens it: with the sleep frozen at
    /// acceptance. Without a frozen snapshot the screen asks HealthKit for the
    /// night's sleep, and what comes back (an estimate, nothing, or no access)
    /// depends on the simulator running the tests.
    private func acceptedOvernight() -> HRVSession {
        var session = SnapshotFixtures.overnightSession()
        session.sleepSnapshot = SnapshotFixtures.sleepData()
        return session
    }

    func testMorningResultsRenders() {
        let session = acceptedOvernight()
        let recent = (1 ... 5).map { SnapshotFixtures.overnightSession(dayOffset: -$0) }
        assertSnapshot(
            of: environment(
                MorningResultsView(
                    session: session,
                    result: SnapshotFixtures.analysisResult(),
                    recentSessions: recent,
                    onDiscard: {}
                )
            ),
            named: "screen-morning-results",
            size: fullLength
        )
    }

    /// No prior readings is the first-morning state, and the one most likely to
    /// be broken by a change written against a populated trend.
    func testMorningResultsWithNoHistoryRenders() {
        assertSnapshot(
            of: environment(
                MorningResultsView(
                    session: acceptedOvernight(),
                    result: SnapshotFixtures.analysisResult(),
                    recentSessions: [],
                    onDiscard: {}
                )
            ),
            named: "screen-morning-results-no-history",
            size: fullLength
        )
    }

    /// The header says how long ago the workout ended, so the frozen
    /// fixture's "5 years ago" would change as the years pass. Moved forward
    /// by whole days to end between three and four days before the render,
    /// which reads "3 days ago" on every run; nothing else on the screen
    /// depends on the date.
    private func workoutEndedThreeDaysAgo() -> HRVSession {
        let day: TimeInterval = 86_400
        let length: TimeInterval = 2_400
        let days = ((Date().timeIntervalSince(SnapshotFixtures.anchor) - length) / day).rounded(.down) - 3
        return SnapshotFixtures.workoutSession(start: SnapshotFixtures.anchor.addingTimeInterval(days * day))
    }

    func testFitnessPostSummaryRenders() {
        assertSnapshot(
            of: environment(
                FitnessPostSummaryView(
                    session: workoutEndedThreeDaysAgo(),
                    onDone: {}
                )
            ),
            named: "screen-fitness-post-summary"
        )
    }

    /// An iPhone's main thread has 1,008 KB of stack, and the app links with
    /// the same on the simulator. The two largest screens must each stay
    /// within half of it, measured from this test's frame, in this Debug
    /// build: the other half is for the run loop, UIKit's presentation of
    /// the screen and the runtime's own type lookups.
    func testFitnessPostSummaryFitsAPhonesMainThreadStack() throws {
        try assertFitsAPhonesMainThreadStack(
            environment(FitnessPostSummaryView(session: workoutEndedThreeDaysAgo(), onDone: {})), size: fullLength
        )
    }

    func testMorningResultsFitsAPhonesMainThreadStack() throws {
        let recent = (1 ... 5).map { SnapshotFixtures.overnightSession(dayOffset: -$0) }
        try assertFitsAPhonesMainThreadStack(
            environment(MorningResultsView(
                session: acceptedOvernight(), result: SnapshotFixtures.analysisResult(), recentSessions: recent, onDiscard: {}
            )),
            size: fullLength
        )
    }

    /// Opened the way the app opens them, as a sheet with its own navigation
    /// stack over a running window: UIKit's presentation and SwiftUI's first
    /// look at the screen's types share the main thread's stack with it.
    func testBigScreensOpenAsSheetsWithinHalfAPhonesStack() throws {
        let recent = (1 ... 5).map { SnapshotFixtures.overnightSession(dayOffset: -$0) }
        try assertOpensAsASheet(environment(FitnessPostSummaryView(session: workoutEndedThreeDaysAgo(), onDone: {}, onDelete: {})))
        try assertOpensAsASheet(environment(MorningResultsView(
            session: acceptedOvernight(), result: SnapshotFixtures.analysisResult(), recentSessions: recent, onDiscard: {}
        )))
    }

    private struct SheetOpener<Screen: View>: View {
        let screen: Screen
        @State private var isShown = false

        var body: some View {
            Color.clear.onAppear { isShown = true }.sheet(isPresented: $isShown) { screen }
        }
    }

    private func assertOpensAsASheet(_ screen: some View, line: UInt = #line) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let used = try XCTUnwrap(StackHighWater.bytesUsed {
            window.rootViewController = UIHostingController(rootView: SheetOpener(screen: screen))
            window.makeKeyAndVisible()
            RunLoop.main.run(until: Date().addingTimeInterval(3))
        })
        XCTAssertNotNil(window.rootViewController?.presentedViewController, "the premise: the sheet opened", line: line)
        window.isHidden = true
        XCTContext.runActivity(named: "Opening the screen used \(used / 1_024) KB of stack") { _ in }
        XCTAssertLessThan(used, StackHighWater.screenBudget, "opening the screen used \(used / 1_024) KB of stack", line: line)
    }

    private func assertFitsAPhonesMainThreadStack(_ view: some View, size: CGSize, line: UInt = #line) throws {
        var rendered = false
        let used = try XCTUnwrap(StackHighWater.bytesUsed { rendered = SnapshotTesting.render(view, size: size) != nil })
        XCTAssertTrue(rendered, "the premise: the screen renders", line: line)
        XCTContext.runActivity(named: "The screen used \(used / 1_024) KB of stack") { _ in }
        XCTAssertLessThan(used, StackHighWater.screenBudget, "the screen used \(used / 1_024) KB of stack", line: line)
    }
}
