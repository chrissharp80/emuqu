// The advice sentences for the morning-feeling check-in.

import Foundation

/// Advice for the morning-feeling check-in, in `NarrativeLanguage`.
///
/// The copy never names a condition the app cannot know, lists symptoms, or
/// ties a referral to an HRV reading: naming a suspected condition and
/// triaging symptoms is the wellness→diagnostic line, whatever the hedging.
/// The tags are USER-SUPPLIED — the user told us how they feel. So the copy
/// acknowledges that and says what it means for training, with no care or
/// medication instructions. The symptom tags (unwell, stomach, headache) end
/// with the general reminder Guideline 1.4.1 asks for — check with a doctor
/// if it's severe or doesn't settle — and low mood ends with a pointer to
/// someone to talk to.
enum FeelingCopy {
    /// Felt good (4 or 5) on a below-par HRV morning.
    static func feelGoodHRVLow(feeling: Int) -> String {
        feeling >= 5
            ? String(localized: "You feel great but your HRV is below par \u{2014} your body may not have caught up yet, ease into the day", bundle: NarrativeLanguage.bundle)
            : String(localized: "You feel good but your HRV is below par \u{2014} your body may not have caught up yet, ease into the day", bundle: NarrativeLanguage.bundle)
    }

    /// Generic low-feeling advice (1 or 2) when the user skipped tagging.
    static func genericFeelBad(hrvGood: Bool, feeling: Int) -> String {
        guard hrvGood else {
            return String(localized: "Autonomic and subjective signals agree \u{2014} rest or easy day, recovery is the priority", bundle: NarrativeLanguage.bundle)
        }
        return feeling <= 1
            ? String(localized: "HRV looks good but you reported feeling terrible \u{2014} listen to your body and consider a lighter day", bundle: NarrativeLanguage.bundle)
            : String(localized: "HRV looks good but you reported feeling poor \u{2014} listen to your body and consider a lighter day", bundle: NarrativeLanguage.bundle)
    }

    static func unwell(hrvGood: Bool) -> String {
        hrvGood
            ? String(localized: "You tagged feeling unwell, and your HRV is still holding \u{2014} a rest day is still the better call. Training while you're run down adds strain your body doesn't need today. If it's severe or doesn't settle, check with a doctor.", bundle: NarrativeLanguage.bundle)
            : String(localized: "You tagged feeling unwell and your HRV is suppressed \u{2014} a day off training makes sense. Give it time before you pick training back up. If it's severe or doesn't settle, check with a doctor.", bundle: NarrativeLanguage.bundle)
    }

    static var stomach: String {
        String(localized: "Stomach upset \u{2014} training can wait until it settles. Ease back in once you're eating and drinking normally again. If it's severe or doesn't settle, check with a doctor.", bundle: NarrativeLanguage.bundle)
    }

    static func hangover(hrvGood: Bool) -> String {
        hrvGood
            ? String(localized: "HRV is often suppressed after drinking; if yours held, the recovery was better than the feeling suggests. Keep any training easy, skip intensity, and drink some water.", bundle: NarrativeLanguage.bundle)
            : String(localized: "Hangover \u{2014} alcohol is suppressing the autonomic signal. Keep any training easy with no intensity, and drink some water.", bundle: NarrativeLanguage.bundle)
    }

    static var allergies: String {
        String(localized: "Allergies \u{2014} the effect on HRV is usually mild. Training is fine; expect reduced performance.", bundle: NarrativeLanguage.bundle)
    }

    static func sore(hrvGood: Bool) -> String {
        hrvGood
            ? String(localized: "Sore with good HRV \u{2014} autonomic recovery is there. Train a different muscle group, easy cardio, or active recovery.", bundle: NarrativeLanguage.bundle)
            : String(localized: "Sore + suppressed HRV \u{2014} full recovery day. Mobility, walking, hydration.", bundle: NarrativeLanguage.bundle)
    }

    static func tired(hrvGood: Bool) -> String {
        hrvGood
            ? String(localized: "Fatigue with HRV holding \u{2014} short session or active recovery. If tiredness persists 3+ days, consider a deload.", bundle: NarrativeLanguage.bundle)
            : String(localized: "CNS fatigue with autonomic signal to match \u{2014} easy aerobic day. Sleep is tonight's priority.", bundle: NarrativeLanguage.bundle)
    }

    static var headache: String {
        String(localized: "Headache \u{2014} keep training light today, or skip it if the headache is bad or getting worse. If it's severe or doesn't settle, check with a doctor.", bundle: NarrativeLanguage.bundle)
    }

    static func stressed(hrvGood: Bool) -> String {
        hrvGood
            ? String(localized: "HRV is fine \u{2014} the stress is psychogenic, not autonomic. Exercise is a proven stress buffer; a calm session or breathwork can regulate the nervous system.", bundle: NarrativeLanguage.bundle)
            : String(localized: "Life stress is showing up in your autonomic signal. Reduce intensity, keep volume if possible. Breathwork and sleep are the highest-leverage tools.", bundle: NarrativeLanguage.bundle)
    }

    static func down(hrvGood: Bool) -> String {
        hrvGood
            ? String(localized: "HRV is fine. Gentle movement, sunlight, and social contact help low mood more than hard training does. If low mood lasts or feels heavy, talk to someone you trust or a health professional.", bundle: NarrativeLanguage.bundle)
            : String(localized: "Low mood + suppressed autonomic \u{2014} a self-care day. Gentle walk outside, connection with someone, basic routines. If low mood lasts or feels heavy, talk to someone you trust or a health professional.", bundle: NarrativeLanguage.bundle)
    }
}
