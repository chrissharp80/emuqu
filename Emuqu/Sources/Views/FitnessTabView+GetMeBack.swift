// The Get Me Back card: the entry point to the offline breadcrumb trail,
// its first-use disclaimer and its live status line.

import Charts
import CoreLocation
import MapKit
import SwiftUI

extension FitnessTabView {
    /// The safety note shown before the first Get Me Back trail, here and
    /// when the coach starts one.
    static var getMeBackDisclaimer: String {
        String(localized: "This is an offline breadcrumb tool. The app drops a pin where you start, then captures your path so it can later point you back with a compass arrow. It's an aid to your awareness — not a replacement for proper navigation, search-and-rescue, or local emergency services. GPS accuracy varies (canopy, canyons, weather); the arrow may be wrong by tens of meters in poor conditions. In an emergency call your local emergency number or use iOS Emergency SOS.", bundle: LanguageManager.appBundle)
    }

    // Entry point for the offline breadcrumb-trail mode.
    // When no trail is active, shows a one-tap "Drop a pin & lead me
    // back" engagement (disclaimer first time). When a trail IS
    // active, shows a live status row + "Open" so the user can re-
    // enter the navigation view at any time.
    //
    // Liability: the disclaimer modal is the only place we educate the
    // user that this is an enhancement to their awareness, not a
    // replacement for proper navigation or rescue services. Once they
    // dismiss it, we keep them honest about accuracy in
    // `GetMeBackView` — no false confidence projected anywhere.

    @ViewBuilder
    var getMeBackCard: some View {
        Button {
            tapGetMeBack()
        } label: {
            getMeBackCardLabel(breadcrumbRecorder.activeTrail)
        }
        .buttonStyle(.plain)
        .alert(String(localized: "Get Me Back — read this first", bundle: LanguageManager.appBundle), isPresented: $showGetMeBackDisclaimer) {
            Button(String(localized: "Cancel", bundle: LanguageManager.appBundle), role: .cancel) {}
            iUnderstandEngageButton
        } message: {
            Text(Self.getMeBackDisclaimer)
        }
        .sheet(isPresented: $showGetMeBackSheet) {
            GetMeBackView()
        }
    }

    /// First engagement shows the safety disclaimer; afterwards the tap starts
    /// (or re-opens) the trail directly.
    private func tapGetMeBack() {
        let trail = breadcrumbRecorder.activeTrail
        if trail == nil, !UserDefaults.standard.bool(forKey: Self.getMeBackDisclaimerSeenKey) {
            showGetMeBackDisclaimer = true
            return
        }
        if trail == nil {
            breadcrumbRecorder.engage()
        }
        showGetMeBackSheet = true
    }

    private var iUnderstandEngageButton: some View {
        Button(String(localized: "I understand — engage", bundle: LanguageManager.appBundle)) {
            UserDefaults.standard.set(true, forKey: Self.getMeBackDisclaimerSeenKey)
            breadcrumbRecorder.engage()
            showGetMeBackSheet = true
        }
    }

    private func getMeBackCardLabel(_ trail: BreadcrumbTrail?) -> some View {
        HStack(spacing: 12) {
            Image(systemName: trail == nil ? "mappin.and.ellipse" : "location.north.line.fill")
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(Circle().fill(trail == nil ? Color.orange : Color.green))
            getMeBackCardText(trail)
            Spacer()
            Image(systemName: "chevron.forward")
                .accessibilityHidden(true)
                .font(.caption.weight(.medium))
                .foregroundStyle(AppTheme.textTertiary)
        }
        .padding(12)
        .background(AppTheme.cardBackground)
        .cornerRadius(12)
    }

    private func getMeBackCardText(_ trail: BreadcrumbTrail?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(trail == nil ? String(localized: "Get Me Back", bundle: LanguageManager.appBundle) : String(localized: "Trail active — open", bundle: LanguageManager.appBundle))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textPrimary)
            Text(getMeBackSubtitle(for: trail))
                .font(.caption)
                .foregroundStyle(AppTheme.textSecondary)
                .lineLimit(2)
        }
    }

    func getMeBackSubtitle(for trail: BreadcrumbTrail?) -> String {
        guard let trail else {
            return String(localized: "Drops a pin where you start. Walk freely; the compass arrow leads you back. Offline.", bundle: LanguageManager.appBundle)
        }
        let count = trail.fixes.count
        guard let dist = trail.crowFlyDistanceFromTipToOriginMeters() else {
            return String(localized: "Recording — \(count) GPS points so far", bundle: LanguageManager.appBundle)
        }
        let formatted = UnitsPreferenceStore.current.resolved.formatDistance(meters: dist)
        return String(localized: "\(formatted) from origin · \(count) GPS points", bundle: LanguageManager.appBundle)
    }
}
