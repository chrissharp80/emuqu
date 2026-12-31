import CoreBluetooth
import CoreLocation
import HealthKit
import SwiftUI
import UIKit
import UserNotifications

// MARK: - Settings View

/// Settings hub — each row drills into a sub-page, like iPhone Settings.
struct SettingsView: View {
    @Environment(\.dependencies) var dependencies
    @Environment(RRCollector.self) var collector
    @Environment(LanguageManager.self) private var languageManager
    @Environment(SettingsManager.self) private var settingsManager
    private var logger: DebugLogger { dependencies.app.debugLogger }
    /// The same switch the Troubleshooting page reads: logged problems are
    /// listed there only while Advanced Diagnostics is on.
    @AppStorage("debugModeEnabled") private var debugModeEnabled = false
    var scrollToTopToken: UUID = .init()

    /// Settings search bar at the top. Type
    /// "HR zones" → jumps to the right sub-page. Driven by
    /// SettingsSearchIndex.
    @State private var searchQuery: String = ""
    @State private var navigatingTo: SearchResultRoute?
    /// Built once in `.onAppear` and reused. A computed property here
    /// rebuilds the whole catalogue on every `body` evaluation (i.e. every
    /// keystroke in the search field), re-running all the String(localized:)
    /// lookups and AnyView factories each time — per-keystroke work that
    /// shows up as search jank.
    @State private var cachedSearchEntries: [SettingsSearchEntry] = []
    /// What the last Restore Purchases tap found.
    @State private var restoreNotice: String?
    /// The folded groups below the everyday settings. Closed on every visit.
    @State private var showingMoreSettings = false
    @State private var showingAbout = false

    /// A tapped search result. Pushed onto the same navigation stack as the
    /// Settings rows, so a page reached from search behaves exactly like the
    /// same page reached by tapping through: its own links push, its
    /// environment is the Settings environment, and Back returns to the
    /// results.
    private struct SearchResultRoute: Hashable {
        let id = UUID()
        let entry: SettingsSearchEntry

        static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
        func hash(into hasher: inout Hasher) { hasher.combine(id) }
    }

    /// Settings renders eight groups, in the order of `settingsBody`:
    /// Identity & Profile, Data & Sources, Recovery & Training, Flo,
    /// Notifications, Appearance, Advanced, About & Help. Restore Purchases
    /// sits in its own one-line section per App Review 3.1.1.
    private var filteredSearchResults: [SettingsSearchEntry] {
        cachedSearchEntries.filter { $0.matches(searchQuery) }
    }

    var body: some View {
        ScrollViewReader { scrollProxy in
            settingsList(scrollProxy)
                .scrollContentBackground(.hidden)
                .onChange(of: scrollToTopToken) { scrollToTop(scrollProxy) }
        }
        .background(AppTheme.background.ignoresSafeArea())
        .navigationTitle(String(localized: "Settings", bundle: LanguageManager.appBundle))
        .searchable(text: $searchQuery, placement: .navigationBarDrawer(displayMode: .always), prompt: String(localized: "Search settings", bundle: LanguageManager.appBundle))
        .onAppear { buildSearchCatalogueIfNeeded() }
        // Titles and keywords are localized when built: rebuild on a live
        // language change so search matches the new language.
        .onChange(of: languageManager.revision) {
            cachedSearchEntries = []
            buildSearchCatalogueIfNeeded()
        }
        .navigationDestination(item: $navigatingTo) { $0.entry.destination() }
    }

    private func scrollToTop(_ scrollProxy: ScrollViewProxy) {
        withAnimation { scrollProxy.scrollTo("settingsTop", anchor: .top) }
    }

    private func settingsList(_ scrollProxy: ScrollViewProxy) -> some View {
        List {
            // No row background: the zero-height anchor still got a list cell,
            // which drew as an empty white card above the first section.
            Color.clear.frame(height: 0).listRowSeparator(.hidden).listRowBackground(Color.clear).id("settingsTop")
            listContent(scrollProxy)
        }
    }

    /// Search results take over the list when the user has typed something;
    /// otherwise the standard grouped structure renders. A query of only
    /// spaces counts as empty, as it does for `SettingsSearchEntry.matches`.
    @ViewBuilder
    private func listContent(_ scrollProxy: ScrollViewProxy) -> some View {
        if searchQuery.trimmingCharacters(in: .whitespaces).isEmpty {
            settingsBody(scrollProxy: scrollProxy)
        } else if filteredSearchResults.isEmpty {
            noSearchResultsSection
        } else {
            resultsSection
        }
    }

    private var noSearchResultsSection: some View {
        Section {
            VStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .scaledFont(size: 28)
                    .foregroundStyle(AppTheme.textTertiary)
                Text(String(localized: "No settings match \"\(searchQuery)\"", bundle: LanguageManager.appBundle))
                    .scaledFont(size: 15, weight: .semibold)
                    .foregroundStyle(AppTheme.textPrimary)
                Text(String(localized: "Try a different keyword.", bundle: LanguageManager.appBundle))
                    .scaledFont(size: 13)
                    .foregroundStyle(AppTheme.textSecondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        }
    }

    /// Build the search catalogue once (not per keystroke). Guard against
    /// re-building on every appear so navigating back to Settings doesn't
    /// needlessly re-run the factories.
    private func buildSearchCatalogueIfNeeded() {
        guard cachedSearchEntries.isEmpty else { return }
        cachedSearchEntries = SettingsSearchIndex.entries(scrollToTopToken: scrollToTopToken, settingsManager: settingsManager)
    }

    private func searchResultRow(_ entry: SettingsSearchEntry) -> some View {
        Button {
            navigatingTo = SearchResultRoute(entry: entry)
        } label: {
            searchResultLabel(entry)
        }
        .buttonStyle(.plain)
    }

    private var resultsSection: some View {
        Section {
            ForEach(filteredSearchResults) { searchResultRow($0) }
        } header: {
            Text(String(localized: "Results", bundle: LanguageManager.appBundle))
        }
    }

    private func searchResultLabel(_ entry: SettingsSearchEntry) -> some View {
        HStack(spacing: 12) {
            Image(systemName: entry.systemImage)
                .foregroundStyle(AppTheme.primary)
                .frame(width: 24)
            searchResultText(entry)
            Spacer()
            Image(systemName: "chevron.forward")
                .font(.caption)
                .foregroundStyle(AppTheme.textTertiary)
        }
    }

    private func searchResultText(_ entry: SettingsSearchEntry) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: entry.title)
                .foregroundStyle(AppTheme.textPrimary)
            if !entry.subtitle.isEmpty {
                Text(verbatim: entry.subtitle)
                    .font(.caption)
                    .foregroundStyle(AppTheme.textTertiary)
            }
        }
    }

    @ViewBuilder
    private func settingsBody(scrollProxy: ScrollViewProxy) -> some View {
        Group {
            everydaySection()
            appearanceSection(scrollProxy: scrollProxy)
            helpSection()
            moreSettingsSection()
            aboutSection()
        }
    }

    /// The settings people change: who they are, their body and heart, sleep,
    /// training, their sensors, notifications and Flo.
    @ViewBuilder
    private func everydaySection() -> some View {
        Section {
            // Identifiers so UI tests need not match rows by label, which can
            // hit a banner with the same word instead of the row.
            settingsLink(String(localized: "Profile", bundle: LanguageManager.appBundle), icon: "person.circle", id: "settings.profile") { ProfileSettingsPage() }
            settingsLink(String(localized: "Biometrics", bundle: LanguageManager.appBundle), icon: "heart.circle", id: "settings.biometrics") { BiometricsSettingsPage() }
            settingsLink(String(localized: "Sleep", bundle: LanguageManager.appBundle), icon: "moon.fill", id: "settings.sleep") { SleepSettingsPage() }
            settingsLink(String(localized: "Training", bundle: LanguageManager.appBundle), icon: "figure.run", id: "settings.training") { TrainingSettingsPage() }
            settingsLink(String(localized: "Wearables", bundle: LanguageManager.appBundle), icon: "sensor.tag.radiowaves.forward", id: "settings.wearables") { WearablesSettingsPage() }
            settingsLink(String(localized: "Notifications", bundle: LanguageManager.appBundle), icon: "bell.badge", id: "settings.notifications") { NotificationsSettingsPage() }
            // The row and the tab carry the same word, so it is found by its
            // identifier, not its label.
            settingsLink(String(localized: "Flo", bundle: LanguageManager.appBundle), icon: "sparkles", id: "settings.flo") { AIAssistantSettingsPage() }
        }
    }

    /// A settings row: a localized title with its icon, opening `destination`.
    private func settingsLink(
        _ title: String,
        icon: String,
        id: String,
        @ViewBuilder destination: @escaping () -> some View
    ) -> some View {
        NavigationLink(destination: destination) {
            Label(title, systemImage: icon)
        }
        .accessibilityIdentifier(id)
    }

    /// Help pages and support, kept in view.
    @ViewBuilder
    private func helpSection() -> some View {
        Section {
            NavigationLink { HelpCenterView() } label: {
                Label(String(localized: "Help & Learn", bundle: LanguageManager.appBundle), systemImage: "questionmark.circle")
            }
            .accessibilityIdentifier("settings.helpCenter")
            NavigationLink { MetricExplanationsView() } label: {
                Label(String(localized: "Metric Guide", bundle: LanguageManager.appBundle), systemImage: "waveform.path.ecg")
            }
            .accessibilityIdentifier("settings.metricGuide")
            NavigationLink { RecoveryMethodologyView() } label: {
                Text("How Emuqu scores recovery", bundle: LanguageManager.appBundle)
            }
            .accessibilityIdentifier("settings.methodology")
            supportLink
        } header: {
            Text(String(localized: "Help", bundle: LanguageManager.appBundle))
        }
    }

    /// Everything set once or rarely, folded under one row: data and sync,
    /// reports, modes, tags, routes, permissions, performance, erasing data
    /// and troubleshooting.
    @ViewBuilder
    private func moreSettingsSection() -> some View {
        Section {
            foldToggle(String(localized: "More settings", bundle: LanguageManager.appBundle), id: "settings.showMore", badge: troubleshootingBadgeCount, isOpen: $showingMoreSettings)
            if showingMoreSettings { moreSettingsRows }
        } footer: {
            if showingMoreSettings { eraseFooter }
        }
    }

    @ViewBuilder
    private var moreSettingsRows: some View {
        settingsLink(String(localized: "iCloud & Data", bundle: LanguageManager.appBundle), icon: "icloud", id: "settings.data") { DataSettingsPage() }
        settingsLink(String(localized: "Reports", bundle: LanguageManager.appBundle), icon: "doc.text.image", id: "settings.reports") { ReportsSettingsPage(settingsManager: settingsManager) }
        settingsLink(String(localized: "Modes", bundle: LanguageManager.appBundle), icon: "arrow.triangle.2.circlepath", id: "settings.modes") { ModesSettingsPage(settingsManager: settingsManager) }
        settingsLink(String(localized: "Tags", bundle: LanguageManager.appBundle), icon: "tag", id: "settings.tags") { CustomTagsPage() }
        settingsLink(String(localized: "My Routes", bundle: LanguageManager.appBundle), icon: "map.fill", id: "settings.routes") { SavedRoutesPage() }
        settingsLink(String(localized: "Permissions", bundle: LanguageManager.appBundle), icon: "checkmark.shield", id: "settings.permissions") { PermissionsSettingsPage() }
        settingsLink(String(localized: "Performance & Battery", bundle: LanguageManager.appBundle), icon: "bolt.slash", id: "settings.performance") { PerformanceSettingsPage() }
        settingsLink(String(localized: "Advanced Data Controls", bundle: LanguageManager.appBundle), icon: "lock.shield", id: "settings.advancedDataControls") { AdvancedDataControlsPage() }
        NavigationLink { TroubleshootingPage() } label: { troubleshootingRowLabel }
            .accessibilityIdentifier("settings.troubleshooting")
    }

    private var eraseFooter: some View {
        Text("Erasing all your data sits behind a confirmation step so a stray tap can't wipe your history.", bundle: LanguageManager.appBundle)
    }

    /// The row that opens and closes a folded group, with a count when
    /// something inside wants attention.
    private func foldToggle(_ title: String, id: String, badge: Int, isOpen: Binding<Bool>) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { isOpen.wrappedValue.toggle() }
        } label: {
            foldLabel(title, badge: badge, isOpen: isOpen.wrappedValue)
        }
        .accessibilityIdentifier(id)
        .accessibilityValue(Text(isOpen.wrappedValue ? "Expanded" : "Collapsed", bundle: LanguageManager.appBundle))
    }

    /// Settings section: Appearance, plus the purchase-status rows that sit
    /// directly beneath it.
    @ViewBuilder
    private func appearanceSection(scrollProxy: ScrollViewProxy) -> some View {
        Section {
            NavigationLink { AppearancePage() } label: {
                Label(String(localized: "Appearance", bundle: LanguageManager.appBundle), systemImage: "paintbrush")
            }
            .accessibilityIdentifier("settings.appearance")
            NavigationLink { LanguagePage() } label: { languageRowLabel }
                .accessibilityIdentifier("settings.language")
        } header: {
            Text(String(localized: "Appearance", bundle: LanguageManager.appBundle))
        }
        PurchaseStatusView()
        restorePurchasesSection
    }

    /// Language, with the current selection shown on the trailing edge.
    private var languageRowLabel: some View {
        HStack {
            Label(String(localized: "Language", bundle: LanguageManager.appBundle), systemImage: "globe")
            Spacer()
            Text(AppLanguage.current.displayName)
                .foregroundColor(AppTheme.textSecondary)
        }
    }

    /// Restore (App Review 3.1.1) — only shown when the paywall is live.
    @ViewBuilder
    private var restorePurchasesSection: some View {
        if StoreKitManager.paywallEnabled {
            Section {
                restorePurchasesButton
            } footer: {
                Text("If you previously purchased Emuqu and reinstalled, tap to restore your entitlement from your Apple ID.", bundle: LanguageManager.appBundle)
            }
        }
    }

    private var restorePurchasesButton: some View {
        Button {
            Task { restoreNotice = await dependencies.services.storeKitManager.restore() }
        } label: {
            restorePurchasesLabel
        }
        .disabled(dependencies.services.storeKitManager.isPurchasing)
        .alert(
            String(localized: "Restore Purchases", bundle: LanguageManager.appBundle),
            isPresented: Binding(
                get: { restoreNotice != nil },
                set: { if !$0 { restoreNotice = nil } }
            ),
            presenting: restoreNotice
        ) { _ in
            Button(String(localized: "OK", bundle: LanguageManager.appBundle)) { restoreNotice = nil }
        } message: { Text($0) }
    }

    /// A spinner while the App Store answers, so a slow restore does not read
    /// as a tap that did nothing.
    @ViewBuilder
    private var restorePurchasesLabel: some View {
        if dependencies.services.storeKitManager.isPurchasing {
            HStack {
                Label(String(localized: "Restore Purchases", bundle: LanguageManager.appBundle), systemImage: "arrow.clockwise")
                Spacer()
                ProgressView()
            }
        } else {
            Label(String(localized: "Restore Purchases", bundle: LanguageManager.appBundle), systemImage: "arrow.clockwise")
        }
    }

    /// Troubleshooting, badged with the number of problems the page itself
    /// lists: a crash report from the last run, plus the logged problems when
    /// Advanced Diagnostics is on. Logged problems alone, such as iCloud not
    /// being signed in, are routine on a new install and leave no badge.
    private var troubleshootingRowLabel: some View {
        HStack {
            Label(String(localized: "Troubleshooting", bundle: LanguageManager.appBundle), systemImage: "wrench.and.screwdriver")
            Spacer()
            if troubleshootingBadgeCount > 0 { countBadge(troubleshootingBadgeCount) }
        }
    }

    private func foldLabel(_ title: String, badge: Int, isOpen: Bool) -> some View {
        HStack {
            Text(verbatim: title)
                .foregroundStyle(AppTheme.textPrimary)
            Spacer()
            if badge > 0, !isOpen { countBadge(badge) }
            Image(systemName: "chevron.down")
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.textTertiary)
                .rotationEffect(.degrees(isOpen ? 0 : -90))
        }
        .contentShape(Rectangle())
    }

    private func countBadge(_ count: Int) -> some View {
        Text("\(count)")
            .font(.subheadline)
            .foregroundColor(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(AppTheme.alert)
            .clipShape(Capsule())
    }

    private var troubleshootingBadgeCount: Int {
        let crashes = dependencies.app.crashLogManager.hasPreviousCrash ? 1 : 0
        return crashes + (debugModeEnabled ? logger.errorCatalog.count : 0)
    }

    /// Legal pages and the version, folded under one row.
    @ViewBuilder
    private func aboutSection() -> some View {
        Section {
            foldToggle(String(localized: "About", bundle: LanguageManager.appBundle), id: "settings.showAbout", badge: 0, isOpen: $showingAbout)
            if showingAbout {
                legalLinks
                versionRow
            }
        }
    }

    /// How to reach the developer with a question or a problem: a `mailto:`
    /// link, or the address as text if the link cannot be built.
    @ViewBuilder
    private var supportLink: some View {
        if let mail = AppConfig.contactMailURL(subject: "Emuqu Support") {
            Link(destination: mail) {
                Label(String(localized: "Contact Support", bundle: LanguageManager.appBundle), systemImage: "envelope")
            }
            .accessibilityIdentifier("settings.contactSupport")
        } else {
            Text(verbatim: AppConfig.contactEmail)
        }
    }

    /// Terms, privacy, health disclaimer, and open-source licenses.
    @ViewBuilder
    private var legalLinks: some View {
        NavigationLink { TermsOfUseView() } label: {
            Text("Terms of Use", bundle: LanguageManager.appBundle)
        }
        .accessibilityIdentifier("settings.termsOfUse")
        NavigationLink { PrivacyPolicyView() } label: {
            Text("Privacy Policy", bundle: LanguageManager.appBundle)
        }
        .accessibilityIdentifier("settings.privacyPolicy")
        NavigationLink { HealthDisclaimerView() } label: {
            Text("Health Disclaimer", bundle: LanguageManager.appBundle)
        }
        .accessibilityIdentifier("settings.healthDisclaimer")
        NavigationLink { AcknowledgementsView() } label: {
            Text("Open Source Licenses", bundle: LanguageManager.appBundle)
        }
        .accessibilityIdentifier("settings.acknowledgements")
    }

    private var versionRow: some View {
        HStack {
            Text("Version", bundle: LanguageManager.appBundle)
            Spacer()
            Text(Bundle.main.appVersionString)
                .foregroundColor(AppTheme.textSecondary)
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    NavigationStack {
        SettingsView()
            .environment(AppDependencies().app.settingsManager)
    }
}

// NOTE — PermissionsSettingsPage is in this file because the Views/ group uses
// explicit pbxproj membership, not a synchronized folder: a new standalone
// .swift file is not in the target until it is added in Xcode, and fails to
// compile ("cannot find 'PermissionsSettingsPage' in scope") until then.

/// Permissions status screen. A missing system permission fails silently —
/// most painfully HealthKit **workout write**, which keeps the app's workouts
/// out of Apple Health with no visible reason (only a buried "Not authorized"
/// log line). This surfaces the
/// status of every permission the app depends on, re-prompts the ones iOS still
/// allows to be re-prompted (`.notDetermined`), and deep-links to iOS Settings
/// for the ones the user already declined (iOS won't re-ask those).
///
/// Note on HealthKit **reads**: Apple deliberately withholds read-authorization
/// status for privacy, so a granted/denied read can't be shown here. Only writes
/// are reliably inspectable.
struct PermissionsSettingsPage: View {
    @Environment(\.dependencies) var dependencies
    @Environment(\.openURL) private var openURL
    /// The system permission alert takes the app inactive; reload on return
    /// so a row reflects the user's answer straight away.
    @Environment(\.scenePhase) private var scenePhase

    @State private var healthWrites: [HealthKitAuthorization.WritePermission] = []
    @State private var notifStatus: UNAuthorizationStatus = .notDetermined
    @State private var locationStatus: CLAuthorizationStatus = .notDetermined
    @State private var bluetoothStatus: CBManagerAuthorization = .notDetermined

    private var anyHealthDenied: Bool { healthWrites.contains { $0.status == .sharingDenied } }

    var body: some View {
        Form {
            Section {
                Text(String(localized: "These are the system permissions Emuqu uses. Anything not allowed silently limits the app — grant what's missing here, or open iOS Settings if you already declined it.", bundle: LanguageManager.appBundle))
                    .scaledFont(size: 13)
                    .foregroundStyle(AppTheme.textSecondary)
            }

            markAppleHealthWriteSection
            markNotificationsSection
            markLocationSection
            markBluetoothSection
        }
        .navigationTitle(Text(String(localized: "Permissions", bundle: LanguageManager.appBundle)))
        .scrollContentBackground(.hidden)
        .background(AppTheme.background.ignoresSafeArea())
        .task { await reload() }
        .onChange(of: scenePhase) { _, phase in reloadOnReturn(phase) }
    }

    /// A permission granted in iOS Settings also re-arms the morning push,
    /// which the scheduler skips while notifications are not allowed.
    private func reloadOnReturn(_ phase: ScenePhase) {
        guard phase == .active else { return }
        Task { @MainActor in
            await reload()
            await dependencies.services.morningNotificationScheduler.rescheduleIfNeeded()
        }
    }

    private var markAppleHealthWriteSection: some View {
        // MARK: Apple Health (write)
        Section {
            ForEach(healthWrites) { perm in
                permRow(title: perm.label, state: state(for: perm.status))
            }
            reRequestHealthAccessButton
            if anyHealthDenied {
                openSettingsButton
            }
        } header: {
            Text(String(localized: "Apple Health", bundle: LanguageManager.appBundle))
        } footer: {
            Text(String(localized: "The list above is WRITE access (does your Emuqu data reach Apple Health). READ access — sleep and vitals — is hidden by iOS, so it can't be shown here. If Apple Health has your sleep but Emuqu shows none (common after moving to a new iPhone, where read permissions don't carry over), tap \"Re-request Health access\" — iOS will re-prompt for anything not yet granted, including Sleep. If it was hard-denied, enable it in iOS Settings → Health → Data Access & Devices → Emuqu.", bundle: LanguageManager.appBundle))
        }
    }

    private var reRequestHealthAccessButton: some View {
        Button {
            Task {
                await dependencies.collection.healthKitManager.authorization.forceReauthorize()
                await reload()
            }
        } label: {
            Label(String(localized: "Re-request Health access", bundle: LanguageManager.appBundle), systemImage: "arrow.clockwise")
        }
    }

    private var markNotificationsSection: some View {
        // MARK: Notifications
        Section {
            permRow(title: String(localized: "Notifications", bundle: LanguageManager.appBundle), state: state(for: notifStatus))
            switch notifStatus {
            case .notDetermined:
                allowNotificationsButton
            case .denied:
                openSettingsButton
            default:
                EmptyView()
            }
        } header: {
            Text(String(localized: "Notifications", bundle: LanguageManager.appBundle))
        } footer: {
            Text(String(localized: "Needed for the morning recovery push.", bundle: LanguageManager.appBundle))
        }
    }

    private var allowNotificationsButton: some View {
        Button {
            Task { @MainActor in
                let scheduler = dependencies.services.morningNotificationScheduler
                _ = await scheduler.requestAuthorizationIfNeeded()
                await scheduler.rescheduleIfNeeded()
                await reload()
            }
        } label: {
            Label(String(localized: "Allow notifications", bundle: LanguageManager.appBundle), systemImage: "bell.badge")
        }
    }

    @ViewBuilder
    private var locationPermissionAction: some View {
        switch locationStatus {
        case .notDetermined: allowLocationButton
        case .denied, .restricted: openSettingsButton
        default: EmptyView()
        }
    }

    private var allowLocationButton: some View {
        Button {
            Task { locationStatus = await LocationFinder.requestWhenInUseAuthorization() }
        } label: {
            Label(String(localized: "Allow location", bundle: LanguageManager.appBundle), systemImage: "location")
        }
    }

    private var markLocationSection: some View {
        // MARK: Location
        Section {
            permRow(title: String(localized: "Location", bundle: LanguageManager.appBundle), state: state(for: locationStatus))
            locationPermissionAction
        } header: {
            Text(String(localized: "Location", bundle: LanguageManager.appBundle))
        } footer: {
            Text(String(localized: "Used to map outdoor workouts (GPS route + distance) and for road-aware coaching. Indoor sessions and the recovery score don't need it.", bundle: LanguageManager.appBundle))
        }
    }

    private var markBluetoothSection: some View {
        // MARK: Bluetooth
        Section {
            permRow(title: String(localized: "Bluetooth", bundle: LanguageManager.appBundle), state: state(for: bluetoothStatus))
            if bluetoothStatus == .denied || bluetoothStatus == .restricted {
                openSettingsButton
            }
        } header: {
            Text(String(localized: "Bluetooth", bundle: LanguageManager.appBundle))
        } footer: {
            Text(String(localized: "Required to connect the Polar strap. iOS asks for this the first time you connect a sensor; if it's Denied here, the strap can't connect until you re-enable it in iOS Settings.", bundle: LanguageManager.appBundle))
        }
    }

    // MARK: - Rows

    fileprivate enum PermState { case allowed, denied, notSet, unavailable }

    @ViewBuilder
    private func permRow(title: String, state: PermState) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(state.label)
                .scaledFont(size: 13, weight: .semibold)
                .foregroundStyle(state.color)
        }
    }

    private var openSettingsButton: some View {
        Button {
            if let url = URL(string: UIApplication.openSettingsURLString) {
                openURL(url)
            }
        } label: {
            Label(String(localized: "Open iOS Settings", bundle: LanguageManager.appBundle), systemImage: "gear")
        }
    }

    // MARK: - Status loading + mapping

    @MainActor
    private func reload() async {
        healthWrites = dependencies.collection.healthKitManager.authorization.writePermissionSummary()
        notifStatus = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        locationStatus = LocationFinder.locationAuthorizationStatus()
        bluetoothStatus = CBCentralManager.authorization
    }

    private func state(for s: HKAuthorizationStatus) -> PermState {
        switch s {
        case .sharingAuthorized: .allowed
        case .sharingDenied: .denied
        case .notDetermined: .notSet
        @unknown default: .unavailable
        }
    }

    private func state(for s: UNAuthorizationStatus) -> PermState {
        switch s {
        case .authorized, .provisional, .ephemeral: .allowed
        case .denied: .denied
        case .notDetermined: .notSet
        @unknown default: .unavailable
        }
    }

    private func state(for s: CLAuthorizationStatus) -> PermState {
        switch s {
        case .authorizedAlways, .authorizedWhenInUse: .allowed
        case .denied, .restricted: .denied
        case .notDetermined: .notSet
        @unknown default: .unavailable
        }
    }

    private func state(for s: CBManagerAuthorization) -> PermState {
        switch s {
        case .allowedAlways: .allowed
        case .denied, .restricted: .denied
        case .notDetermined: .notSet
        @unknown default: .unavailable
        }
    }
}

private extension PermissionsSettingsPage.PermState {
    var label: String {
        switch self {
        case .allowed: String(localized: "Allowed", bundle: LanguageManager.appBundle)
        case .denied: String(localized: "Denied", bundle: LanguageManager.appBundle)
        case .notSet: String(localized: "Not set", bundle: LanguageManager.appBundle)
        case .unavailable: String(localized: "Unavailable", bundle: LanguageManager.appBundle)
        }
    }

    @MainActor var color: Color {
        switch self {
        case .allowed: AppTheme.sageText
        case .denied: AppTheme.terracottaText
        case .notSet: AppTheme.wongCautionText
        case .unavailable: AppTheme.textTertiary
        }
    }
}
