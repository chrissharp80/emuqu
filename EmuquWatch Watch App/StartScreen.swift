// The Watch's page before and between workouts: sport and target zone, Start,
// the strap and iPhone state, and the voice-chat trigger.

import SwiftUI
import WatchKit

struct StartScreen: View {
    var sessionManager: WatchSessionManager
    /// Observe the direct-strap connector so the "Pair Strap to Watch"
    /// row updates its label/tint live as BLE state moves through
    /// scanning → connecting → connected.
    @Environment(WatchStrapConnector.self) private var strap
    @State private var selectedSport: SportOption = sportOptions[0]
    /// 0 = no target.
    @State private var selectedZone: ZoneOption = zoneOptions[0]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) { content }
                .padding(.horizontal, 6)
        }
    }

    /// The rows, in order. Split from `body` so each one, and the comment
    /// explaining WHY it behaves as it does, is readable on its own.
    @ViewBuilder
    private var content: some View {
        reachabilityBanner
        // No iOS-mirrored strap status row here. The Polar SDK's
        // `deviceDisconnected` callback can lag 30–60 s after a chest strap
        // leaves the body, so a mirrored pill with no staleness eviction shows
        // "Connected" after the strap is off. The pairing entry below uses
        // CoreBluetooth directly on the Watch, which sees disconnects
        // immediately. The iPhone's strap state only tints the Start button
        // and sets its hint in display-only mode (see `startButton`).
        Text(String(localized: "Start from Watch"))
            .font(.headline)
        sportRow
        targetRow
        startButton
        Divider().padding(.vertical, 4)
        strapPairingRow
        voiceChatButton
        statusText
    }

    /// No line limit: this screen scrolls, and a refusal such as the unlock
    /// prompt must read in full at every text size.
    private var statusText: some View {
        Text(sessionManager.statusLine)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 4)
    }

    /// Full-row navigation selectors rather than an inline wheel picker: each
    /// option becomes a row tall enough to hit with a fingertip. A wheel is
    /// unreadable on a watch face.
    private var sportRow: some View {
        NavigationLink { SportPickerView(selection: $selectedSport) } label: {
            pickerRowLabel(
                title: String(localized: "Sport"), icon: "figure.run", value: selectedSport.label
            )
        }
        .buttonStyle(.bordered)
    }

    private var targetRow: some View {
        NavigationLink { ZonePickerView(selection: $selectedZone) } label: {
            pickerRowLabel(
                title: String(localized: "Target"), icon: "target",
                value: selectedZone.shortLabel
            )
        }
        .buttonStyle(.bordered)
    }

    private func pickerRowLabel(title: String, icon: String, value: String) -> some View {
        HStack {
            Label(title, systemImage: icon).labelStyle(.titleAndIcon).font(.caption)
            Spacer()
            Text(value).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        }
    }

    /// Tint and hint reflect the SOURCE of truth for the active strap, which
    /// depends on mode: in display-only mode (the default) the iPhone owns the
    /// strap and the tint follows `phoneStrapConnected`; in legacy mode the
    /// Watch pairs directly and it follows `strapIsConnected`.
    private var startButton: some View {
        Button(action: startWorkout) { startButtonLabel }
            .buttonStyle(.borderedProminent)
            .tint(effectiveStrapConnected ? .green : .orange)
            .disabled(!sessionManager.isReachable || sessionManager.startWorkoutRequestInFlight)
            .accessibilityHint(Text(effectiveStrapHint))
    }

    private func startWorkout() {
        sessionManager.requestStartWorkout(
            sportRaw: selectedSport.raw,
            targetZone: selectedZone.value == 0 ? nil : selectedZone.value
        )
        WKInterfaceDevice.current().play(.start)
    }

    /// The spinner replaces the icon while the request is in flight, so the tap
    /// has an unmistakable acknowledgement. Without it users tapped Start three
    /// times because nothing appeared to happen.
    private var startButtonLabel: some View {
        HStack(spacing: 6) {
            if sessionManager.startWorkoutRequestInFlight {
                ProgressView().progressViewStyle(.circular).tint(.white).scaleEffect(0.7)
            } else {
                Image(systemName: "play.fill")
            }
            Text(sessionManager.startWorkoutRequestInFlight
                ? String(localized: "Starting…")
                : String(localized: "Start"))
                .font(.caption.weight(.semibold))
        }
        .frame(maxWidth: .infinity)
    }

    /// Hidden when the iPhone owns the strap, which is the default. Visible
    /// in legacy / opt-in mode, where the user explicitly chose to pair the
    /// strap to the wrist — and whenever a strap is still saved on the Watch,
    /// so it can always be forgotten.
    @ViewBuilder
    private var strapPairingRow: some View {
        if !sessionManager.displayOnlyMode || strap.hasSavedStrap {
            NavigationLink { WatchStrapPairingView() } label: { strapPairingLabel }
                .buttonStyle(.bordered)
                .tint(directStrapButtonTint)
        }
    }

    private var strapPairingLabel: some View {
        HStack(spacing: 4) {
            Image(systemName: "antenna.radiowaves.left.and.right")
            Text(directStrapButtonLabel).font(.caption.weight(.semibold))
        }
        .frame(maxWidth: .infinity)
    }

    private var voiceChatButton: some View {
        Button(action: toggleVoiceChat) { voiceChatButtonLabel }
            .buttonStyle(.bordered)
            .tint(voiceChatTint)
            .disabled(!sessionManager.isReachable || sessionManager.voiceChatRequestInFlight)
    }

    private func toggleVoiceChat() {
        sessionManager.requestVoiceChatToggle()
        WKInterfaceDevice.current().play(.click)
    }

    private var voiceChatButtonLabel: some View {
        HStack(spacing: 4) {
            if sessionManager.voiceChatRequestInFlight {
                ProgressView().progressViewStyle(.circular).tint(.blue).scaleEffect(0.7)
            } else {
                Image(systemName: voiceChatIcon)
            }
            Text(voiceChatLabel).font(.caption.weight(.semibold))
        }
        .frame(maxWidth: .infinity)
    }

    /// Voice-chat button label/icon/tint reflect the iPhone's
    /// `VoiceConversationController.state` once it's pushed back via
    /// WCSession. Until the first push the state stays "idle" and the
    /// button shows its resting label.
    private var voiceChatLabel: String {
        if sessionManager.voiceChatRequestInFlight { return String(localized: "Starting…") }
        return WatchSessionManager.voiceChatStateWord(sessionManager.voiceChatStateLabel)
            ?? String(localized: "Talk to AI")
    }

    private var voiceChatIcon: String {
        switch sessionManager.voiceChatStateLabel {
        case "listening": return "waveform.circle.fill"
        case "speaking": return "speaker.wave.3.fill"
        case "thinking": return "ellipsis.circle.fill"
        case "alert": return "exclamationmark.circle.fill"
        default: return "waveform.and.mic"
        }
    }

    private var voiceChatTint: Color {
        switch sessionManager.voiceChatStateLabel {
        case "listening": return .green
        case "speaking": return .pink
        case "alert": return .orange
        default: return .blue
        }
    }

    /// Label + tint for the "Pair Strap to Watch" entry on the Start
    /// screen. Mirrors `WatchStrapConnector.connectionState` so the
    /// user has a glanceable state pill: "Connected", "Searching…",
    /// "Bluetooth off", or the default "Pair Strap" call to action.
    private var directStrapButtonLabel: String {
        switch strap.connectionState {
        case .connected(let name): return String(localized: "Strap: \(name)")
        case .connecting(let name): return String(localized: "Connecting \(name)…")
        case .scanning: return String(localized: "Searching…")
        case .poweredOff: return String(localized: "BT off")
        case .unauthorized: return String(localized: "BT not allowed")
        case .waitingForBluetooth: return String(localized: "BT warming up")
        case .disconnected, .idle: return String(localized: "Pair Strap to Watch")
        }
    }

    /// True iff the Watch has a Bluetooth heart-rate sensor connected
    /// via `WatchStrapConnector`, whatever its name. Used to drive the Start
    /// button's advisory tint. A pattern match rather than `==`: the enum is
    /// `Equatable`, but `.connected` carries the device name, and this asks
    /// only whether some strap is connected.
    private var strapIsConnected: Bool {
        if case .connected = strap.connectionState { return true }
        return false
    }

    /// What the user actually cares about when they tap
    /// Start: "is there a strap that will be feeding HR data into this
    /// workout?" The answer depends on mode:
    ///   • Display-only (default): iPhone owns the strap. Read iPhone
    ///     state from `sessionManager.phoneStrapConnected`.
    ///   • Legacy: Watch BLE-pairs directly. Read `strap.connectionState`.
    private var effectiveStrapConnected: Bool {
        sessionManager.displayOnlyMode
            ? sessionManager.phoneStrapConnected
            : strapIsConnected
    }

    private var effectiveStrapHint: String {
        guard sessionManager.displayOnlyMode else {
            return effectiveStrapConnected
                ? String(localized: "Strap paired to Watch — tap to start")
                : String(localized: "No strap paired to Watch — workout will start but HR may rely on the wrist sensor")
        }
        guard effectiveStrapConnected else {
            return String(localized: "iPhone has no strap connected — workout will start but HR may rely on Watch wrist sensor.")
        }
        let name = sessionManager.phoneStrapDeviceName.map { " (\($0))" } ?? ""
        return String(localized: "Strap connected to iPhone\(name) — tap to start; the iPhone will collect HR and stream stats here.")
    }

    private var directStrapButtonTint: Color {
        switch strap.connectionState {
        case .connected: return .green
        case .connecting, .scanning: return .blue
        case .poweredOff, .unauthorized: return .orange
        default: return .gray
        }
    }

    /// Actionable reachability banner. If the iPhone can't be reached
    /// Start and Talk are disabled (each means "now", so neither is queued)
    /// AND we explain *why* so the user
    /// can do something about it instead of staring at "iPhone not
    /// reachable" and assuming the app is broken.
    @ViewBuilder
    private var reachabilityBanner: some View {
        if sessionManager.isReachable { phoneReadyRow } else { phoneUnreachableBanner }
    }

    private var phoneReadyRow: some View {
        HStack(spacing: 6) {
            Image(systemName: "iphone.radiowaves.left.and.right")
                .foregroundStyle(.green)
            Text(String(localized: "iPhone ready"))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    /// Says what to do about it: iOS gates `WCSession.sendMessage` on the
    /// session being active on the paired phone, and waking the phone once is
    /// the fix the user can actually apply.
    private var phoneUnreachableBanner: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "iphone.slash")
                    .foregroundStyle(.orange)
                Text(String(localized: "iPhone not reachable"))
                    .font(.caption.weight(.semibold))
            }
            Text(String(localized: "Wake your iPhone and open Emuqu once. After that the Watch stays connected even if the phone locks or the app backgrounds."))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(6)
        .background(Color.orange.opacity(0.15))
        .cornerRadius(6)
    }
}
