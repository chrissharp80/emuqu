import SwiftUI

// MARK: - SensorManagementSheet
//
// Opens when the user taps the strap status pill in the Fitness tab's
// pre-flight view. Lets them pair, forget (swipe a paired strap) and
// reconnect the Polar strap (and view foot pod / PM5 status) WITHOUT it
// being a gate to the rest
// of the planning surface. The sensor sheet is a side-panel for
// sensor management, not a step in starting a workout.
//
// Per UX research: leading apps (Strava, Polar Beat, TrainerRoad) all
// surface sensor management as a sheet from a status pill, never as
// a required step in the start flow.
struct SensorManagementSheet: View {
    var polarManager: PolarManager
    let onDismiss: () -> Void
    /// A Disconnect or Forget waiting for the user to confirm, asked only
    /// while the strap is feeding a recording (`strapIsRecording`).
    @State private var pendingRelease: StrapRelease?

    /// What dropping the strap's link would do once confirmed.
    enum StrapRelease {
        case disconnect
        case forget(PolarManager.KnownDevice)
    }

    var body: some View {
        withStrapReleaseConfirmation(List {
            polarSection
            footPodSection
            pm5Section
        })
        .navigationTitle(String(localized: "Sensors", bundle: LanguageManager.appBundle))
        .accessibilityIdentifier("sensors.root")
        // A scan started here ends with the sheet, as onboarding's does.
        .onDisappear { stopPolarScanOnLeave() }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(String(localized: "Done", bundle: LanguageManager.appBundle), action: onDismiss)
            }
        }
    }

    private func stopPolarScanOnLeave() {
        guard polarManager.connectionState == .scanning else { return }
        polarManager.sensorActions.stopFinding()
    }

    /// The confirmation for a Disconnect or Forget asked during a recording;
    /// dismissing it drops nothing.
    private func withStrapReleaseConfirmation(_ content: some View) -> some View {
        content.confirmationDialog(
            String(localized: "Disconnect the strap during a recording?", bundle: LanguageManager.appBundle),
            isPresented: Binding(get: { pendingRelease != nil }, set: { if !$0 { pendingRelease = nil } }),
            titleVisibility: .visible,
            presenting: pendingRelease
        ) { release in
            strapReleaseConfirmButton(release)
        } message: { _ in
            Text(String(localized: "The recording stops getting heartbeats from it, and Emuqu won't reconnect to it on its own.", bundle: LanguageManager.appBundle))
        }
    }

    // MARK: - Polar strap

    @ViewBuilder
    private var polarSection: some View {
        Section {
            polarStatusRow
            polarActionButtons
            discoveredDevicesList
            knownDevicesList
        } header: {
            Text(String(localized: "Polar Strap (HRV)", bundle: LanguageManager.appBundle))
        } footer: {
            // Deliberately does NOT name the two straps in one breath as
            // providing "HRV-grade metrics (RMSSD, SDNN, DFA α1)". The H10 derives
            // its intervals from ECG and is validated against one; the Verity Sense
            // derives them optically, and the published validation covers heart
            // RATE rather than beat-to-beat interval accuracy. That gap matters
            // most for DFA α1, which reads the pattern between individual beats.
            Text(String(localized: "Both straps give the beat-to-beat intervals HRV needs; Apple Watch heart rate cannot. The H10 reads them from ECG and is more accurate. The Verity Sense is optical — comfier overnight, noisier between beats, most so in α1.", bundle: LanguageManager.appBundle))
        }
    }

    /// Status row
    private var polarStatusRow: some View {
        HStack {
            Image(systemName: polarIcon)
                .foregroundStyle(polarColor)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(polarTitle)
                    .font(.body)
                Text(polarSubtitle)
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            }
            Spacer()
            connectionStateBadge
        }
    }

    /// Action buttons — change with state
    ///
    /// Once a device is in `knownDevices`, showing ONLY a
    /// "Reconnect" button would make the "Pair a strap" path
    /// permanently gone: the user couldn't add a second device —
    /// ever — without nuking the known list. So when there's
    /// a known device, show BOTH "Reconnect" (primary) and
    /// "Pair another" (secondary). Discovery flow is identical
    /// either way; the existing `discoveredDevices` list below
    /// renders new candidates regardless of knownDevices count.
    private var polarActionButtons: some View {
        HStack(spacing: 8) {
            stateDrivenPolarButtons
            Spacer()
        }
    }

    /// While a connection attempt is running, scanning is refused, so the
    /// only action offered is cancelling the attempt.
    @ViewBuilder
    private var stateDrivenPolarButtons: some View {
        if polarManager.connectionState == .connected {
            disconnectPolarButton
        } else if polarManager.connectionState == .scanning {
            stopScanningPolarButton
        } else if polarManager.connectionState == .connecting {
            cancelConnectionPolarButton
        } else if !polarManager.knownDevices.isEmpty {
            reconnectPolarButton
            pairAnotherPolarButton
        } else {
            pairStrapButton
        }
    }

    /// Disconnects at once when nothing is recording; during a recording it
    /// asks first, since the link it drops is that recording's feed.
    private var disconnectPolarButton: some View {
        Button(role: .destructive) {
            if strapIsRecording {
                pendingRelease = .disconnect
            } else {
                polarManager.sensorActions.dropLink()
            }
        } label: {
            Label(String(localized: "Disconnect", bundle: LanguageManager.appBundle), systemImage: "xmark.circle")
        }
    }

    /// The strap is feeding a recording (`StrapSensorActions.feedsRecording`).
    private var strapIsRecording: Bool {
        polarManager.sensorActions.feedsRecording
    }

    private func strapReleaseConfirmButton(_ release: StrapRelease) -> some View {
        Button(role: .destructive) {
            pendingRelease = nil
            switch release {
            case .disconnect: polarManager.sensorActions.dropLink()
            case let .forget(device): forgetNow(device)
            }
        } label: {
            switch release {
            case .disconnect: Text(String(localized: "Disconnect", bundle: LanguageManager.appBundle))
            case .forget: Text(String(localized: "Forget", bundle: LanguageManager.appBundle))
            }
        }
    }

    private var cancelConnectionPolarButton: some View {
        Button(role: .destructive) {
            polarManager.sensorActions.abandonConnect()
        } label: {
            Label(String(localized: "Cancel", bundle: LanguageManager.appBundle), systemImage: "xmark.circle")
        }
        .accessibilityLabel(String(localized: "Cancel connection", bundle: LanguageManager.appBundle))
        .accessibilityHint(String(localized: "Stop trying to connect to the Polar device", bundle: LanguageManager.appBundle))
    }

    private var stopScanningPolarButton: some View {
        Button(role: .destructive) {
            polarManager.sensorActions.stopFinding()
        } label: {
            Label(String(localized: "Stop scanning", bundle: LanguageManager.appBundle), systemImage: "stop.circle")
        }
    }

    /// Discovered devices during a scan
    @ViewBuilder
    private var discoveredDevicesList: some View {
        if polarManager.connectionState == .scanning, !polarManager.discoveredDevices.isEmpty {
            ForEach(polarManager.discoveredDevices, id: \.id) { discoveredDeviceButton($0) }
        }
    }

    private func discoveredDeviceButton(_ device: PolarManager.DiscoveredDevice) -> some View {
        DiscoveredSensorButton(name: device.name) { polarManager.sensorActions.pair(deviceId: device.id) }
    }

    /// Known devices list
    @ViewBuilder
    private var knownDevicesList: some View {
        if !polarManager.knownDevices.isEmpty {
            ForEach(polarManager.knownDevices, id: \.id) { knownDeviceRow($0) }
        }
    }

    private func knownDeviceRow(_ device: PolarManager.KnownDevice) -> some View {
        HStack {
            Image(systemName: "checkmark.seal.fill")
                .foregroundStyle(.green)
            Text(device.name)
            Spacer()
            Text(String(localized: "Paired", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundStyle(AppTheme.textSecondary)
        }
        // Swipe to forget: removes the strap from the paired list, and drops
        // the link first when it is the strap connected now, so nothing stays
        // connected to a strap the list no longer shows.
        .swipeActions {
            Button(role: .destructive) {
                forget(device)
            } label: {
                Label(String(localized: "Forget", bundle: LanguageManager.appBundle), systemImage: "trash")
            }
        }
    }

    /// Forgetting the connected strap drops its link, so during a recording
    /// it asks first, as Disconnect does.
    private func forget(_ device: PolarManager.KnownDevice) {
        if strapIsRecording, polarManager.connectionState == .connected, polarManager.connectedDeviceId == device.id {
            pendingRelease = .forget(device)
        } else {
            forgetNow(device)
        }
    }

    private func forgetNow(_ device: PolarManager.KnownDevice) {
        polarManager.sensorActions.forget(deviceId: device.id)
    }

    private var reconnectPolarButton: some View {
        Button {
            polarManager.sensorActions.reconnectLastStrap()
        } label: {
            Label(String(localized: "Reconnect", bundle: LanguageManager.appBundle), systemImage: "arrow.clockwise")
        }
    }

    private var pairAnotherPolarButton: some View {
        Button {
            polarManager.sensorActions.findStraps()
        } label: {
            Label(String(localized: "Pair another", bundle: LanguageManager.appBundle), systemImage: "magnifyingglass")
        }
    }

    private var pairStrapButton: some View {
        Button {
            polarManager.sensorActions.findStraps()
        } label: {
            Label(String(localized: "Pair a strap", bundle: LanguageManager.appBundle), systemImage: "magnifyingglass")
        }
        // A UI test asserts this is offered; it must not tap it, since
        // `startScanning()` raises the system Bluetooth prompt.
        .accessibilityIdentifier("sensors.pairStrap")
    }

    // MARK: - Foot pod (Stryd / FTMS)

    @ViewBuilder
    private var footPodSection: some View {
        Section {
            FootPodRow()
        } header: {
            Text(String(localized: "Foot Pod / Bike Trainer", bundle: LanguageManager.appBundle))
        } footer: {
            Text(String(localized: "Stryd foot pods stream running power. FTMS-spec bike trainers (Wahoo Kickr, Tacx, Saris) stream cycling power. Auto-reconnects at workout start once paired.", bundle: LanguageManager.appBundle))
        }
    }

    // MARK: - Concept2 PM5

    @ViewBuilder
    private var pm5Section: some View {
        Section {
            PM5Row()
        } header: {
            Text(String(localized: "Concept2 PM5", bundle: LanguageManager.appBundle))
        } footer: {
            Text(String(localized: "PM5 monitor for the Concept2 rower. Streams stroke rate, distance, drag factor, instantaneous power.", bundle: LanguageManager.appBundle))
        }
    }

    // MARK: - Polar visual

    private var polarIcon: String {
        polarManager.connectionState == .connected || polarManager.freshHeartRate != nil
            ? "sensor.tag.radiowaves.forward.fill"
            : "sensor.tag.radiowaves.forward"
    }

    private var polarColor: Color {
        switch polarManager.connectionState {
        case .connected: return linkedBadge.color
        case .connecting, .scanning: return polarManager.freshHeartRate == nil ? .blue : linkedBadge.color
        case .disconnected:
            if polarManager.strapNeedsRepair { return .red }
            return polarManager.knownDevices.isEmpty ? .gray : .orange
        }
    }

    /// The strap connected (or being connected) now, not merely the first one
    /// paired; with neither, the first paired strap.
    private var polarTitle: String {
        let fallback = String(localized: "Polar Strap", bundle: LanguageManager.appBundle)
        if let linkedId = polarManager.connectedDeviceId ?? polarManager.pendingDeviceId {
            return polarManager.knownDevices.first { $0.id == linkedId }?.name
                ?? polarManager.connectedDeviceType?.displayName ?? fallback
        }
        return polarManager.knownDevices.first?.name ?? fallback
    }

    private var polarSubtitle: String {
        switch polarManager.connectionState {
        case .connected: return linkedSubtitle
        case .connecting: return String(localized: "Connecting…", bundle: LanguageManager.appBundle)
        case .scanning: return String(localized: "Scanning for nearby straps…", bundle: LanguageManager.appBundle)
        case .disconnected:
            if polarManager.strapNeedsRepair { return PolarManager.PolarError.pairingLost.localizedDescription }
            return polarManager.knownDevices.isEmpty
                ? String(localized: "No strap paired", bundle: LanguageManager.appBundle)
                : String(localized: "Tap Reconnect to bring it back", bundle: LanguageManager.appBundle)
        }
    }

    private var connectionStateBadge: some View {
        Text(badgeText)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(polarColor.opacity(0.18)))
            .foregroundStyle(polarColor)
    }

    private var badgeText: String {
        switch polarManager.connectionState {
        case .connected, .connecting, .scanning: return linkedBadge.text
        case .disconnected:
            if polarManager.strapNeedsRepair { return String(localized: "Not paired", bundle: LanguageManager.appBundle) }
            return String(localized: "Off", bundle: LanguageManager.appBundle)
        }
    }

    /// A link is not a feed: "streaming RR" only once beats are arriving, and
    /// the bpm as soon as one does, while the strap is still connecting too.
    /// The same rule as the Record tab's badge.
    private var linkedBadge: (color: Color, text: String) {
        ConnectionStatusBadge.content(
            state: polarManager.connectionState, feed: polarManager.feedStatus, heartRate: polarManager.freshHeartRate
        )
    }

    /// With a beat already shown, the setup still running is "Setting up".
    private var linkedSubtitle: String {
        switch polarManager.feedStatus {
        case .live: return String(localized: "Connected — streaming RR", bundle: LanguageManager.appBundle)
        case .noContact: return String(localized: "Connected — no skin contact", bundle: LanguageManager.appBundle)
        case .stalled: return String(localized: "No heart rate from strap", bundle: LanguageManager.appBundle)
        case .settingUp, .waitingForStrap:
            guard polarManager.freshHeartRate == nil else { return String(localized: "Setting up", bundle: LanguageManager.appBundle) }
            if polarManager.setupSlowedByAnotherApp { return StrapSetupNotice.anotherAppHoldsTheStrap }
            return String(localized: "Waiting for the strap's first heartbeat...", bundle: LanguageManager.appBundle)
        }
    }
}

// MARK: - Foot pod and PM5 rows

/// The foot pod's row: its manager's state, read into the shared row.
private struct FootPodRow: View {
    @Environment(\.dependencies) var dependencies
    private var manager: FootPodManager { dependencies.collection.footPodManager }

    var body: some View {
        AccessorySensorRow(content: content, actions: actions)
            .onDisappear { stopUserScanOnLeave() }
    }

    /// A scan the user started here ends with the sheet. A scan looking for
    /// a sensor a workout is reconnecting (`pendingReconnectId`) is left to
    /// run.
    private func stopUserScanOnLeave() {
        guard manager.connectionState == .scanning, manager.pendingReconnectId == nil else { return }
        manager.stopScanning()
    }

    private var content: AccessorySensorRow.Content {
        AccessorySensorRow.Content(
            icon: "shoeprints.fill",
            title: AccessorySensorRow.title(
                linkedId: manager.linkedDeviceId,
                known: manager.knownDevices.map { AccessorySensorRow.Device(id: $0.id, name: $0.name) },
                discovered: manager.discoveredDevices.map { AccessorySensorRow.Device(id: $0.id, name: $0.name) },
                fallback: String(localized: "Foot Pod / Bike Trainer", bundle: LanguageManager.appBundle)
            ),
            statusLine: manager.lastStatusLine,
            link: AccessorySensorRow.Link(manager.connectionState),
            hasKnownDevice: !manager.knownDevices.isEmpty,
            discovered: manager.discoveredDevices.map { AccessorySensorRow.Device(id: $0.id, name: $0.name) }
        )
    }

    private var actions: AccessorySensorRow.Actions {
        let manager = manager
        return AccessorySensorRow.Actions(
            disconnect: { manager.disconnect() },
            stopScanning: { manager.stopScanning() },
            reconnect: { manager.reconnectLast() },
            startScanning: { manager.startScanning() },
            connect: { manager.connect(deviceId: $0) }
        )
    }
}

/// The Concept2 PM5's row: its manager's state, read into the shared row.
private struct PM5Row: View {
    @Environment(\.dependencies) var dependencies
    private var manager: Concept2Manager { dependencies.collection.concept2Manager }

    var body: some View {
        AccessorySensorRow(content: content, actions: actions)
            .onDisappear { stopUserScanOnLeave() }
    }

    /// A scan the user started here ends with the sheet. A scan looking for
    /// a sensor a workout is reconnecting (`pendingReconnectId`) is left to
    /// run.
    private func stopUserScanOnLeave() {
        guard manager.connectionState == .scanning, manager.pendingReconnectId == nil else { return }
        manager.stopScanning()
    }

    private var content: AccessorySensorRow.Content {
        AccessorySensorRow.Content(
            icon: "figure.rower",
            title: AccessorySensorRow.title(
                linkedId: manager.linkedDeviceId,
                known: manager.knownDevices.map { AccessorySensorRow.Device(id: $0.id, name: $0.name) },
                discovered: manager.discoveredDevices.map { AccessorySensorRow.Device(id: $0.id, name: $0.name) },
                fallback: String(localized: "Concept2 PM5", bundle: LanguageManager.appBundle)
            ),
            statusLine: manager.lastStatusLine,
            link: AccessorySensorRow.Link(manager.connectionState),
            hasKnownDevice: !manager.knownDevices.isEmpty,
            discovered: manager.discoveredDevices.map { AccessorySensorRow.Device(id: $0.id, name: $0.name) }
        )
    }

    private var actions: AccessorySensorRow.Actions {
        let manager = manager
        return AccessorySensorRow.Actions(
            disconnect: { manager.disconnect() },
            stopScanning: { manager.stopScanning() },
            reconnect: { manager.reconnectLast() },
            startScanning: { manager.startScanning() },
            connect: { manager.connect(deviceId: $0) }
        )
    }
}

/// One BLE accessory (foot pod / bike trainer, PM5): status row, badge,
/// buttons that change with the link state, and what a scan found. The
/// manager only auto-connects to a device it already knows, so a first one
/// is paired by tapping it in the scan results. With a known device the row
/// offers Reconnect AND "Pair another", so the user is never locked to the
/// first device they paired.
private struct AccessorySensorRow: View {
    enum Link {
        case disconnected, scanning, connecting, connected

        init(_ state: FootPodManager.ConnectionState) {
            switch state {
            case .disconnected: self = .disconnected
            case .scanning: self = .scanning
            case .connecting: self = .connecting
            case .connected: self = .connected
            }
        }

        init(_ state: Concept2Manager.ConnectionState) {
            switch state {
            case .disconnected: self = .disconnected
            case .scanning: self = .scanning
            case .connecting: self = .connecting
            case .connected: self = .connected
            }
        }
    }

    struct Device: Identifiable {
        let id: String
        let name: String
    }

    /// The row's title: the sensor linked now (paired before, or picked from
    /// this scan), else the first one paired, else the generic name. The
    /// same rule as the Polar strap's title.
    static func title(linkedId: String?, known: [Device], discovered: [Device], fallback: String) -> String {
        guard let linkedId else { return known.first?.name ?? fallback }
        return known.first { $0.id == linkedId }?.name
            ?? discovered.first { $0.id == linkedId }?.name
            ?? fallback
    }

    struct Content {
        let icon: String
        let title: String
        let statusLine: String
        let link: Link
        let hasKnownDevice: Bool
        let discovered: [Device]
    }

    struct Actions {
        let disconnect: () -> Void
        let stopScanning: () -> Void
        let reconnect: () -> Void
        let startScanning: () -> Void
        let connect: (String) -> Void
    }

    let content: Content
    let actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            statusRow
            HStack(spacing: 8) {
                stateDrivenButtons
                Spacer()
            }
            discoveredRows
        }
    }

    @ViewBuilder
    private var discoveredRows: some View {
        if content.link == .scanning {
            ForEach(content.discovered) { discoveredButton($0) }
        }
    }

    private func discoveredButton(_ device: Device) -> some View {
        DiscoveredSensorButton(name: device.name) { actions.connect(device.id) }
    }

    private var statusRow: some View {
        HStack {
            Image(systemName: content.icon)
                .foregroundStyle(color)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(content.title)
                    .font(.body)
                Text(content.statusLine)
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            }
            Spacer()
            statusBadge
        }
    }

    private var statusBadge: some View {
        Text(badge)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(color.opacity(0.18)))
            .foregroundStyle(color)
    }

    @ViewBuilder
    private var stateDrivenButtons: some View {
        if content.link == .connected {
            disconnectButton
        } else if content.link == .scanning {
            stopScanningButton
        } else if content.hasKnownDevice {
            reconnectButton
            pairAnotherButton
        } else {
            pairButton
        }
    }

    private var disconnectButton: some View {
        Button(role: .destructive, action: actions.disconnect) {
            Label(String(localized: "Disconnect", bundle: LanguageManager.appBundle), systemImage: "xmark.circle")
        }
    }

    private var stopScanningButton: some View {
        Button(role: .destructive, action: actions.stopScanning) {
            Label(String(localized: "Stop scanning", bundle: LanguageManager.appBundle), systemImage: "stop.circle")
        }
    }

    private var reconnectButton: some View {
        Button(action: actions.reconnect) {
            Label(String(localized: "Reconnect", bundle: LanguageManager.appBundle), systemImage: "arrow.clockwise")
        }
    }

    private var pairAnotherButton: some View {
        Button(action: actions.startScanning) {
            Label(String(localized: "Pair another", bundle: LanguageManager.appBundle), systemImage: "magnifyingglass")
        }
    }

    private var pairButton: some View {
        Button(action: actions.startScanning) {
            Label(String(localized: "Pair", bundle: LanguageManager.appBundle), systemImage: "magnifyingglass")
        }
    }

    private var color: Color {
        switch content.link {
        case .connected: return .green
        case .connecting, .scanning: return .blue
        case .disconnected: return content.hasKnownDevice ? .orange : .gray
        }
    }

    private var badge: String {
        switch content.link {
        case .connected: return String(localized: "Connected", bundle: LanguageManager.appBundle)
        case .connecting: return String(localized: "Connecting", bundle: LanguageManager.appBundle)
        case .scanning: return String(localized: "Scanning", bundle: LanguageManager.appBundle)
        case .disconnected:
            return content.hasKnownDevice
                ? String(localized: "Off", bundle: LanguageManager.appBundle)
                : String(localized: "Not paired", bundle: LanguageManager.appBundle)
        }
    }
}

// MARK: - Discovered sensor button

/// One device a scan found: tap to pair. The Polar, foot pod and PM5 scan
/// results all use it.
private struct DiscoveredSensorButton: View {
    let name: String
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .foregroundStyle(AppTheme.terracotta)
                Text(verbatim: name)
                Spacer()
                Text(String(localized: "Tap to pair", bundle: LanguageManager.appBundle))
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
