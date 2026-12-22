// The direction-home display: the compass rose and arrow, the accuracy ribbon, the
// location-off banner, and the headline and origin label.

import CoreLocation
import SwiftUI
import UIKit

extension GetMeBackView {
    /// In-app banner shown when location auth is
    /// denied / restricted. Without this the user sees "Wait for a better
    /// GPS fix" forever and has no path to fix it.
    @ViewBuilder
    var locationDeniedBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            locationIsOffSection
            Text(String(localized: "Get Me Back needs location to point you home. Open Settings → Privacy & Security → Location Services → Emuqu and choose While Using the App.", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundColor(AppTheme.textSecondary)
            openSettingsSection
        }
        .padding(10)
        .background(Color.orange.opacity(0.12))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.orange.opacity(0.4), lineWidth: 1)
        )
        .cornerRadius(8)
    }

    private var locationIsOffSection: some View {
        HStack(spacing: 6) {
            Image(systemName: "location.slash.fill")
                .foregroundColor(.orange)
            Text(String(localized: "Location is off", bundle: LanguageManager.appBundle))
                .font(.subheadline.weight(.semibold))
        }
    }

    private var openSettingsSection: some View {
        Button {
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
        } label: {
            Text(String(localized: "Open Settings", bundle: LanguageManager.appBundle))
                .font(.caption.weight(.semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.orange)
                .cornerRadius(6)
        }
    }

    @ViewBuilder
    var accuracyRibbon: some View {
        let state = accuracyState
        HStack(spacing: 8) {
            Image(systemName: state.icon)
                .foregroundStyle(state.color)
            Text(state.label(meters: currentAccuracyMeters))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
            Spacer()
            if let trail = trail {
                let count = trail.fixes.count
                Text(String(localized: "\(count) GPS points", bundle: LanguageManager.appBundle))
                    .font(.caption2)
                    .foregroundStyle(AppTheme.textSecondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(state.color.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder
    /// North-up rose ring with cardinal markers — N at top, so the user knows
    /// the arrow is in compass space, not screen space. Decorative for
    /// VoiceOver: the arrow itself announces direction.
    private var roseRing: some View {
        ZStack {
            // North-up rose ring.
            Circle()
                .strokeBorder(Color.gray.opacity(0.22), lineWidth: 1)
                .frame(width: 240, height: 240)
            // Cardinal markers — N at top so the user knows "the
            // arrow is in compass space, not screen space." Decorative
            // for VoiceOver — the arrow itself announces direction.
            ForEach(Array(Self.cardinalLetters.enumerated()), id: \.offset) { index, label in
                CardinalLabel(label: label, angle: Double(index) * 90)
            }
        }
        .accessibilityHidden(true)
    }

    /// Localized N/E/S/W letters, clockwise from north. One catalog string
    /// split on spaces, because a lone "W" key would collide with watts.
    private static var cardinalLetters: [String] {
        let letters = String(localized: "N E S W", bundle: LanguageManager.appBundle)
            .split(separator: " ").map(String.init)
        return letters.count == 4 ? letters : ["N", "E", "S", "W"]
    }

    /// The arrow follows `arrowRotationDegrees` from the first frame (`initial`),
    /// so a dial built with a bearing and heading known never starts pointing up.
    var arrowDial: some View {
        ZStack {
            roseRing
            // The actual arrow. Hidden without a fix, a compass heading or an
            // origin to point at: an arrow pointing "up" would send the user
            // the wrong way.
            CompassArrow(opacity: accuracyState.arrowOpacity, fuzz: accuracyState.fuzzRadius)
                .rotationEffect(.degrees(displayedArrowDegrees))
                .opacity(showsArrow ? 1 : 0)
                .animation(.zenInterface(.easeOut(duration: 0.3), reduceMotion: reduceMotion), value: displayedArrowDegrees)
                .onChange(of: arrowRotationDegrees, initial: true) { _, target in turnArrow(to: target) }
            if accuracyState == .waiting || (trail != nil && originFix == nil) {
                ProgressView().controlSize(.large)
            } else if !hasValidHeading {
                compassUnavailableNote
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(arrowAccessibilityLabel)
    }

    /// Shown in place of the arrow when there is no compass heading. The
    /// bearing from north still lets the user navigate with a real compass
    /// or the sun.
    private var compassUnavailableNote: some View {
        Text(compassUnavailableText)
            .font(.callout.weight(.medium))
            .multilineTextAlignment(.center)
            .foregroundStyle(AppTheme.textSecondary)
            .frame(maxWidth: 180)
    }

    private var compassUnavailableText: String {
        guard let bearing = bearingToOriginDegrees else {
            return String(localized: "Compass unavailable", bundle: LanguageManager.appBundle)
        }
        return String(localized: "Compass unavailable. Your start point is \(Int(bearing.rounded()))° from north.", bundle: LanguageManager.appBundle)
    }

    /// Spoken description of the direction-home arrow for VoiceOver: the
    /// distance to the origin and which way to turn, relative to where the
    /// phone is pointing, so a non-sighted user gets what the arrow shows.
    private var arrowAccessibilityLabel: String {
        if accuracyState == .waiting {
            return String(localized: "Waiting for a better GPS fix", bundle: LanguageManager.appBundle)
        }
        if !hasValidHeading {
            return compassUnavailableText
        }
        let distancePart: String
        if let dist = distanceToOriginMeters {
            distancePart = UnitsPreferenceStore.current.resolved.formatDistance(meters: dist)
        } else {
            distancePart = String(localized: "unknown distance", bundle: LanguageManager.appBundle)
        }
        guard bearingToOriginDegrees != nil else {
            return String(localized: "Origin is \(distancePart) away", bundle: LanguageManager.appBundle)
        }
        return relativeDirectionLabel(distance: distancePart)
    }

    /// `arrowRotationDegrees` is clockwise from straight ahead, so a positive
    /// angle is to the right. Within 15° reads as ahead, beyond 165° as behind.
    private func relativeDirectionLabel(distance: String) -> String {
        let angle = arrowRotationDegrees
        let degrees = Int(abs(angle).rounded())
        if degrees <= 15 {
            return String(localized: "Origin is \(distance) away, straight ahead", bundle: LanguageManager.appBundle)
        }
        if degrees >= 165 {
            return String(localized: "Origin is \(distance) away, behind you", bundle: LanguageManager.appBundle)
        }
        return angle > 0
            ? String(localized: "Origin is \(distance) away, \(degrees)° to your right", bundle: LanguageManager.appBundle)
            : String(localized: "Origin is \(distance) away, \(degrees)° to your left", bundle: LanguageManager.appBundle)
    }

    @ViewBuilder
    var headline: some View {
        VStack(spacing: 6) {
            Text(headlineText)
                .scaledFont(size: 32, weight: .bold)
                .monospacedDigit()
            originLabel
            if let trail = trail, trail.fixes.count > 1 {
                Text(String(localized: "Walked \(UnitsPreferenceStore.current.resolved.formatDistance(meters: trail.walkedTrailLengthMeters())) out", bundle: LanguageManager.appBundle))
                    .font(.caption2)
                    .foregroundStyle(AppTheme.textSecondary)
            }
        }
    }

    @ViewBuilder
    private var originLabel: some View {
        if let trail {
            originLabelText(trail)
        }
    }

    private func originLabelText(_ trail: BreadcrumbTrail) -> some View {
        Group {
            if let label = trail.label {
                Text(String(localized: "Back to \(label)", bundle: LanguageManager.appBundle))
            } else if let resolved = trail.resolvedOriginLabel {
                Text(String(localized: "Back to \(resolved)", bundle: LanguageManager.appBundle))
            } else if let origin = trail.origin {
                Text(String(localized: "Origin: \(formatCoord(origin.coordinate))", bundle: LanguageManager.appBundle))
            }
        }
        .font(.caption)
        .foregroundStyle(AppTheme.textSecondary)
        .multilineTextAlignment(.center)
    }

    private func formatCoord(_ c: CLLocationCoordinate2D) -> String {
        String(format: "%.4f, %.4f", locale: LanguageManager.appLocale, c.latitude, c.longitude)
    }
}
