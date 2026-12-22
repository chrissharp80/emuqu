//
//  ProviderConsentSheet.swift
//  Emuqu
//
//  Per-provider data-sharing consent. Shown the first time the user
//  sends a message to a particular hosted AI provider (Claude, ChatGPT,
//  Gemini, Grok, DeepSeek). Apple Intelligence is on-device and never
//  presents this sheet.
//
//  Distinct from the generic first-
//  launch HealthDisclaimer because the user can add or change providers
//  weeks after onboarding; the disclosure must follow the act of sending
//  data, not the act of installing the app.
//

import SwiftUI

struct ProviderConsentSheet: View {
    /// Materials go opaque when the user asks for reduced transparency —
    /// iOS does not substitute for you. See `AdaptiveMaterial`.
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let provider: ProviderID
    let onAccept: () -> Void
    let onDecline: () -> Void
    /// Opened from the provider's Settings page rather than by a send:
    /// nothing is waiting to go, so the buttons agree or step away instead
    /// of sending.
    var fromSettings = false

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            consentScroll
        }
    }

    private var consentScroll: some View {
        ScrollView {
            consentBody
        }
        .navigationTitle(Self.title(for: provider))
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { consentActionBar }
        .interactiveDismissDisabled()
    }

    private var consentActionBar: some View {
        VStack(spacing: 10) {
            Button {
                onAccept()
                dismiss()
            } label: {
                Text(acceptLabel)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

            dontSendButton
                .buttonStyle(.bordered)
                .controlSize(.large)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
        .background(AdaptiveMaterial.ultraThin(reduceTransparency))
    }
    private var consentBody: some View {
        VStack(alignment: .leading, spacing: 18) {
            consentHeader
            ForEach(Self.disclosureSections(for: provider), id: \.heading) { section in
                Text(section.heading)
                    .font(.subheadline.bold())
                bulletList(section.bullets)
            }
            privacyPolicyLink
        }
        .padding(20)
    }

    private var acceptLabel: String {
        fromSettings
            ? String(localized: "I Agree", bundle: LanguageManager.appBundle)
            : String(localized: "Send and remember for \(provider.displayName)", bundle: LanguageManager.appBundle)
    }

    private var consentHeader: some View {
        HStack(spacing: 12) {
            Image(systemName: provider.symbolName)
                .font(.title2)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(fromSettings ? provider.displayName : String(localized: "First send to \(provider.displayName)", bundle: LanguageManager.appBundle))
                    .font(.headline)
                Text(Self.vendorLine(for: provider))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Every assistant searches the web through Tavily when a Tavily key is
    /// saved; without one, through Anthropic with the user's Claude key once
    /// Claude is set up (`WebSearchService.Route`), whichever assistant asked,
    /// so every sheet names both. Every query passes `WebSearchQueryScreen`
    /// first, and on the Claude route it goes in a request of its own
    /// (`ClaudeWebSearchRelay`). Tavily's terms (May 4, 2026) let it keep
    /// queries and use them to train AI models.
    static var webSearchBullet: String {
        String(localized: """
            If you've turned on web search and the assistant looks something up, the search query is sent to Tavily \
            (tavily.com) to fetch results when you've saved a Tavily key, whichever assistant you use. Tavily keeps queries \
            and may use them to train AI models. Without a Tavily key, if you've set up Claude, the query goes to Anthropic \
            with your Claude key instead, on its own, without your messages or data, and Anthropic runs the search. Emuqu \
            refuses a query with a number in figures, or with a number, age or sex in words in English or another language \
            Emuqu is translated into, so none of your figures, your age or your sex is searched for in those languages.
            """, bundle: LanguageManager.appBundle)
    }

    /// Location-aware features call free, no-account geo services with the
    /// user's coordinates, truncated (~110 m) before they leave the device for
    /// reverse geocoding. The sheet says "the only places your data goes are
    /// the ones named on this screen", so every host is named, including both
    /// Overpass instances (`OverpassClient.endpoints`), which have different
    /// operators.
    static var locationServicesBullet: String {
        String(localized: """
            Location-aware features send your (approximate) coordinates to a few free services — Overpass (OpenStreetMap: \
            nearby roads and trails, at overpass.private.coffee or overpass-api.de), MET Norway (weather during outdoor \
            workouts) and OpenTopoData (elevation). Street names come from Apple's geocoder. Place searches and \
            directions use Apple Maps. No account, no Emuqu server; subject to each service's policy.
            """, bundle: LanguageManager.appBundle)
    }

    /// What each vendor's current API terms say about training or improving
    /// models on what it receives, how long it keeps it and whether people may
    /// review it. Sources:
    /// - Anthropic: Commercial Terms ("may not train models on Customer
    ///   Content from Services"); API data deleted within 30 days, flagged
    ///   content kept up to 2 years (privacy.claude.com).
    /// - OpenAI: API data not used for training unless opted in; abuse
    ///   monitoring logs kept up to 30 days, flagged content may be reviewed
    ///   (developers.openai.com "Your data").
    /// - Google: Gemini API Additional Terms. Unpaid Services: content used to
    ///   improve Google products and machine learning, human reviewers may
    ///   read it, do not submit sensitive or personal information. Paid
    ///   Services (a Cloud project with active billing): not used to improve
    ///   products, logged for a limited time for abuse detection.
    /// - xAI: no training on API data without permission; stored 30 days for
    ///   abuse audits (docs.x.ai security FAQ).
    /// - DeepSeek: privacy policy lists user input among the data used to
    ///   train its models, with an opt-out at privacy@deepseek.com; it does not
    ///   address human review.
    static func dataUseNotes(for provider: ProviderID) -> [String] {
        switch provider {
        case .apple: []
        case .anthropic: [anthropicDataUse]
        case .openai: [openAIDataUse]
        case .gemini: geminiDataUseNotes
        case .grok: [xAIDataUse]
        case .deepseek: [deepSeekDataUse]
        }
    }

    private static var anthropicDataUse: String {
        String(localized: """
            Anthropic's terms for API keys say it does not train its models on what you send. It deletes it within 30 \
            days, except content its systems flag as breaking its usage policy, which it can keep for up to 2 years for \
            safety review.
            """, bundle: LanguageManager.appBundle)
    }

    private static var openAIDataUse: String {
        String(localized: """
            OpenAI does not use what you send through its API to train its models unless you opt in. It keeps it for up to \
            30 days to check for abuse, and its staff may review content its systems flag.
            """, bundle: LanguageManager.appBundle)
    }

    private static var xAIDataUse: String {
        String(localized: """
            xAI does not train on what you send through its API without your permission. It stores it for 30 days so it \
            can be checked if abuse is suspected, then deletes it.
            """, bundle: LanguageManager.appBundle)
    }

    private static var deepSeekDataUse: String {
        String(localized: """
            DeepSeek's privacy policy says it uses what you send to train and improve its models. You can opt out by \
            emailing privacy@deepseek.com. The policy does not say whether people review it.
            """, bundle: LanguageManager.appBundle)
    }

    /// Google's terms differ by whether the key's Cloud project has billing
    /// on, which the app cannot see, so both cases are stated.
    private static var geminiDataUseNotes: [String] {
        [
            String(localized: """
                With a free Gemini key, Google uses what you send, including your health data, to improve its products and AI \
                models, and human reviewers may read it. Google asks that personal or sensitive information not be sent this \
                way.
                """, bundle: LanguageManager.appBundle),
            String(localized: """
                With a key from a Google Cloud project that has billing turned on, Google does not use what you send to \
                improve its products and keeps it only for a limited time to detect misuse. Use a paid key if you choose \
                Gemini.
                """, bundle: LanguageManager.appBundle),
            String(localized: """
                Because Emuqu can't tell a paid key from a free one, Apple's App Store rules leave it no choice: Gemini is \
                never sent what Emuqu reads from Apple Health or your iPhone's pedometer.
                """, bundle: LanguageManager.appBundle)
        ]
    }

    @ViewBuilder
    private var privacyPolicyLink: some View {
        if let url = provider.privacyPolicyURL {
            Link(destination: url) { privacyPolicyLabel }
        }
    }

    private var privacyPolicyLabel: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.up.right.square")
            Text(Self.privacyPolicyTitle(for: provider))
        }
        .font(.subheadline)
    }

    private var dontSendButton: some View {
        Button {
            onDecline()
            dismiss()
        } label: {
            Text(fromSettings ? String(localized: "Not now", bundle: LanguageManager.appBundle) : String(localized: "Don't send", bundle: LanguageManager.appBundle))
                .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private func bulletList(_ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(items, id: \.self) { bulletRow($0) }
        }
    }

    private func bulletRow(_ item: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("•").foregroundStyle(.secondary)
            Text(item)
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - What the sheet discloses

/// The sheet's text as data: the view shows these, and
/// `ProviderConsentTrackerTests` fingerprints each provider's against its
/// version in `ProviderConsentTracker.disclosures`.
extension ProviderConsentSheet {
    /// A heading and its bullets, as the sheet shows them.
    struct DisclosureSection {
        let heading: String
        let bullets: [String]
    }

    static func title(for provider: ProviderID) -> String {
        String(localized: "Share data with \(provider.displayName)?", bundle: LanguageManager.appBundle)
    }

    static func vendorLine(for provider: ProviderID) -> String {
        String(localized: "Vendor: \(provider.vendorName)", bundle: LanguageManager.appBundle)
    }

    static func privacyPolicyTitle(for provider: ProviderID) -> String {
        String(localized: "\(provider.vendorName) privacy policy", bundle: LanguageManager.appBundle)
    }

    /// Everything the sheet discloses for `provider`, in the order it shows
    /// it: the title, the vendor line, each section's heading and bullets,
    /// then the privacy-policy link's label and address.
    static func disclosureText(for provider: ProviderID) -> [String] {
        let policy = provider.privacyPolicyURL.map { [privacyPolicyTitle(for: provider), $0.absoluteString] } ?? []
        return [title(for: provider), vendorLine(for: provider)]
            + disclosureSections(for: provider).flatMap { [$0.heading] + $0.bullets }
            + policy
    }

    /// The sections the sheet shows for `provider`, in order. A section with
    /// no bullets for that provider is not shown.
    static func disclosureSections(for provider: ProviderID) -> [DisclosureSection] {
        let bundle = LanguageManager.appBundle
        let residency = residencyNote(for: provider).map { [$0] } ?? []
        return [
            DisclosureSection(heading: String(localized: "What \(provider.displayName) will see", bundle: bundle), bullets: seenItems(for: provider)),
            DisclosureSection(heading: String(localized: "How it leaves your device", bundle: bundle), bullets: howItLeavesItems(for: provider)),
            DisclosureSection(heading: String(localized: "How \(provider.vendorName) may use it", bundle: bundle), bullets: dataUseNotes(for: provider)),
            DisclosureSection(heading: String(localized: "Where your data is processed", bundle: bundle), bullets: residency),
            DisclosureSection(heading: String(localized: "What we don't share", bundle: bundle), bullets: notSharedItems(for: provider))
        ].filter { !$0.bullets.isEmpty }
    }

    /// What `provider` will see: everything for a provider that does not
    /// train on what it receives; for one that may, the health data Emuqu
    /// measures and computes itself, and nothing from Apple Health or the
    /// pedometer (`HealthDataSharing`).
    private static func seenItems(for provider: ProviderID) -> [String] {
        switch provider.dataUse {
        case .notUsedForTraining: seenHealthItems + seenPersonalItems(liveWorkout: liveWorkoutItem)
        case .mayTrainModels: seenMeasuredHealthItems + seenPersonalItems(liveWorkout: measuredLiveWorkoutItem)
        }
    }

    /// The health data Emuqu measures and computes itself, all a provider
    /// that may train on what it receives is given: the strap's readings,
    /// the workouts Emuqu recorded as they are shaped for it
    /// (`HealthDataShaping.session`), the profile values the user entered
    /// (`HealthDataShaping.settings`) and the figures worked out from them,
    /// the elevation figures worked out from the barometer, which measure the
    /// terrain rather than the body (the raw barometer trace is withheld),
    /// and the scores and load Emuqu computes, which are sent whole although
    /// they can count Apple Health's sleep and workouts and the pedometer's
    /// pace (`HealthDataShaping.trainingMetrics` keeps the load figures).
    private static var seenMeasuredHealthItems: [String] {
        [
            String(localized: "Your HRV readings and the heart rate your strap measures", bundle: LanguageManager.appBundle),
            String(localized: "Your latest and previous recovery scores, with Emuqu's analysis of the latest: likely causes, findings and suggestions", bundle: LanguageManager.appBundle),
            String(localized: "Your training load (ATL / CTL / TSB) and the workouts recorded in Emuqu", bundle: LanguageManager.appBundle),
            String(localized: """
                Your recovery scores and training load can count your Apple Health sleep and workouts and the pace your \
                iPhone's pedometer measured: Emuqu computes them on your iPhone and sends the results, not those readings
                """, bundle: LanguageManager.appBundle),
            String(localized: "Your heart-rate zones and maximum heart rate, and the age, sex, weight and VO2 max you entered in Emuqu yourself", bundle: LanguageManager.appBundle),
            String(localized: """
                Your elevation gain and loss, grade and climbs, which Emuqu works out from your iPhone's barometer: they \
                measure the terrain, not your body. The barometer's own second-by-second readings are not sent
                """, bundle: LanguageManager.appBundle)
        ]
    }

    /// The health and training data a provider that does not train on what
    /// it receives will see.
    private static var seenHealthItems: [String] {
        [
            String(localized: "Your HRV readings, heart rate, and resting heart rate", bundle: LanguageManager.appBundle),
            String(localized: "Your latest and previous recovery scores, with Emuqu's analysis of the latest: likely causes, findings and suggestions", bundle: LanguageManager.appBundle),
            String(localized: "Your sleep totals + per-stage breakdown when computed", bundle: LanguageManager.appBundle),
            String(localized: "Your training load (ATL / CTL / TSB) + recent workouts", bundle: LanguageManager.appBundle),
            String(localized: "Today's steps, walking and running distance, and flights climbed from Apple Health", bundle: LanguageManager.appBundle),
            String(localized: "Your overnight vitals: blood oxygen, respiratory rate, and wrist temperature", bundle: LanguageManager.appBundle),
            String(localized: "Your profile: age, sex, weight, VO2 max, and heart-rate zones", bundle: LanguageManager.appBundle)
        ]
    }

    /// The live workout figures a provider that does not train on what it
    /// receives will see.
    private static var liveWorkoutItem: String {
        String(localized: "Your live pace, distance, power, cadence and α1 during a workout, including in the coach's AI-worded interval calls", bundle: LanguageManager.appBundle)
    }

    /// The live workout figures a provider that may train on what it
    /// receives will see: no pace or distance the pedometer measured, and a
    /// foot pod's cadence only (`LiveWorkoutFeed`, `WorkoutAIContext.limited`).
    private static var measuredLiveWorkoutItem: String {
        String(localized: """
            Your live pace and distance from GPS, a foot pod or an indoor trainer, your power, a foot pod's cadence and α1 \
            during a workout, including in the coach's AI-worded interval calls
            """, bundle: LanguageManager.appBundle)
    }

    /// The places, memory, notes, contacts and messages every hosted
    /// provider will see, with `liveWorkout`, the live workout figures it is
    /// given, in its place in the list.
    private static func seenPersonalItems(liveWorkout: String) -> [String] {
        [
            String(localized: """
                Your route, current GPS and saved-route names during a workout, including the coach's spoken updates; your \
                Get Me Back trail while it runs; the start points of your recent trails and GPS workouts; and your position when \
                you ask for directions
                """, bundle: LanguageManager.appBundle),
            String(localized: "Your saved home address and its coordinates, when you ask to be led home", bundle: LanguageManager.appBundle),
            String(localized: "Live weather + reverse-geocoded street name during a workout", bundle: LanguageManager.appBundle),
            liveWorkout,
            String(localized: "Facts, notes and to-dos you or the assistant saved to its memory, which can include health conditions", bundle: LanguageManager.appBundle),
            String(localized: "Your notes, tags and morning check-ins on your recordings, which can mention symptoms or mood", bundle: LanguageManager.appBundle),
            String(localized: "The names, email addresses and notes of your saved email contacts, and your default email recipients, when the assistant looks up a contact or writes an email", bundle: LanguageManager.appBundle),
            String(localized: "The full text of every message you send", bundle: LanguageManager.appBundle)
        ]
    }

    /// How data leaves the device for `provider`, and every other service
    /// it can reach. Tavily and Anthropic's search are named so neither is an
    /// undisclosed third party while the sheet says the only places data goes
    /// are the ones it names.
    private static func howItLeavesItems(for provider: ProviderID) -> [String] {
        [
            String(localized: "Sent over HTTPS directly to \(provider.vendorName)'s API. No Emuqu server in between.", bundle: LanguageManager.appBundle),
            String(localized: "Your API key (stored on-device in Keychain) authenticates the request.", bundle: LanguageManager.appBundle),
            webSearchBullet,
            locationServicesBullet,
            String(localized: "Weather data: MET Norway (CC BY 4.0)", bundle: LanguageManager.appBundle),
            String(localized: "Subject to \(provider.vendorName)'s privacy policy — open it below.", bundle: LanguageManager.appBundle),
            String(localized: "Conversation history is stored on your device and Emuqu doesn't sync it to iCloud; a backup of your device can include it.", bundle: LanguageManager.appBundle)
        ]
    }

    /// A data-residency note for a provider whose API and stored data sit
    /// under a jurisdiction the user should be told about up front, rather
    /// than left to its policy link: DeepSeek's are in the People's Republic
    /// of China. Nil for the US/EU vendors covered by their linked policy.
    private static func residencyNote(for provider: ProviderID) -> String? {
        switch provider {
        case .deepseek:
            String(localized: """
                DeepSeek's API and stored data are hosted in the People's Republic of China. Your messages — including any \
                health and location data — may be processed and retained under PRC law. If that matters to you, use a \
                different provider or Apple Intelligence.
                """, bundle: LanguageManager.appBundle)
        default:
            nil
        }
    }

    /// What the app does not share. The second line claims no analytics and
    /// names this screen as the only list of places data goes, since the geo
    /// services and the search services are named above.
    private static func notSharedItems(for provider: ProviderID) -> [String] {
        appleHealthWithheldItems(for: provider) + [
            String(localized: "Apple Intelligence is on-device. To stop sharing with \(provider.vendorName), withdraw consent in Settings → Flo: choosing Apple Intelligence alone still lets Flo use it when Apple Intelligence can't answer.", bundle: LanguageManager.appBundle),
            String(localized: "Emuqu has no analytics SDK and no ad tracking. The only places your data goes are the ones named on this screen.", bundle: LanguageManager.appBundle)
        ]
    }

    /// For a provider that may train on what it receives, what it is never
    /// sent (`HealthDataSharing.withoutAppleHealth`); nothing for the others.
    /// Memory saved before replies and facts carried a mark
    /// (`TurnSensitivity`) cannot be told apart from text a model wrote from
    /// Apple Health data, so none of it is sent.
    private static func appleHealthWithheldItems(for provider: ProviderID) -> [String] {
        guard provider.dataUse == .mayTrainModels else { return [] }
        return [
            String(localized: """
                No reading Emuqu takes from Apple Health or your iPhone's pedometer goes to \(provider.displayName): no \
                sleep, blood oxygen, respiratory rate, wrist temperature, flights, VO2 max, Apple Watch heart rate or workouts \
                from Apple Health, no steps or the distance, pace, cadence and METs the pedometer measured, no age, sex or \
                weight filled from Apple Health, and no reply, coach cue or memory written from them. \
                \(provider.vendorName) may use what it receives to train its models, and Apple's App Store rules (App Review \
                Guidelines 5.1.2 and 5.1.3) don't let an app give Apple Health or motion data to a company that may mine it, \
                so Emuqu has no choice here. Ask about those with Apple Intelligence, Claude, ChatGPT or Grok.
                """, bundle: LanguageManager.appBundle),
            String(localized: """
                Facts, notes and to-dos saved to the assistant's memory before this version of Emuqu are not sent to \
                \(provider.displayName), because Emuqu can't tell which of them were written from Apple Health data, and \
                Apple's rules then leave it no choice.
                """, bundle: LanguageManager.appBundle)
        ]
    }
}
