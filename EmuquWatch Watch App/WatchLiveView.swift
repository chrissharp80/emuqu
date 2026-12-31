import SwiftUI
import WatchKit

// Top-level Watch UI. Vertical-paged TabView:
//
//   1. StartScreen — before/between workouts. Pick sport + target zone
//      via full-screen navigation pickers (tap row → list), not the
//      tiny inline wheels, unreadable on a 41 mm face. Start,
//      or open the voice chat on the iPhone.
//   2. LiveMetricsScreen — dense glanceable HR/pace/distance/α1 grid.
//      Shows a prominent PAUSED banner when the session is paused.
//   3. PauseStopScreen — Pause ↔ Resume toggle + End. Dedicated so the
//      buttons can't be fat-fingered from the metrics screen.
//
// When the workout just finished, the whole tree is replaced by
// CompletionScreen — big Save & Done to dismiss the post-workout sheet
// on the phone and reset the Watch back to the Start page.
struct WatchLiveView: View {
    var sessionManager: WatchSessionManager
    var workoutManager: WatchWorkoutManager

    /// TabView selection — bound to the page tags below so we can auto-
    /// jump to the LiveMetrics page when `isRecording` flips true (the
    /// user starts a workout from the iPhone, OR taps Start on the
    /// Watch and iOS sends back the next live snapshot). Without this,
    /// the user would manually have to swipe to see the data they just
    /// asked for.
    @State private var page: TabPage = .start

    /// Stable, never-conditional page identities. Including
    /// `PauseStopScreen` conditionally (gated on `isRecording`) causes
    /// watchOS `AttributeGraph cycle detected` warnings: the TabView
    /// rebuilds its child set inside the same update pass that flips
    /// `isRecording`. Keeping all three pages always present and gating
    /// the *content* internally is the standard SwiftUI fix.
    private enum TabPage: Hashable { case start, live, pauseStop }

    /// The `onChange` sits outside the branch: a workout ending swaps the
    /// pages for `CompletionScreen` in the same update, and a modifier on the
    /// removed pages would never see the change, leaving `page` on Live.
    var body: some View {
        Group {
            if sessionManager.justCompleted {
                completion
            } else {
                pages.tabViewStyle(.verticalPage)
            }
        }
        .onChange(of: sessionManager.isRecording) { _, isRec in followRecording(isRec) }
    }

    private var completion: some View {
        NavigationStack {
            CompletionScreen(sessionManager: sessionManager)
        }
    }

    private var pages: some View {
        TabView(selection: $page) {
            NavigationStack {
                StartScreen(sessionManager: sessionManager)
            }
            .tag(TabPage.start)

            LiveMetricsScreen(sessionManager: sessionManager, workoutManager: workoutManager)
                .tag(TabPage.live)

            PauseStopScreen(sessionManager: sessionManager, workoutManager: workoutManager)
                .tag(TabPage.pauseStop)
        }
    }

    /// A workout starting on either device jumps to the live page so the user
    /// sees their data; one ending returns to the start screen so the next
    /// begins somewhere familiar. Only on transitions — `onChange` gives that.
    private func followRecording(_ isRecording: Bool) {
        if isRecording, page == .start {
            page = .live
        } else if !isRecording, page == .live || page == .pauseStop {
            page = .start
        }
    }
}
