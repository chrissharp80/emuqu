import StoreKit
import SwiftUI

/// Full-screen paywall presented when the user hasn't purchased the app.
struct PaywallView: View {
    @Environment(StoreKitManager.self) private var storeKit
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// Whether this is being shown as a mandatory gate (no dismiss) vs from Settings.
    var isGate: Bool = true

    @State private var showPrivacyPolicy = false
    @State private var showTermsOfUse = false
    @State private var showYourData = false
    @State private var showManageSubscriptions = false
    /// What the last Restore tap found.
    @State private var restoreNotice: String?

    /// One coherent state: the monthly subscription and the lifetime unlock
    /// side by side; for a subscriber, the lifetime unlock and a way to manage
    /// the subscription; and for a lifetime buyer a plain "already active"
    /// with Restore and Done.
    private var offer: PaywallOffer {
        PaywallGatePolicy.offer(
            hasPurchasedProduct: storeKit.hasPurchasedProduct,
            hasActiveSubscription: storeKit.hasActiveSubscription)
    }

    var body: some View {
        // Sections and cards are held in AnyView so the body stays small; see `HeapState`.
        withPaywallChrome(AnyView(paywallStack))
    }

    /// The buttons and the subscription terms stay pinned under the scrolling
    /// feature list, so the terms sit beside the subscribe button. At
    /// accessibility text sizes the pinned part alone can outgrow the screen,
    /// so there the whole page scrolls as one.
    @ViewBuilder
    private var paywallStack: some View {
        if dynamicTypeSize.isAccessibilitySize {
            ScrollView { wholePage }
        } else {
            pinnedLayout
        }
    }

    private var pinnedLayout: some View {
        VStack(spacing: 0) {
            ScrollView { paywallContent }
            bottomSection.layoutPriority(1)
        }
    }

    private var wholePage: some View {
        VStack(spacing: 0) {
            paywallContent
            bottomContent
        }
    }

    private var paywallContent: some View {
        VStack(spacing: 32) {
            headerSection
            featuresSection
            recoveryFeatures
            moreFeatures
            pricingSection
        }
        .padding(.horizontal, 24)
        .padding(.top, 40)
        .padding(.bottom, 24)
    }

    /// No swipe-dismiss control here: the launch gate is a full-screen cover,
    /// which cannot be swiped away, and Settings / More push the paywall in a
    /// navigation stack. A gated user without access leaves through
    /// `continueWithAccessButton` once access exists, not by a gesture.
    private func withPaywallChrome(_ content: some View) -> some View {
        withSheets(
            content
                .background(AppTheme.background.ignoresSafeArea())
                .onAppear { debugLog("[Paywall] onAppear — paywall visible (isGate=\(isGate))") }
                .task { await loadProducts() })
            .alert(
                pendingMessage?.title ?? "",
                // The setter does nothing: SwiftUI writes `false` here on
                // every button dismissal, and the OK button already clears
                // the message it showed. Clearing here as well would clear
                // the next message in line before it was seen.
                isPresented: Binding(get: { pendingMessage != nil }, set: { _ in }),
                presenting: pendingMessage
            ) { shown in
                Button(String(localized: "OK", bundle: LanguageManager.appBundle)) { dismiss(shown) }
            } message: { Text($0.text) }
    }

    private func loadProducts() async {
        debugLog("[Paywall] .task fired — loading products")
        await storeKit.loadProducts()
        debugLog("[Paywall] loadProducts() returned")
    }

    /// One alert for the page, not one per button. Two alerts on one screen
    /// can show only one: a purchase that sets both an error and a notice
    /// lost one. And `bottomSection` can hold two copies of the buttons
    /// (`ViewThatFits`), each carrying its own alert. Messages show one at a
    /// time, the StoreKit error first, and each is cleared by its OK
    /// button, which presents the next.
    private enum PaywallMessage {
        case error(String), purchase(String), restore(String)

        var title: String {
            switch self {
            case .error: String(localized: "Error", bundle: LanguageManager.appBundle)
            case .purchase: String(localized: "Purchase", bundle: LanguageManager.appBundle)
            case .restore: String(localized: "Restore Purchases", bundle: LanguageManager.appBundle)
            }
        }

        var text: String {
            switch self {
            case let .error(text), let .purchase(text), let .restore(text): text
            }
        }
    }

    private var pendingMessage: PaywallMessage? {
        if let error = storeKit.errorMessage { return .error(error) }
        if let notice = storeKit.purchaseNotice { return .purchase(notice) }
        return restoreNotice.map(PaywallMessage.restore)
    }

    /// Clears the message the alert showed, and only that one: a field that
    /// has since been given a new text keeps it, so it is shown next.
    private func dismiss(_ shown: PaywallMessage) {
        switch shown {
        case let .error(text) where storeKit.errorMessage == text: storeKit.errorMessage = nil
        case let .purchase(text) where storeKit.purchaseNotice == text: storeKit.purchaseNotice = nil
        case let .restore(text) where restoreNotice == text: restoreNotice = nil
        case .error, .purchase, .restore: break
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        VStack(spacing: 12) {
            paywallLogo

            Text(String(localized: "Emuqu", bundle: LanguageManager.appBundle))
                .font(.title.bold())
                .foregroundColor(AppTheme.textPrimary)

            Text(String(localized: "Professional HRV Recovery Tracking", bundle: LanguageManager.appBundle))
                .font(.subheadline)
                .foregroundColor(AppTheme.textSecondary)
        }
    }

    private var paywallLogo: some View {
        ZStack {
            Circle()
                .fill(
                    LinearGradient(
                        colors: [AppTheme.primary, AppTheme.primaryDark],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 80, height: 80)

            Image(systemName: "waveform.path.ecg")
                .scaledFont(size: 36, weight: .medium)
                .foregroundColor(.white)
        }
        .accessibilityHidden(true)
    }

    // MARK: - Features

    private var featuresSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            featureRow(
                icon: "moon.stars.fill",
                color: AppTheme.primary,
                title: String(localized: "Overnight HRV Recording", bundle: LanguageManager.appBundle),
                subtitle: String(localized: "All night, with a Polar H10 chest strap or Verity Sense armband", bundle: LanguageManager.appBundle)
            )

        }
    }

    private var recoveryFeatures: some View {
        VStack(alignment: .leading, spacing: 16) {
            featureRow(
                icon: "chart.line.uptrend.xyaxis",
                color: AppTheme.sage,
                title: String(localized: "Recovery & Readiness Scores", bundle: LanguageManager.appBundle),
                subtitle: String(localized: "Know when to push hard and when to rest", bundle: LanguageManager.appBundle)
            )

            featureRow(
                icon: "bed.double.fill",
                color: AppTheme.dustyRose,
                title: String(localized: "Sleep Stage Analysis", bundle: LanguageManager.appBundle),
                subtitle: String(localized: "Deep, core, REM and awake estimates", bundle: LanguageManager.appBundle)
            )

        }
    }

    @ViewBuilder
    private var moreFeatures: some View {
        VStack(alignment: .leading, spacing: 16) {
            featureRow(
                icon: "figure.run",
                color: AppTheme.softGold,
                title: String(localized: "Training Load Tracking", bundle: LanguageManager.appBundle),
                subtitle: String(localized: "Fitness, fatigue and daily load from your workouts", bundle: LanguageManager.appBundle)
            )

            featureRow(
                icon: "icloud.fill",
                color: AppTheme.primary,
                title: String(localized: "Optional Encrypted Sync", bundle: LanguageManager.appBundle),
                subtitle: String(localized: "Off unless you turn it on. Syncs between your devices through your private iCloud account.", bundle: LanguageManager.appBundle)
            )
        }
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.cornerRadius)
                .fill(AppTheme.cardBackground)
        )
    }

    /// The icon has a fixed square frame, aligned with the title, so a long
    /// translated title cannot squeeze it.
    private func featureRow(icon: String, color: Color, title: String, subtitle: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            featureIcon(icon, color: color)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(AppTheme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)

                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(AppTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(subtitle)
    }

    private func featureIcon(_ icon: String, color: Color) -> some View {
        Image(systemName: icon)
            .font(.title3)
            .foregroundColor(color)
            .frame(width: 32, height: 32)
            .accessibilityHidden(true)
    }

    // MARK: - Pricing

    @ViewBuilder
    private var pricingSection: some View {
        switch offer {
        case .subscriptionAndLifetime:
            pricingHeading(
                String(localized: "Unlock Emuqu", bundle: LanguageManager.appBundle),
                caption: String(localized: "Subscribe monthly, or pay once and own it.", bundle: LanguageManager.appBundle))
        case .lifetimeOnly:
            pricingHeading(
                String(localized: "Your monthly subscription is active.", bundle: LanguageManager.appBundle),
                caption: String(localized: "Buy the lifetime unlock to stop paying monthly. Then cancel the subscription in Settings so it does not renew.", bundle: LanguageManager.appBundle))
        case .unlocked where storeKit.hasActiveSubscription && storeKit.subscriptionWillRenew:
            pricingHeading(
                String(localized: "You own the lifetime unlock.", bundle: LanguageManager.appBundle),
                caption: String(localized: "Your monthly subscription still renews. Cancel it with Manage Subscription so you are not charged again.", bundle: LanguageManager.appBundle))
        case .unlocked:
            EmptyView()
        }
    }

    private func pricingHeading(_ title: String, caption: String) -> some View {
        VStack(spacing: 12) {
            Text(title)
                .font(.headline)
                .foregroundColor(AppTheme.textPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Text(caption)
                .font(.caption)
                .foregroundColor(AppTheme.textTertiary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Said the same whether the network failed or the App Store returned no
    /// product: the screen cannot tell the two apart, and both clear on a
    /// retry when they clear at all.
    private var retryProductsButton: some View {
        Button(String(localized: "Purchases aren't available right now. Try Again", bundle: LanguageManager.appBundle)) {
            Task { await storeKit.loadProducts() }
        }
        .font(.subheadline)
        .multilineTextAlignment(.center)
        .disabled(storeKit.isPurchasing)
        .accessibilityIdentifier("paywall.retryProducts")
    }

    /// What Guideline 3.1.2 asks be said before a subscription starts: the
    /// free month where this Apple ID gets it, the price and period after it,
    /// and that it renews until cancelled. It sits with the buttons, not in
    /// the scrolling feature list, so it is on screen beside the subscribe
    /// button on the smallest iPhone, and wraps to as many lines as it needs
    /// in every language and text size. It waits for the price and for
    /// StoreKit's answer on the free month, and so does the button.
    ///
    /// Where the first month is free, the amount that will be billed is the
    /// most prominent price beside the button, in headline type, as Apple
    /// asks of a free-trial sign-up; the button says "free", the line above
    /// it says what follows. Apple's standard Terms of Use (EULA) is linked
    /// under the terms.
    @ViewBuilder
    private var subscriptionTerms: some View {
        if offersSubscription, let price = storeKit.monthlyProduct?.displayPrice, let freeMonth = storeKit.offersFreeMonth {
            VStack(spacing: 6) {
                billedPriceLine(price: price, freeMonth: freeMonth)
                bottomCaption(subscriptionTermsText(price: price, freeMonth: freeMonth))
                    .accessibilityIdentifier("paywall.subscriptionTerms")
                eulaLink
            }
        }
    }

    /// The amount billed after the free month, in headline type. Without the
    /// free month the button itself carries the price.
    @ViewBuilder
    private func billedPriceLine(price: String, freeMonth: Bool) -> some View {
        if freeMonth {
            Text(String(localized: "1 month free, then \(price)/month", bundle: LanguageManager.appBundle))
                .font(.headline)
                .foregroundColor(AppTheme.textPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("paywall.billedPrice")
        }
    }

    /// Apple's standard licence, which governs the subscription; the in-app
    /// "Terms of Use" sheet holds the health disclaimer.
    @ViewBuilder
    private var eulaLink: some View {
        if let standardEULA = Self.standardEULA {
            Link(String(localized: "Terms of Use (EULA)", bundle: LanguageManager.appBundle), destination: standardEULA)
                .font(.caption2)
                .foregroundColor(AppTheme.textTertiary)
                .frame(minHeight: 44)
                .accessibilityIdentifier("paywall.eula")
        }
    }

    /// Apple's Licensed Application End User License Agreement.
    static let standardEULA = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")

    /// Why someone with nothing letting them in is here again: their
    /// subscription ended, or their free trial ran out.
    @ViewBuilder
    private var trialEndedNote: some View {
        if !storeKit.hasActiveAccess, storeKit.hasSubscriptionHistory {
            bottomCaption(String(localized: "Your subscription has ended. Subscribe again or buy the lifetime unlock to keep recording and to see your scores and history again. Everything you recorded is kept.", bundle: LanguageManager.appBundle))
        } else if trialHasEnded {
            bottomCaption(String(localized: "Your free trial has ended. Unlock Emuqu to keep recording and to see your scores and history again. Everything you recorded is kept.", bundle: LanguageManager.appBundle))
        }
    }

    private func bottomCaption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundColor(AppTheme.textSecondary)
            .multilineTextAlignment(.center)
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Bottom (CTA + Legal)

    /// Its own content when that fits under the feature list; scrolling when
    /// a long translation at a large text size would otherwise be clipped.
    private var bottomSection: some View {
        ViewThatFits(in: .vertical) {
            bottomContent
            ScrollView { bottomContent }
        }
    }

    private var bottomContent: some View {
        VStack(spacing: 12) {
            unlockedNote
            trialEndedNote
            subscriptionTerms
            subscribeButton
            purchaseButtons

            skipDebugButton
            legalLinks
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
    }

    @ViewBuilder
    private var skipDebugButton: some View {
        #if DEBUG
            Button(String(localized: "Skip (Debug)", bundle: LanguageManager.appBundle)) {
                storeKit.debugGrantAccess()
                dismiss()
            }
            .font(.caption)
            .foregroundColor(AppTheme.textTertiary)
            .accessibilityIdentifier("paywall.skipDebug")
        #endif
    }

    private var legalLinks: some View {
        HStack(spacing: 16) {
            legalLink(String(localized: "Terms of Use", bundle: LanguageManager.appBundle), id: "paywall.termsOfUse") {
                showTermsOfUse = true
            }
            legalLink(String(localized: "Privacy Policy", bundle: LanguageManager.appBundle), id: "paywall.privacyPolicy") {
                showPrivacyPolicy = true
            }

            yourDataLink
        }
    }

    /// On the gate only. After the trial the gate covers the whole app, and
    /// the privacy policy promises export and deletion at any time; with
    /// only Purchase and Restore on screen, someone who did not buy could do
    /// neither.
    @ViewBuilder
    private var yourDataLink: some View {
        if isGate {
            legalLink(String(localized: "Your Data", bundle: LanguageManager.appBundle), id: "paywall.yourData") {
                showYourData = true
            }
        }
    }

    /// Caption-sized text with a 44 pt-tall hit area.
    private func legalLink(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.caption2)
            .foregroundColor(AppTheme.textTertiary)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .accessibilityIdentifier(id)
    }

    /// Access that never ends, said plainly. A buyer sees it in place of the
    /// offer. A grandfathered beta tester or a developer install sees it
    /// above the unlock, which stays: free access is not a purchase.
    @ViewBuilder
    private var unlockedNote: some View {
        if storeKit.hasPermanentAccess {
            Text(String(localized: "Full access is already active on this device.", bundle: LanguageManager.appBundle))
                .font(.subheadline.weight(.medium))
                .foregroundColor(AppTheme.sageText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("paywall.accessNote")
        }
    }

    /// The subscribe button, once the monthly price and StoreKit's answer on
    /// the free month (both for the terms) have loaded. When the fetch came
    /// back without the monthly product, a retry takes its place.
    ///
    /// One retry on screen: when the lifetime unlock failed too, its retry is
    /// already there.
    @ViewBuilder
    private var subscribeButton: some View {
        if offersSubscription, storeKit.subscriptionUnavailable, !storeKit.productsUnavailable {
            retryProductsButton
        } else if offersSubscription, !storeKit.subscriptionUnavailable {
            subscribeActionButton
        }
    }

    private var subscribeActionButton: some View {
        Button {
            Task { await subscribeAndLeave() }
        } label: {
            buttonLabel(subscribeButtonTitle)
        }
        .buttonStyle(.zen(AppTheme.primary))
        .disabled(storeKit.isPurchasing || storeKit.monthlyProduct == nil || storeKit.offersFreeMonth == nil)
        .accessibilityIdentifier("paywall.subscribe")
    }

    private func buttonLabel(_ title: String) -> some View {
        Group {
            if storeKit.isPurchasing {
                ProgressView()
                    .tint(.white)
            } else {
                Text(title)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// Leaves the paywall once the purchase lands. A subscriber or someone
    /// still in an earlier trial already has access, so nothing else changes
    /// to close it, and without this the screen stays up offering the
    /// unlock just bought.
    private func purchaseAndLeave() async {
        await storeKit.purchase()
        // A subscriber whose subscription is set to renew stays to see that it
        // does, beside Manage Subscription.
        if storeKit.hasPurchasedProduct, !(storeKit.hasActiveSubscription && storeKit.subscriptionWillRenew) { dismiss() }
    }

    /// Leaves the paywall once the subscription is active. From the launch
    /// gate the `isPurchased` flip already closes it; from Settings this pops
    /// back.
    private func subscribeAndLeave() async {
        await storeKit.subscribe()
        if storeKit.hasActiveSubscription { dismiss() }
    }

    @ViewBuilder
    private var purchaseButtons: some View {
        if offersUnlock {
            if storeKit.productsUnavailable {
                retryProductsButton
            } else {
                purchaseButton
                bottomCaption(String(localized: "One payment. Never renews.", bundle: LanguageManager.appBundle))
            }
        }
        manageSubscriptionButton
        restoreButton
        continueWithAccessButton
    }

    /// For a subscriber: Apple's own sheet, where the subscription is
    /// cancelled or changed.
    @ViewBuilder
    private var manageSubscriptionButton: some View {
        if storeKit.hasActiveSubscription {
            Button(String(localized: "Manage Subscription", bundle: LanguageManager.appBundle)) {
                showManageSubscriptions = true
            }
            .font(.subheadline)
            .foregroundColor(AppTheme.textSecondary)
            .accessibilityIdentifier("paywall.manageSubscription")
        }
    }

    private var purchaseButton: some View {
        Button {
            Task { await purchaseAndLeave() }
        } label: {
            purchaseButtonLabel
        }
        .buttonStyle(.zen(offersSubscription ? AppTheme.primaryDark : AppTheme.primary))
        .disabled(storeKit.isPurchasing || storeKit.product == nil)
        .accessibilityIdentifier("paywall.purchase")
        .accessibilityLabel(String(localized: "Purchase Emuqu", bundle: LanguageManager.appBundle))
        .accessibilityHint(String(localized: "One payment. Never renews.", bundle: LanguageManager.appBundle))
    }

    private var purchaseButtonLabel: some View {
        buttonLabel(storeKit.product.map { String(localized: "Lifetime: \($0.displayPrice) once", bundle: LanguageManager.appBundle) }
            ?? String(localized: "Purchase", bundle: LanguageManager.appBundle))
    }

    private var restoreButton: some View {
        Button(String(localized: "Restore Purchases", bundle: LanguageManager.appBundle)) {
            Task { restoreNotice = await storeKit.restore() }
        }
        .font(.subheadline)
        .foregroundColor(AppTheme.textSecondary)
        .disabled(storeKit.isPurchasing)
        .accessibilityLabel(String(localized: "Restore Purchases", bundle: LanguageManager.appBundle))
        .accessibilityHint(String(localized: "Restore a previous purchase from your Apple ID", bundle: LanguageManager.appBundle))
        .accessibilityIdentifier("paywall.restore")
    }

    /// A visible escape for anyone who still has access.
    /// Swipe-to-dismiss alone is not discoverable, and the user who lands here
    /// from "Unlock Now" during a live trial has done nothing wrong: they
    /// looked at the price and decided to keep trialling. It covers everyone
    /// with access: trial, purchased, beta tester, developer install. For a
    /// buyer, with nothing on offer, it reads "Done".
    @ViewBuilder
    private var continueWithAccessButton: some View {
        if storeKit.hasActiveAccess {
            Button(continueTitle) {
                dismiss()
            }
            .font(.subheadline)
            .foregroundColor(AppTheme.textSecondary)
            .accessibilityIdentifier("paywall.continue")
        }
    }

    private var continueTitle: String {
        offer == .unlocked
            ? String(localized: "Done", bundle: LanguageManager.appBundle)
            : String(localized: "Continue", bundle: LanguageManager.appBundle)
    }
}

// MARK: - Offer state

private extension PaywallView {
    private var offersSubscription: Bool { offer == .subscriptionAndLifetime }

    private var offersUnlock: Bool { offer != .unlocked }

    /// An earlier free trial ran out and nothing else lets this person in.
    private var trialHasEnded: Bool {
        !storeKit.hasActiveAccess && storeKit.hasTrialStarted
    }

    private func subscriptionTermsText(price: String, freeMonth: Bool) -> String {
        freeMonth
            ? String(localized: "1 month free, then \(price) per month. The subscription renews automatically until you cancel it in Settings at least 24 hours before the month ends. Cancel during the free month and you are not charged.", bundle: LanguageManager.appBundle)
            : String(localized: "\(price) per month. The subscription renews automatically until you cancel it in Settings at least 24 hours before the month ends.", bundle: LanguageManager.appBundle)
    }

    private var subscribeButtonTitle: String {
        if storeKit.offersFreeMonth == true {
            return String(localized: "Try 1 Month Free", bundle: LanguageManager.appBundle)
        }
        guard let price = storeKit.monthlyProduct?.displayPrice else {
            return String(localized: "Purchase", bundle: LanguageManager.appBundle)
        }
        return String(localized: "Subscribe for \(price)/month", bundle: LanguageManager.appBundle)
    }
}

// MARK: - Sheets

private extension PaywallView {
    /// On the page, not on `legalLinks`, which `bottomSection` can hold two
    /// copies of.
    func withSheets(_ content: some View) -> some View {
        content
            .sheet(isPresented: $showTermsOfUse) { termsOfUseSheet }
            .sheet(isPresented: $showPrivacyPolicy) { privacyPolicySheet }
            .sheet(isPresented: $showYourData) { yourDataSheet }
            .manageSubscriptionsSheet(isPresented: $showManageSubscriptions)
    }

    var yourDataSheet: some View {
        NavigationStack {
            yourDataList
            .navigationTitle(Text(String(localized: "Your Data", bundle: LanguageManager.appBundle)))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { yourDataDoneItem }
        }
    }

    var yourDataList: some View {
        List {
            NavigationLink(String(localized: "Export Data", bundle: LanguageManager.appBundle)) { ExportDataView() }
            NavigationLink(String(localized: "Delete All My Data", bundle: LanguageManager.appBundle)) { DeleteAllDataPage() }
        }
    }

    var yourDataDoneItem: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(String(localized: "Done", bundle: LanguageManager.appBundle)) { showYourData = false }
        }
    }

    var termsOfUseSheet: some View {
        NavigationStack {
            TermsOfUseView()
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { dismissTermsToolbarItem }
        }
    }

    var dismissTermsToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(String(localized: "Done", bundle: LanguageManager.appBundle)) { showTermsOfUse = false }
        }
    }

    var privacyPolicySheet: some View {
        NavigationStack {
            PrivacyPolicyView()
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { dismissPrivacyToolbarItem }
        }
    }

    var dismissPrivacyToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(String(localized: "Done", bundle: LanguageManager.appBundle)) { showPrivacyPolicy = false }
                .accessibilityIdentifier("paywall.privacyDone")
        }
    }
}

// MARK: - Purchase Status (Settings)

/// Compact view shown in Settings to show purchase status.
struct PurchaseStatusView: View {
    @Environment(StoreKitManager.self) private var storeKit

    /// Entire section hidden when the paywall is
    /// fenced off (pre-launch). Avoids both a misleading "Owned"
    /// row and a dead-end navigation link to a no-op paywall.
    @ViewBuilder
    var body: some View {
        if StoreKitManager.paywallEnabled {
            Section {
                purchaseStatusRow
            } header: {
                Text(String(localized: "Purchase", bundle: LanguageManager.appBundle))
            }
        }
    }

    /// Keys off `hasPurchasedProduct`, NOT `isPurchased`.
    ///
    /// `isPurchased` means "has access by any route", so it is true
    /// throughout the trial. Keying "Owned" off it tells a
    /// trialing user they already own the app and removes their
    /// only route to buy it — and does the same to App Review, which
    /// downloads a fresh build, lands in the trial, and then cannot
    /// exercise the in-app purchase it is there to review.
    ///
    /// Beta testers and developer installs also have access without
    /// a purchase; none of them should see "Owned" either.
    ///
    /// A lifetime buyer whose monthly subscription is still set to renew gets the
    /// purchase screen, not the static row: Manage Subscription is there, and
    /// buying the lifetime unlock does not cancel the subscription.
    @ViewBuilder
    private var purchaseStatusRow: some View {
        if storeKit.hasPurchasedProduct, !(storeKit.hasActiveSubscription && storeKit.subscriptionWillRenew) {
            ownedRow
        } else {
            purchaseLink
        }
    }

    private var ownedRow: some View {
        HStack {
            Label(String(localized: "Purchase", bundle: LanguageManager.appBundle), systemImage: "checkmark.seal.fill")
                .foregroundColor(AppTheme.sage)
            Spacer()
            Text(String(localized: "Owned", bundle: LanguageManager.appBundle))
                .foregroundColor(AppTheme.textSecondary)
        }
    }

    private var purchaseLink: some View {
        NavigationLink {
            PaywallView(isGate: false)
        } label: {
            purchaseLinkLabel
        }
    }

    private var purchaseLinkLabel: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(String(localized: "Purchase", bundle: LanguageManager.appBundle), systemImage: "star.fill")
                .foregroundColor(AppTheme.softGold)
            // Reuses the two trial strings the reminder sheet
            // already ships, so this adds no new keys to
            // translate across the 16 shipping locales.
            trialRemainingNote
        }
    }

    @ViewBuilder
    private var trialRemainingNote: some View {
        if PaywallGatePolicy.showsTrialClock(
            hasPermanentAccess: storeKit.hasPermanentAccess, isTrialActive: storeKit.isTrialActive) {
            let days = storeKit.trialDaysRemaining
            Text(
                String(localized: "Free Trial", bundle: LanguageManager.appBundle)
                    + " · "
                    + String(localized: "\(days) days remaining", bundle: LanguageManager.appBundle)
            )
            .font(.caption)
            .foregroundColor(AppTheme.textSecondary)
        }
    }
}

#Preview("Paywall") {
    PaywallView()
        .environment(AppDependencies().services.storeKitManager)
}

#Preview("Status - Active") {
    NavigationStack {
        List {
            PurchaseStatusView()
                .environment(AppDependencies().services.storeKitManager)
        }
    }
}
