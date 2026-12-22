import CoreLocation
import SwiftUI
import UIKit

// MARK: - Get Me Back
//
// Offline-first navigation back to a breadcrumb origin. The user
// engages this at the trailhead; later when they need to come back,
// they tap "Lead me back" and an arrow on screen physically points
// toward the origin. Hold the phone flat (heading is magnetic compass,
// not GPS course), rotate body until the arrow points up the screen,
// walk that direction. Without a valid compass heading the arrow is
// hidden and the bearing from north is shown in words instead.
//
// **Honest accuracy.** When `horizontalAccuracy` is poor (canopy,
// canyon, weak GPS) the arrow visually fuzzes and the accuracy ribbon
// at the top tells the user exactly what's happening. Above 100 m the
// arrow disappears entirely and we display "Wait for a better fix" —
// pointing the user in a wrong direction is worse than not pointing
// them at all.
//
// **AI is optional.** This view runs entirely offline. The breadcrumb
// store is on-device, the arrow math is local, magnetic compass is
// hardware. Network-dependent layers (reverse-geocoded origin label,
// AI commentary, MKDirections turn-by-turn) are bonuses and never
// load-bearing.
//
// **Liability boundary.** Marketing as a safety feature creates
// reliance; the disclaimer modal in the dashboard entry point is
// where we set that expectation. Once they're inside this view, we
// keep them honest about accuracy — we never project false confidence.

struct GetMeBackView: View {
    @Environment(\.dependencies) var dependencies
    var recorder: BreadcrumbRecorder { dependencies.location.breadcrumbRecorder }
    @Environment(\.dismiss) var dismiss
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.scenePhase) var scenePhase

    @State var showClearConfirm = false
    /// The arrow's drawn angle, unwrapped: it moves to each new heading the
    /// short way round, so crossing ±180° turns it 2°, not 358°.
    @State var displayedArrowDegrees: Double = 0
    @State var showSOSConfirm = false
    /// The number the SOS confirmation shows, fixed when SOS is tapped so the
    /// call goes to the number the user confirmed even if a geocode lands
    /// while the alert is up.
    @State var sosDialNumber = EmergencyNumberPolicy.emergencyNumber(currentCountry: nil)
    /// Voice chat reaches a cloud AI like the chat tab does, so it is held
    /// behind the same disclaimer the chat tab shows on first open.
    @State var showAIDisclaimer = false
    /// `AppleModelLimitNotice`, shown before voice chat starts on Apple's model.
    @State var appleLimitNoticePresented = false
    /// The disclaimer was accepted: voice chat starts once its sheet is gone,
    /// so the limit notice, an alert, is not raised while a sheet is closing.
    @State var startVoiceAfterDisclaimer = false
    /// Shown when opening the `tel://` URL fails (e.g. iPad /
    /// non-cellular device): dialling silently no-ops otherwise, leaving
    /// the user in a stress moment thinking the call went through.
    @State var showDialFailedAlert = false
    /// Shown when "End and save" or "Discard" left the trail on disk: the
    /// screen stays up with the trail still showing.
    @State var showTrailChangeFailed = false
    /// Whether the user has opened the "settings" pull-down within
    /// this view (brightness slider lives here so it's not in the way
    /// of the primary navigation surface).
    @State private var showSettings = false
    /// The brightness the slider set while this screen is up, nil until the
    /// user moves it. They can dim to save battery; leaving the screen or the
    /// app hands the system brightness back
    /// (`ScreenWakeController.restoreBrightness`), so the phone is not left
    /// changed.
    @State var brightnessOverride: Double?
    /// This screen's keep-awake hold, given back when it closes.
    @State var keepAwakeHold: ScreenWakeController.Hold?
    var screenWake: ScreenWakeController { dependencies.services.screenWake }
    /// What the slider shows before the screen's brightness can be read.
    static let unreadableBrightness = 0.5

    /// Surface a banner + Settings deep-link when
    /// location authorization is denied / restricted. Without this, the
    /// view shows "Wait for a better GPS fix" forever and the user has
    /// no in-app path to fix it.
    ///
    /// Not `@State ... = CLLocationManager().authorizationStatus`:
    /// a `@State` default expression is evaluated on EVERY construction of the
    /// view struct — SwiftUI keeps only the first value, but the expression
    /// still runs — so a fresh `CLLocationManager` would be built on every
    /// body re-evaluation of the parent, on a screen that re-renders with each
    /// location fix. Read once at appear instead.
    ///
    /// `BreadcrumbRecorder` already publishes this and refreshes it from
    /// `locationManagerDidChangeAuthorization`, which CoreLocation calls when
    /// the user flips permission in Settings — strictly more reliable than
    /// re-reading on a foreground notification.
    private var locationDenied: Bool {
        switch recorder.authorizationStatus {
        case .denied, .restricted: return true
        default: return false
        }
    }

    // MARK: - Derived

    var trail: BreadcrumbTrail? { recorder.activeTrail }
    var originFix: BreadcrumbFix? { trail?.origin }
    /// The recorder's latest fix, unless it predates the active trail: the
    /// recorder keeps the previous trail's last fix in memory, and a new
    /// trail must not show that fix's accuracy (or a direction) before its
    /// own first fix arrives.
    private var latestLocation: CLLocation? {
        guard let fix = recorder.latestLocation else { return nil }
        if let startedAt = trail?.startedAt, fix.timestamp < startedAt { return nil }
        return fix
    }
    private var latestHeading: CLHeading? { recorder.latestHeading }

    /// The country the user is in now, from the reverse geocode the ambient
    /// location service keeps current while this screen is open (started on
    /// appear, and again whenever the app returns to the foreground with the
    /// screen still up, since backgrounding stops it). Nil with no
    /// fix, with no geocode (offline), or when the last geocode is too far
    /// from the current fix to vouch for the country.
    private var currentCountryCode: String? {
        EmergencyNumberPolicy.countryCode(of: dependencies.location.roadGeocodingService.current, at: latestLocation)
    }

    /// The number the SOS button dials, for where the user is now.
    var sosNumber: String {
        EmergencyNumberPolicy.emergencyNumber(currentCountry: currentCountryCode)
    }

    /// Distance in meters from the user's current location to the
    /// origin fix. nil when we don't have either side.
    var distanceToOriginMeters: Double? {
        guard let here = latestLocation, let origin = originFix else { return nil }
        return here.distance(from: origin.asCLLocation)
    }

    /// True bearing in degrees from the user's current location to the
    /// origin. nil when we don't have either. North = 0.
    var bearingToOriginDegrees: Double? {
        guard let here = latestLocation?.coordinate, let origin = originFix?.coordinate else { return nil }
        // The shared, tested forward-azimuth formula (RoadGeocodingSupport).
        return bearingDegrees(from: here, to: origin)
    }

    /// The compass has produced a usable true heading. False on devices
    /// without a magnetometer, before the first heading arrives, and while
    /// the reading is invalid (negative heading or accuracy).
    var hasValidHeading: Bool {
        guard let heading = latestHeading else { return false }
        return heading.trueHeading >= 0 && heading.headingAccuracy >= 0
    }

    /// Arrow rotation = bearing-to-origin minus current device heading.
    /// When the result is 0° the origin is straight ahead (arrow up). Only
    /// meaningful with a valid heading; the arrow is hidden otherwise.
    var arrowRotationDegrees: Double {
        guard let bearing = bearingToOriginDegrees,
              hasValidHeading,
              let heading = latestHeading?.trueHeading
        else { return 0 }
        let raw = bearing - heading
        // Normalize to (-180, 180] for a clean `Angle` rotation.
        let mod = (raw.truncatingRemainder(dividingBy: 360) + 360)
            .truncatingRemainder(dividingBy: 360)
        return mod > 180 ? mod - 360 : mod
    }

    func turnArrow(to target: Double) {
        displayedArrowDegrees = Self.continuousAngle(from: displayedArrowDegrees, to: target)
    }

    /// `target` (any angle) expressed as the angle nearest `current`, so an
    /// animation from `current` turns at most 180° either way.
    static func continuousAngle(from current: Double, to target: Double) -> Double {
        let delta = (target - current).truncatingRemainder(dividingBy: 360)
        let shortest = delta > 180 ? delta - 360 : (delta <= -180 ? delta + 360 : delta)
        return current + shortest
    }

    /// Latest accuracy. Nil when there is no fix — handled in `accuracyState`.
    /// Not a `.greatestFiniteMagnitude` sentinel: that is finite, so an
    /// `isFinite` guard downstream does not catch it and `Int()` of it traps.
    /// See `GPSAccuracyLevel`.
    var currentAccuracyMeters: Double? {
        latestLocation?.horizontalAccuracy
    }

    var accuracyState: GPSAccuracyLevel {
        GPSAccuracyLevel.classify(horizontalAccuracyMetres: currentAccuracyMeters)
    }

    /// The arrow is drawn only with a usable fix, a valid compass heading and
    /// a bearing to an origin; any one missing would point it the wrong way.
    var showsArrow: Bool {
        accuracyState != .waiting && hasValidHeading && bearingToOriginDegrees != nil
    }

    /// Headline text under the arrow. Always honest about which mode
    /// we're in: "wait", "fuzzy", or a real distance.
    var headlineText: String {
        if recorder.isWaitingForTrailUnlock { return String(localized: "Unlock your phone to continue your trail", bundle: LanguageManager.appBundle) }
        if recorder.activeTrail == nil {
            return String(localized: "No active trail", bundle: LanguageManager.appBundle)
        }
        if originFix == nil {
            return String(localized: "Waiting for origin fix…", bundle: LanguageManager.appBundle)
        }
        switch accuracyState {
        case .waiting:
            return String(localized: "Wait for a better GPS fix", bundle: LanguageManager.appBundle)
        case .good, .ok, .poor:
            if let dist = distanceToOriginMeters {
                return UnitsPreferenceStore.current.resolved.formatDistance(meters: dist)
            }
            return "—"
        }
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            withLifecycle(withAlerts(trailStack))
        }
    }

    private var trailStack: some View {
        VStack(spacing: 16) {
            if locationDenied {
                locationDeniedBanner
            }
            accuracyRibbon
            Spacer(minLength: 0)
            arrowDial
            headline
            Spacer(minLength: 0)
            actionsRow
            if showSettings {
                settingsPanel
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
        .navigationTitle(String(localized: "Get Me Back", bundle: LanguageManager.appBundle))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { trailToolbar }
    }

    @ToolbarContentBuilder
    private var trailToolbar: some ToolbarContent {
        settingsToolbarItem
        ToolbarItem(placement: .topBarLeading) {
            Button(String(localized: "Done", bundle: LanguageManager.appBundle)) { dismiss() }
        }
    }

    private var settingsToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            settingsToggleButton
        }
    }

    private var settingsToggleButton: some View {
        Button {
            withAnimation { showSettings.toggle() }
        } label: {
            Image(systemName: showSettings ? "chevron.up.circle" : "slider.horizontal.3")
        }
        .accessibilityLabel(String(localized: "Settings", bundle: LanguageManager.appBundle))
    }
}
