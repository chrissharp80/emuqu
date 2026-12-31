import CoreLocation
import MapKit
import SwiftUI

// MARK: - WorkoutPreflightView
//
// The Fitness tab's pre-flight ("plan + start") surface. **Single
// ScrollView, no nesting.** Reads its state from the
// `WorkoutPlanModel` injected via `.environment(_:)` so a parent
// re-render cannot wipe state mid-flow.
//
// Layout, top to bottom (per UX research — Strava / Polar Beat /
// Apple Watch Workout / AllTrails / Komoot all converged on this):
//
//   1. Sport chips, horizontal — single tap, never a navigation step
//   2. Strap status pill, top-right — colored badge, NEVER blocks the
//      screen, tap opens sensor-management sheet (not modal planning)
//   3. Route card — segmented "My routes / Find new", default My routes,
//      mini map preview, tap-to-pick. Empty state when nothing saved.
//   4. Coaching DisclosureGroup — collapsed by default, one-line
//      summary when collapsed. Holds intervals + zone + threshold
//      cues so the casual user isn't overwhelmed
//   5. Start button, directly under the sport row — dominant CTA, tap
//      fires the strap-aware start sequence (kicks a strap reconnect in the
//      background if needed and starts at once, never waiting for it).
//      Disabled while a workout is recording or finalizing.
//
// **What this design fixes** vs the broken inline experiment:
//   • State lives on @Observable model, not @State on the view, so
//     parent re-renders can't reset sport / route / threshold picks
//   • Single ScrollView — no nested-scroll .onAppear suppression
//   • Strap is a pill, not a gate — user can plan from the couch
//   • Single Start button gated on the recorder's phase — can't
//     double-fire and produce "already in progress"
struct WorkoutPreflightView: View {
    @Environment(\.dependencies) var dependencies
    @Environment(WorkoutPlanModel.self) var plan
    /// Resolves the sport colour for the Start label's contrast check.
    @Environment(\.self) var environment
    var collector: RRCollector
    /// The live workout recorder. The Start button reads its `phase`, so the
    /// body re-renders when recording transitions.
    var recorder: WorkoutRecorder
    let onStart: (Sport, Int?, WorkoutRecorder.HRSource, IntervalPlan?, [WorkoutThreshold], Route?) -> Void

    var body: some View {
        // Ordered per the Nintendo-joystick
        // playbook (research doc §"discipline of demotion"). Start is
        // the dominant CTA and sits immediately below the sport row;
        // route + coaching are progressive-disclosure surfaces beneath
        // it. Indoor sports never need a route, and most casual users
        // never need the coaching panel — both should be one tap away,
        // not in your face. Putting the route card
        // (with map preview, picker, GPX import) right under the sport
        // chips dominates the screen for sessions that don't use it.
        VStack(alignment: .leading, spacing: 14) {
            sportRow
            if plan.selectedSport.takesEffortTags { WorkoutEffortTagsRow(plan: plan) }
            startButton
            routeDisclosure
            coachingDisclosure
        }
        // What a start of the picked sport would build on the tap (the GPS
        // stack, the Zwift peripheral manager) is built here, so the tap
        // only starts it.
        .task(id: plan.selectedSport) { prepareStart(for: plan.selectedSport) }
    }

    // MARK: - Section 1: sport row (chips + strap pill)

    private var sportRow: some View {
        HStack(alignment: .center, spacing: 12) {
            sportChips
            StrapStatusPill()
                .environment(collector.polarManager)
        }
    }

    private var sportChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            sportChipRow
        }
    }

    private var sportChipRow: some View {
        HStack(spacing: 6) {
            sportChipList
        }
    }

    private var sportChipList: some View {
        ForEach(Sport.allCases) { sport in
            sportChip(sport)
        }
    }

    /// A sport without GPS (treadmill, indoor bike, row…) cannot follow a
    /// route, so picking one drops a bound route rather than carrying it into
    /// the start.
    private func sportChip(_ sport: Sport) -> some View {
        SportChip(sport: sport, isSelected: plan.selectedSport == sport) {
            plan.selectedSport = sport
            if !sport.usesGPS { plan.selectedRoute = nil }
        }
    }

    // MARK: - Section 2: route disclosure (collapsed by default)
    //
    // Not the top-of-screen card the original design called for: that design dominates
    // the page for indoor sports + casual users who don't pre-pick
    // routes. A disclosure instead, which:
    //   • Auto-expands when a route is already selected (user sees
    //     their pick at a glance)
    //   • Shows a one-line summary when collapsed: "Today's route ·
    //     [Route name]" or "Today's route · None"
    //   • Surfaces the picker + Find-a-Trail + GPX import inside the
    //     expanded body
    // Casual sleepy-user joystick test still passes: tap sport, tap
    // start, done. No route required.

    /// Opens itself when a route is picked; the user's collapse tap is
    /// honoured either way.
    private var routeDisclosure: some View {
        DisclosureGroup(
            isExpanded: Binding(
                get: { plan.routeExpanded },
                set: { plan.routeExpanded = $0 }
            )
        ) {
            routeDisclosureBody
                .padding(.top, 8)
        } label: {
            routeDisclosureLabel
        }
        .tint(AppTheme.fitnessAccent)
        .padding(12)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .onChange(of: plan.selectedRoute?.id) { _, picked in
            if picked != nil { plan.routeExpanded = true }
        }
    }

    private var routeDisclosureBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let route = plan.selectedRoute {
                BoundRouteSummary(route: route)
            } else {
                RoutePicker(plan: plan)
            }
        }
    }

    private var routeDisclosureLabel: some View {
        HStack {
            Image(systemName: "map.fill")
                .foregroundStyle(AppTheme.fitnessAccent)
            Text(String(localized: "Today's route", bundle: LanguageManager.appBundle))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textPrimary)
            Spacer()
            Text(routeSummary)
                .font(.caption2)
                .foregroundStyle(AppTheme.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
            clearRouteButton
        }
    }

    @ViewBuilder
    private var clearRouteButton: some View {
        if plan.selectedRoute != nil {
            Button(String(localized: "Clear", bundle: LanguageManager.appBundle)) {
                plan.selectedRoute = nil
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(AppTheme.textTertiary)
        }
    }

    /// One-line summary shown next to the collapsed disclosure label.
    /// Mirrors the `coachingSummary` pattern.
    private var routeSummary: String {
        if let route = plan.selectedRoute {
            return route.name
        }
        return String(localized: "None", bundle: LanguageManager.appBundle)
    }

    // MARK: - Section 3: coaching DisclosureGroup

    private var coachingRows: some View {
        VStack(alignment: .leading, spacing: 10) {
            IntervalsRow(plan: plan)
            Divider()
            TargetZoneRow(plan: plan)
            Divider()
            ThresholdsRow(plan: plan)
        }
        .padding(.top, 8)
    }

    private var coachingDisclosure: some View {
        DisclosureGroup(
            isExpanded: Binding(
                get: { plan.coachingExpanded },
                set: { plan.coachingExpanded = $0 }
            )
        ) {
            coachingRows
        } label: {
            coachingDisclosureLabel
        }
        // fitnessAccent, not terracotta. The terracotta
        // color reads as warning/destructive on a fitness surface; the
        // user wants the page to feel like the cool-blue Coach tab.
        // Coaching is an action affordance, not a warning.
        .tint(AppTheme.fitnessAccent)
        .padding(12)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var coachingDisclosureLabel: some View {
        HStack {
            Image(systemName: "ear.badge.waveform")
                .foregroundStyle(AppTheme.fitnessAccent)
            Text(String(localized: "Coaching", bundle: LanguageManager.appBundle))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textPrimary)
            Spacer()
            Text(coachingSummary)
                .font(.caption2)
                .foregroundStyle(AppTheme.textSecondary)
        }
    }

    /// Single-line summary that surfaces under the collapsed
    /// DisclosureGroup label so the user knows what's set without
    /// expanding. "Off" when nothing's configured.
    private var coachingSummary: String {
        var parts: [String] = []
        if let z = plan.selectedTargetZone { parts.append("Z\(z)") }
        if let p = plan.selectedPlan { parts.append(p.displayName) }
        if !plan.selectedThresholds.isEmpty {
            parts.append(String(localized: "\(plan.selectedThresholds.count) cues", bundle: LanguageManager.appBundle))
        }
        return parts.isEmpty ? String(localized: "Off", bundle: LanguageManager.appBundle) : parts.joined(separator: " · ")
    }
}
