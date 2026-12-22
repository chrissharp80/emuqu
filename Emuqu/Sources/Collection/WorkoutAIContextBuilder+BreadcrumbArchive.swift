// Archiving a finished workout's GPS track as a breadcrumb trail.

import AudioToolbox
import AVFoundation
import Combine
import CoreLocation
import Foundation
import UIKit

extension WorkoutAIContextBuilder {
    /// Auto-archive a finished GPS-bearing workout's track
    /// as a breadcrumb trail. Origin = first track fix (where the user
    /// started — typically where they parked / left the trailhead /
    /// stepped out the door). Subsequent fixes are decimated to ~25 m
    /// granularity so a long workout doesn't bloat the archive: that's
    /// the same threshold the live recorder uses for committing a
    /// breadcrumb fix during Get Me Back mode, so the storage shape
    /// matches. Filed as a workout track (`isWorkoutTrack`, which the archive
    /// cap evicts first) with its session id, so deleting the workout forever
    /// removes it (`BreadcrumbStore.removeTrails(ofSession:)`).
    func archiveWorkoutTrackAsBreadcrumbTrail(
        track: [CLLocation],
        sport: Sport,
        start: Date,
        sessionId: UUID
    ) {
        guard let first = track.first else { return }
        let origin = BreadcrumbFix(from: first)
        let fixes = WorkoutGeometry.decimatedBreadcrumbFixes(track: track, origin: origin)
        // No useful trail if we only have the origin — likely the
        // workout was stationary or GPS never produced a second fix.
        guard fixes.count >= 2 else { return }
        let trail = BreadcrumbTrail(
            startedAt: start, origin: origin, fixes: fixes,
            label: Self.breadcrumbLabel(sport: sport, start: start), resolvedOriginLabel: nil,
            isWorkoutTrack: true, sessionId: sessionId
        )
        services.breadcrumbStore.archive(trail)
        debugLog("[Recorder] auto-archived workout track as breadcrumb trail (\(fixes.count) fixes, label=\"\(trail.label ?? "")\")")
    }

    /// The trail's saved name, shown to the user ("Back to …"), in the app's
    /// language and date style.
    static func breadcrumbLabel(sport: Sport, start: Date) -> String {
        let df = DateFormatter()
        df.locale = LanguageManager.appLocale
        df.dateStyle = .medium
        df.timeStyle = .short
        return String(localized: "\(sport.localizedName) on \(df.string(from: start))", bundle: LanguageManager.appBundle)
    }
}
