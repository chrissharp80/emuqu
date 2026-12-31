// The pre-flight strap status pill. Colour-coded: green when connected and heart rate is
// arriving, amber when paired-but-not-connected or connected with no heart rate yet, gray when
// no strap is paired. Tap opens the sensor-management sheet, which says which. Never blocks anything.

import CoreLocation
import MapKit
import SwiftUI

struct StrapStatusPill: View {
    @Environment(PolarManager.self) var polarManager
    @Environment(WorkoutPlanModel.self) private var plan

    var body: some View {
        Button {
            plan.sensorSheetPresented = true
        } label: {
            pillLabel
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityText)
        .accessibilityIdentifier("fitness.strapPill")
    }

    private var pillLabel: some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.caption2)
            Text(label)
                .font(.caption2.weight(.semibold))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(color.opacity(0.18))
        .foregroundStyle(color)
        .clipShape(Capsule())
        .overlay(Capsule().strokeBorder(color.opacity(0.4), lineWidth: 1))
        // 44pt touch target around the small capsule.
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    /// Connected-but-no-beats gets its own glyph, so the state isn't carried
    /// by colour alone. A beat arriving, from any state, is the live glyph.
    private var icon: String {
        if badge.color == .green { return "sensor.tag.radiowaves.forward.fill" }
        if polarManager.connectionState == .connected { return "exclamationmark.triangle.fill" }
        return polarManager.knownDevices.isEmpty ? "antenna.radiowaves.left.and.right.slash" : "antenna.radiowaves.left.and.right"
    }

    /// The Record tab's badge: the bpm as soon as a beat arrives, in any state.
    private var badge: (color: Color, text: String) {
        ConnectionStatusBadge.content(state: polarManager.connectionState, feed: polarManager.feedStatus, heartRate: polarManager.freshHeartRate)
    }

    /// The short label plus, once connected, whether heart rate is arriving.
    private var accessibilityText: String {
        guard polarManager.connectionState == .connected, polarManager.freshHeartRate == nil else { return label }
        return label + ", " + badge.text
    }

    /// The bpm once a beat arrives; otherwise the strap or the state.
    private var label: String {
        if polarManager.freshHeartRate != nil, badge.color == .green { return badge.text }
        switch polarManager.connectionState {
        case .connected:
            // The connected model, from `connectedDeviceType`. Short label,
            // no "Polar" prefix — the pill is small and "Polar Verity Sense"
            // wraps. Falls back to "Strap" when the type isn't resolved yet
            // (briefly, between connect and the device-info read).
            switch polarManager.connectedDeviceType {
            case .h10: return "H10"
            case .veritySense: return "Verity"
            case nil: return String(localized: "Strap", bundle: LanguageManager.appBundle)
            }
        case .connecting: return String(localized: "Connecting…", bundle: LanguageManager.appBundle)
        case .scanning: return String(localized: "Scanning…", bundle: LanguageManager.appBundle)
        case .disconnected:
            return polarManager.knownDevices.isEmpty ? String(localized: "No strap", bundle: LanguageManager.appBundle) : String(localized: "Tap to connect", bundle: LanguageManager.appBundle)
        }
    }

    /// Connected is green only once beats are arriving; a strap still setting
    /// up reads orange, as the Record tab's badge does.
    private var color: Color {
        switch polarManager.connectionState {
        case .connected: return badge.color
        case .connecting, .scanning: return polarManager.freshHeartRate == nil ? .blue : badge.color
        case .disconnected:
            return polarManager.knownDevices.isEmpty ? .gray : .orange
        }
    }
}
