//
//  ProviderConsentTracker.swift
//  Emuqu
//
//  Per-provider PHI/PII sharing consent tracker.
//
//  The first-launch HealthDisclaimer
//  is generic ("AI uses your provider key") and runs once at app open.
//  But the user can add a Claude key three weeks later and switch
//  providers mid-conversation; without per-provider acknowledgement we'd
//  silently start sending HRV / heart rate / sleep / GPS / named routes
//  to a provider the user hasn't explicitly agreed to. That is HIPAA-
//  adjacent and the App Store privacy nutrition label doesn't disclose
//  third-party AI sharing under the current `AppFunctionality` purpose.
//
//  This tracker is a thin wrapper over UserDefaults keyed per provider.
//  Apple Intelligence (on-device) is exempt — no data leaves the device,
//  so no consent prompt is needed for that provider.
//
//  Two invariants, both of the kind that only hold if you compare this file
//  against the disclosure it claims to version:
//
//    1. A provider's `disclosures` version must be raised whenever its consent
//       sheet gains a material addition (a data-residency note, a web-search
//       disclosure, a location-services disclosure, a model-training
//       disclosure), or nobody is re-prompted.
//
//    2. `revoke(_:)` must have production callers. Otherwise consent, once
//       given, cannot be withdrawn from the shipping app — and removing the
//       API key must withdraw it too, or a user who removed a key and later
//       re-added it resumes hosted sends with no second prompt.
//
//  Both are wired below and in `AIAssistantSettingsPage`. Consent records
//  carry the date they were granted so the UI can show them.
//

import Foundation

@Observable

@MainActor
final class ProviderConsentTracker {
    static let shared = ProviderConsentTracker()

    /// The consent version of each provider that shows the consent sheet.
    ///
    /// Up to version 10 one number covered every provider, and raising it
    /// asked everyone again:
    /// - `1` — the original disclosure language.
    /// - `2` — covers the three additions made under version 1
    ///   without a bump: the DeepSeek data-residency note, the Tavily
    ///   web-search disclosure, and the location-services disclosure.
    /// - `3` — names the data the sheet had left out: overnight vitals, the
    ///   profile, workout-coach updates sent without a question, and saved
    ///   memory facts, which can hold health conditions.
    /// - `4` — names the saved email contacts and default recipients the
    ///   assistant reads to write email, your position when you ask for
    ///   directions, and, on Claude, Anthropic's own web search.
    /// - `5` — names what the assistant was already reading without a line on
    ///   the sheet: today's steps and distance, the Get Me Back trail and recent
    ///   start points, the saved home address, recording notes, tags and
    ///   check-ins, memory notes and to-dos, and Open-Meteo's elevation fallback.
    /// - `6` — weather comes from MET Norway instead of Open-Meteo, elevation
    ///   from OpenTopoData alone, and heat tracking sends nothing.
    /// - `7` — names both Overpass instances the road and trail lookups use,
    ///   overpass.private.coffee and overpass-api.de, which are run by
    ///   different operators.
    /// - `8` — says, per provider, whether the vendor may use what it receives
    ///   to train or improve its models and whether people may review it
    ///   (Google's free Gemini tier does both; DeepSeek's policy lists
    ///   training), and that Tavily may use search queries to improve results.
    /// - `9` — names what every turn and every coach call already carried
    ///   without a line on the sheet: the recovery scores and Emuqu's analysis
    ///   of the latest readings, and the live pace, distance, power, cadence
    ///   and α1 sent with interval calls during a workout.
    /// - `10` — a provider that may train on what it receives (DeepSeek, and
    ///   Gemini, whose free tier does) is shown only what Emuqu measures and
    ///   computes, and the sheet says nothing read from Apple Health or the
    ///   motion sensor goes to it.
    ///
    /// From 10 on each provider has its own version, so a change to one
    /// provider's sheet asks only that provider's users again, and a change to
    /// wording every sheet shares asks every provider's:
    /// - `11`, every provider — Claude searches the web through Tavily like
    ///   every other assistant, so its line on Anthropic's own search is gone;
    ///   the Tavily line says Tavily keeps queries and may train AI models on
    ///   them, and that Emuqu sends no figures, age or sex in a query.
    /// - `12`, DeepSeek and Gemini — their sheets say what they are given
    ///   as it is shaped for them: live pace and distance only from GPS, a
    ///   foot pod or an indoor trainer and a foot pod's cadence, the profile
    ///   values the user entered, the recovery scores and training load that
    ///   can count Apple Health's sleep and workouts, and no memory saved
    ///   before this version.
    /// - `13`, every provider — the Tavily line says the screen reads words
    ///   in English and the languages Emuqu is translated into. DeepSeek's
    ///   and Gemini's sheets also say they get the elevation figures worked
    ///   out from the barometer, which measure the terrain, but not its raw
    ///   readings, that the METs worked out from the pedometer's pace are
    ///   withheld with it, and that training load can count that pace.
    /// - `14`, every provider — the web-search line says that with no Tavily
    ///   key saved and Claude set up, the screened query goes on its own to
    ///   Anthropic with the user's Claude key, and Anthropic runs the search,
    ///   whichever assistant asked. DeepSeek's and Gemini's sheets also say
    ///   that Apple's App Review Guidelines 5.1.2 and 5.1.3 leave Emuqu no
    ///   choice about withholding Apple Health and motion data from them.
    ///
    /// When a provider's sheet changes, its version becomes one above the
    /// highest any provider has: a number is never reused for a provider,
    /// whose earlier consents may still be stored under it.
    ///
    /// **Change this in the same change that edits the sheet.**
    /// `ProviderConsentTrackerTests.testEachConsentSheetIsPinnedToItsProvidersVersion`
    /// fails when a provider's English text changes without a new digest
    /// recorded under a new version.
    static let disclosures: [ProviderID: Int] = [
        .anthropic: 14,
        .openai: 14,
        .grok: 14,
        .gemini: 14,
        .deepseek: 14
    ]

    private static func storageKey(for provider: ProviderID, version: Int) -> String {
        "assistant.consent.v\(version).\(provider.rawValue)"
    }

    /// When consent was granted, so Settings can show it. Additive metadata —
    /// `storageKey` remains the sole gate.
    private static func grantedDateKey(for provider: ProviderID, version: Int) -> String {
        storageKey(for: provider, version: version) + ".grantedAt"
    }

    /// Provider IDs that require explicit consent before the first PHI/PII
    /// payload leaves the device: those with a consent version. Apple
    /// Intelligence runs on-device so it is excluded.
    static let providersRequiringConsent: Set<ProviderID> = Set(disclosures.keys)

    private(set) var acknowledgedProviders: Set<ProviderID> = []

    /// Where consent is kept: the standard defaults in the app, a suite of
    /// its own in a test.
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        for (provider, version) in Self.disclosures where defaults.bool(forKey: Self.storageKey(for: provider, version: version)) {
            acknowledgedProviders.insert(provider)
        }
    }

    /// Whether the user must see a consent sheet before this provider can
    /// receive their data. False for `.apple` (on-device) and for any
    /// previously-acknowledged provider.
    func requiresConsent(_ provider: ProviderID) -> Bool {
        guard Self.providersRequiringConsent.contains(provider) else { return false }
        return !acknowledgedProviders.contains(provider)
    }

    /// Record that the user accepted the data-sharing disclosure for the
    /// given provider. Persists across app launches; no longer counts once
    /// the provider's sheet moves to a new version.
    func acknowledge(_ provider: ProviderID) {
        guard let version = Self.disclosures[provider] else { return }
        acknowledgedProviders.insert(provider)
        defaults.set(true, forKey: Self.storageKey(for: provider, version: version))
        defaults.set(Date(), forKey: Self.grantedDateKey(for: provider, version: version))
    }

    /// Withdraw consent for one provider. The next hosted send re-prompts.
    ///
    /// Reachable in production from Settings → Flo → *provider* →
    /// Withdraw consent, and called automatically when the provider's API key
    /// is removed. Without a production caller the disclosure would be
    /// one-way: agree once, never take it back.
    func revoke(_ provider: ProviderID) {
        acknowledgedProviders.remove(provider)
        guard let version = Self.disclosures[provider] else { return }
        defaults.removeObject(forKey: Self.storageKey(for: provider, version: version))
        defaults.removeObject(forKey: Self.grantedDateKey(for: provider, version: version))
    }

    /// When the user consented to this provider's current sheet, or nil if
    /// they have not. Used by Settings to show what was agreed and when.
    func consentGrantedAt(_ provider: ProviderID) -> Date? {
        guard let version = Self.disclosures[provider],
              defaults.bool(forKey: Self.storageKey(for: provider, version: version)) else { return nil }
        return defaults.object(forKey: Self.grantedDateKey(for: provider, version: version)) as? Date
    }
}
