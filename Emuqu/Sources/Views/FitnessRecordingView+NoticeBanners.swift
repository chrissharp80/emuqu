// The banners over the live workout: a recognized route, and the strap
// notice when a strap workout has no strap heart rate.

import CoreLocation
import MapKit
import SwiftUI
import UIKit

extension FitnessRecordingView {
    /// Banner shown when the recorder has bound a route — either because
    /// the user picked one from a GPX or because the auto-recogniser
    /// matched today's track to a familiar loop. Slightly different copy
    /// for the two cases so the user knows we noticed without nagging.
    func recognizedRouteBanner(route: Route) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "map.fill")
                .foregroundStyle(AppTheme.fitnessAccent)
            VStack(alignment: .leading, spacing: 2) {
                Text(routeBannerLead(route: route))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.textPrimary)
                Text(routeBannerDetail(route: route))
                    .font(.caption2)
                    .foregroundStyle(AppTheme.textSecondary)
            }
            Spacer()
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(AppTheme.cardBackground))
    }

    /// The route's `name` carries the user's chosen library name when the
    /// recogniser bound it from SavedRouteStore; for hand-loaded GPX routes it
    /// carries the file name. Only an auto-detected route calls out the
    /// direction — the user who picked it already knows which way round it is.
    private func routeBannerLead(route: Route) -> String {
        let isReverse = recorder.route.direction == .reverse
        guard recorder.route.wasAutoDetected, isReverse else {
            return String(localized: "Following \(route.name)", bundle: LanguageManager.appBundle)
        }
        return String(localized: "Following \(route.name) (in reverse)", bundle: LanguageManager.appBundle)
    }

    /// Route through the canonical units formatter rather than an inline
    /// imperial/metric branch.
    private func routeBannerDetail(route: Route) -> String {
        let dist = units.formatDistance(meters: route.totalDistanceMeters)
        let climbs = route.climbs.count
        guard climbs > 0 else { return dist }
        return "\(dist) · " + String(localized: "\(climbs) climbs ahead", bundle: LanguageManager.appBundle)
    }

    /// Shown when a strap workout has no strap heart rate. The workout keeps
    /// running; this explains why HR is missing rather than leaving the user
    /// wondering. Non-blocking and non-dismissable — it clears the moment the
    /// strap delivers again. The advice differs because the remedies do: a
    /// strap that is out of reach needs to be closer, one that is linked but
    /// silent usually needs skin contact.
    func strapNoticeBanner(_ notice: WorkoutStrapNotice) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "antenna.radiowaves.left.and.right.slash")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.strapNoticeTitle(notice))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.textPrimary)
                Text(Self.strapNoticeDetail(notice))
                    .font(.caption2)
                    .foregroundStyle(AppTheme.textSecondary)
            }
            Spacer()
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.orange.opacity(0.15)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.orange.opacity(0.4), lineWidth: 1))
    }

    private static func strapNoticeTitle(_ notice: WorkoutStrapNotice) -> String {
        switch notice {
        case .strapNotConnected: String(localized: "Strap not connected", bundle: LanguageManager.appBundle)
        case .strapSilent: String(localized: "No heart rate from strap", bundle: LanguageManager.appBundle)
        }
    }

    private static func strapNoticeDetail(_ notice: WorkoutStrapNotice) -> String {
        switch notice {
        case .strapNotConnected:
            String(localized: "Recording continues without heart rate. Move the strap closer to the phone or replace the battery.", bundle: LanguageManager.appBundle)
        case .strapSilent:
            String(localized: "Moisten the strap's electrodes and make sure it sits snugly against your skin.", bundle: LanguageManager.appBundle)
        }
    }
}
