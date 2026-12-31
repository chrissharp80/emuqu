// Returning a tab to its top screen: on a re-tap, on switching to it, and on
// coming back to the app after a long time away (Record excepted).

import SwiftUI

extension MainTabView {
    /// Away this long, the app reopens on the Dashboard's top screen rather
    /// than wherever it was left.
    static let returnToDashboardAfter: TimeInterval = 15 * 60

    /// Tabs whose stack is rebuilt to return to the top. Flo and Record are
    /// left alone: Flo's root is the conversation and Record's screens are
    /// full-screen covers, not pushes.
    static let rebuildableTabs: Set<Tab> = [.dashboard, .fitness, .more]

    /// The identity of a tab's navigation stack. Screens are pushed by
    /// navigation links and `navigationDestination(item:)` held in each
    /// screen's own state, which clearing the bound path does not pop, so a
    /// tab returns to its top by being given a new stack.
    func stackIdentity(_ tab: Tab) -> Int {
        stackGenerations[tab, default: 0]
    }

    /// Rebuilds the tab's stack when something is pushed on it; a tab already
    /// on its top screen keeps its views, so their loaded state survives.
    /// Fitness is left as it is while a workout is running or its summary
    /// waits to be closed: the tab's state holds that summary, and closing it
    /// is what releases the recorder for the next workout.
    func returnToTop(_ tab: Tab) {
        guard Self.rebuildableTabs.contains(tab), pushedTabs.contains(tab) else { return }
        if tab == .fitness, workoutNeedsTheFitnessTab { return }
        // The report's selection lives here, not in the rebuilt stack, so it
        // is cleared or the new stack would push the report straight back.
        if tab == .dashboard { selectedReportSession = nil }
        pushedTabs.remove(tab)
        stackGenerations[tab, default: 0] += 1
    }

    /// Notes the app leaving the foreground; `returnAfterLongAbsence` reads it.
    func noteLeftForeground(_ phase: ScenePhase) {
        if phase == .background { backgroundedAt = .now }
    }

    /// After `returnToDashboardAfter` away, every rebuildable tab goes back to
    /// its top and the Dashboard is shown, unless a workout is running. A
    /// night still recording or waiting on its morning steps shows Record
    /// instead, and Record is never left: it has no pushed screens to get lost
    /// in, and a night's morning flow lives there.
    func returnAfterLongAbsence(now: Date = .now) {
        defer { backgroundedAt = nil }
        guard let left = backgroundedAt,
              Self.isLongAbsence(from: left, to: now),
              !workoutIsRunning else { return }
        Self.rebuildableTabs.forEach(returnToTop)
        selectedTab = Self.tabAfterLongAbsence(from: selectedTab, nightNeedsRecord: nightNeedsTheRecordTab)
    }

    static func tabAfterLongAbsence(from current: Tab, nightNeedsRecord: Bool) -> Tab {
        nightNeedsRecord || current == .record ? .record : .dashboard
    }

    static func isLongAbsence(from left: Date, to now: Date) -> Bool {
        now.timeIntervalSince(left) >= returnToDashboardAfter
    }

    private var workoutIsRunning: Bool {
        guard let phase = dependencies.app.recorderBox.recorder?.lifecycle.phase else { return false }
        return phase == .recording || phase == .finalizing
    }

    /// A night collecting, waiting to be accepted, or in its morning steps.
    private var nightNeedsTheRecordTab: Bool {
        collector.sessionState.isCollecting
            || collector.sessionState.needsAcceptance
            || collector.morningCoordination.morningStatus != nil
    }

    private var workoutNeedsTheFitnessTab: Bool {
        workoutIsRunning || dependencies.app.recorderBox.recorder?.lifecycle.phase == .finished
    }
}
