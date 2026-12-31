// The 7-day activity card: today's steps, distance and floors split into
// workout and passive, and the week's bar chart.

import Charts
import CoreLocation
import MapKit
import SwiftUI

extension FitnessTabView {
    // There is deliberately no `fitnessStatusPill`,
    // `statusPillRow`, `sourcesRow`, or `formatElapsed` on this tab.
    // None of these belong on it. The dailyActivityCard
    // below already shows today's totals + 7-day picture; the
    // sources strip duplicated state already surfaced inside
    // WorkoutPreflightView's strap pill. Keeping the tab top
    // focused on the four plan items: chips, today's route,
    // coaching, start.

    /// 7-day activity card with workout-vs-passive breakdown.
    /// Replaces the original Passive Activity
    /// card the user (rightly) wanted kept. Shows daily totals
    /// (HK-aggregated, phone+watch+everything) AND splits each day
    /// into workout-attributed vs passive so the user can see at a
    /// glance "I walked 8.2k steps today, 4.8k of those were the
    /// recorded walk and 3.4k was passive movement."
    @ViewBuilder
    var dailyActivityCard: some View {
        let weekTotalSteps = dailyActivity.reduce(0) { $0 + $1.stepCount }
        if weekTotalSteps > 0 || !passiveSteps.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                dailyActivityHeader
                // Today's split row — the most relevant breakdown.
                todayBreakdownRow
                // Per-day bar chart with workout vs passive stacked.
                weeklyBarChart
                dailyActivityLegend
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppTheme.cardBackground)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private var dailyActivityHeader: some View {
        HStack {
            Text(String(localized: "Daily activity", bundle: LanguageManager.appBundle))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textSecondary)
            Spacer()
            Text(dailyActivitySourceCaption)
                .font(.caption2)
                .foregroundStyle(AppTheme.textTertiary)
        }
    }

    /// "phone + watch" only when the numbers are HealthKit's all-source
    /// totals; the pedometer fallback is this phone alone.
    private var dailyActivitySourceCaption: String {
        dailyActivity.isEmpty || dailyActivityFromPedometer
            ? String(localized: "last 7 days", bundle: LanguageManager.appBundle)
            : String(localized: "last 7 days · phone + watch", bundle: LanguageManager.appBundle)
    }

    private var dailyActivityLegend: some View {
        HStack(spacing: 14) {
            legendChip(color: AppTheme.fitnessAccent, label: String(localized: "Workout", bundle: LanguageManager.appBundle))
            legendChip(color: AppTheme.textTertiary.opacity(0.6), label: String(localized: "Passive", bundle: LanguageManager.appBundle))
            Spacer()
        }
    }

    /// Today's totals split into workout-attributed vs passive.
    /// Three-column layout: steps / distance / floors, each with
    /// the workout share underneath.
    var todayBreakdownRow: some View {
        HStack(alignment: .top, spacing: 12) {
            stepsBreakdownStat
            distanceBreakdownStat
            floorsBreakdownStat
        }
    }

    /// Today's entry in `dailyActivity`; nil when today was not read (an
    /// unanswered day is left out, so the first entry can be an earlier day).
    private var todayActivity: HealthKitManager.DailyActivity? {
        dailyActivity.first.flatMap { Calendar.current.isDateInToday($0.date) ? $0 : nil }
    }

    /// HealthKit's day total, else the passive-steps snapshot.
    private var todayStepTotal: Int {
        todayActivity?.stepCount ?? passiveSteps.first?.stepCount ?? 0
    }

    private var todayDistanceTotal: Double {
        todayActivity?.distanceMeters ?? passiveSteps.first?.distanceMeters ?? 0
    }

    /// Elevation gain converted to flights at the standard 3.05 m per floor.
    private var workoutFloorsFromElevation: Int {
        Int((todayWorkoutElevationMeters / 3.05).rounded())
    }

    /// What a workout or passive share shows while Apple Health has not
    /// answered for today's workout windows. A symbol, not copy.
    private static let unknownShare = "—"

    /// Workout floors: the flights HealthKit counted during workouts, or the
    /// recorded elevation's floors when that is higher (a phone left behind
    /// counts no flights). Never both, since HealthKit's flights already
    /// include the ones climbed during the workout. Nil while the workout
    /// share is unknown.
    private var todayWorkoutFloors: Int? {
        todayWorkoutAttribution.map { max($0.flights, workoutFloorsFromElevation) }
    }

    /// Apple Health's flights today, else the pedometer's floors.
    private var todayFlightsTotal: Int {
        todayActivity?.flightsClimbed ?? passiveSteps.first?.floorsAscended ?? 0
    }

    /// HealthKit flights outside the workouts; nil while the workout share
    /// is unknown.
    private var todayPassiveFloors: Int? {
        todayWorkoutAttribution.map { max(0, todayFlightsTotal - $0.flights) }
    }

    private var stepsBreakdownStat: some View {
        let workoutSteps = todayWorkoutAttribution?.steps
        let workout = workoutSteps.map { $0.formatted() } ?? Self.unknownShare
        let passive = workoutSteps.map { max(0, todayStepTotal - $0).formatted() } ?? Self.unknownShare
        return breakdownStat(
            label: String(localized: "Steps", bundle: LanguageManager.appBundle),
            total: todayStepTotal.formatted(),
            workout: String(localized: "\(workout) workout", bundle: LanguageManager.appBundle),
            passive: String(localized: "\(passive) passive", bundle: LanguageManager.appBundle)
        )
    }

    private var distanceBreakdownStat: some View {
        let workoutDist = todayWorkoutAttribution?.distanceMeters
        let workout = workoutDist.map { units.formatDistance(meters: $0) } ?? Self.unknownShare
        let passive = workoutDist.map { units.formatDistance(meters: max(0, todayDistanceTotal - $0)) } ?? Self.unknownShare
        return breakdownStat(
            label: String(localized: "Distance", bundle: LanguageManager.appBundle),
            total: units.formatDistance(meters: todayDistanceTotal),
            workout: String(localized: "\(workout) workout", bundle: LanguageManager.appBundle),
            passive: String(localized: "\(passive) passive", bundle: LanguageManager.appBundle)
        )
    }

    private var floorsBreakdownStat: some View {
        guard let workoutFloors = todayWorkoutFloors, let passive = todayPassiveFloors else {
            return breakdownStat(
                label: String(localized: "Floors", bundle: LanguageManager.appBundle),
                total: String(localized: "\(todayFlightsTotal) floors", bundle: LanguageManager.appBundle),
                workout: String(localized: "\(Self.unknownShare) workout", bundle: LanguageManager.appBundle),
                passive: String(localized: "\(Self.unknownShare) passive", bundle: LanguageManager.appBundle)
            )
        }
        return breakdownStat(
            label: String(localized: "Floors", bundle: LanguageManager.appBundle),
            total: String(localized: "\(workoutFloors + passive) floors", bundle: LanguageManager.appBundle),
            workout: String(localized: "\(workoutFloors) workout", bundle: LanguageManager.appBundle),
            passive: String(localized: "\(passive) passive", bundle: LanguageManager.appBundle)
        )
    }

    func breakdownStat(label: String, total: String, workout: String, passive: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(AppTheme.textTertiary)
                .textCase(.uppercase)
                .tracking(0.5)
            Text(verbatim: total)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(AppTheme.textPrimary)
                .modifier(BreakdownFit())
            Text(verbatim: workout)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(AppTheme.fitnessAccent)
                .modifier(BreakdownFit())
            Text(verbatim: passive)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(AppTheme.textTertiary)
                .modifier(BreakdownFit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Single line, shrinking rather than truncating — the numbers must stay
    /// readable when a long locale-formatted total lands in a narrow column.
    private struct BreakdownFit: ViewModifier {
        func body(content: Content) -> some View {
            content
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }

    /// 7-day step bar chart, today rightmost. Only today's bar is split into
    /// workout (top) and passive (bottom) steps; past days show the total.
    /// We don't time-window HK across all 7 days (that's 7×Nworkouts
    /// queries), to keep the load light. VoiceOver reads each day's name and
    /// step count.
    var weeklyBarChart: some View {
        // Newest-first → oldest-first for left-to-right display.
        let days = Array(dailyActivity.reversed())
        let maxSteps = max(days.map(\.stepCount).max() ?? 1, 1)
        return HStack(alignment: .bottom, spacing: 4) {
            ForEach(days) { day in
                dayColumn(day, maxSteps: maxSteps)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private func dayColumn(_ day: HealthKitManager.DailyActivity, maxSteps: Int) -> some View {
        let isToday = Calendar.current.isDateInToday(day.date)
        return VStack(spacing: 4) {
            dayBar(day, maxSteps: maxSteps, isToday: isToday)
            Text(verbatim: dayLabel(day.date))
                .font(.caption2.weight(.medium))
                .foregroundStyle(isToday ? AppTheme.textPrimary : AppTheme.textTertiary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "\(LocalizedDateFormat.string(from: day.date, template: "EEEE")), \(day.stepCount) steps", bundle: LanguageManager.appBundle))
    }

    /// Workout steps stack on top of the passive remainder; only today has a
    /// workout-attributed split to draw, and an unknown share draws none.
    private func dayBar(_ day: HealthKitManager.DailyActivity, maxSteps: Int, isToday: Bool) -> some View {
        let totalH = max(3, CGFloat(day.stepCount) / CGFloat(maxSteps) * 50)
        let attributed = isToday ? (todayWorkoutAttribution?.steps ?? 0) : 0
        let workoutH: CGFloat = attributed > 0
            ? max(0, CGFloat(attributed) / CGFloat(maxSteps) * 50)
            : 0
        return VStack(spacing: 0) {
            if workoutH > 0 {
                RoundedRectangle(cornerRadius: 2)
                    .fill(AppTheme.fitnessAccent)
                    .frame(width: 24, height: workoutH)
            }
            RoundedRectangle(cornerRadius: 2)
                .fill(AppTheme.textTertiary.opacity(0.5))
                .frame(width: 24, height: max(3, totalH - workoutH))
        }
    }

    func legendChip(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2)
                .fill(color)
                .frame(width: 8, height: 8)
            Text(verbatim: label)
                .font(.caption2)
                .foregroundStyle(AppTheme.textSecondary)
        }
    }

    /// One-letter (or one-character) weekday in the app language, from the
    /// calendar's very-short standalone symbols — "周一".prefix(1) would
    /// read "周" for every day in Chinese.
    func dayLabel(_ date: Date) -> String {
        var calendar = Calendar.current
        calendar.locale = LanguageManager.appLocale
        let weekday = calendar.component(.weekday, from: date)
        return calendar.veryShortStandaloneWeekdaySymbols[weekday - 1]
    }
}
