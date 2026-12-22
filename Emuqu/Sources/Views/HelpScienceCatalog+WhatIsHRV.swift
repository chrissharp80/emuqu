// The HRV Science category's "What is HRV" article and what moves HRV,
// personalized by age.

import SwiftUI

extension HelpScienceCatalog {
    static func whatIsHRV(forAge age: Int?) -> HelpArticle {
        HelpArticle(
            id: "what-is-hrv",
            title: "What Is HRV?",
            icon: "waveform.path.ecg",
            summary: "Heart rate variability — what it is and why it matters",
            sections: [
                .text("Heart Rate Variability (HRV) is the variation in time between consecutive heartbeats. A heart rate of 60 bpm doesn't mean one beat per second — the intervals vary: 980ms, 1020ms, 970ms, 1050ms. That variation IS your HRV."),
                .heading("Why Variability Is Good"),
                .text("A healthy heart doesn't beat like a metronome. Higher variability means your autonomic nervous system (ANS) is responsive — it can quickly shift between \"go\" (sympathetic) and \"rest\" (parasympathetic) modes. This flexibility = resilience."),
                .heading("What Affects HRV"),
                .bullets(hrvInfluences(forAge: age)),
                .tip("HRV is one of the most widely studied non-invasive measures of autonomic nervous system activity. It can shift on days when you feel no different, which is why your trend over several days says more than any single reading.")
            ]
        )
    }

    /// What moves HRV. The age line is personalised when we know the reader's age.
    private static func hrvInfluences(forAge age: Int?) -> [String] {
        let ageBullet = age.map {
            HelpLocalization.format("Age — at {age}, your ANS has a natural baseline that differs from a 20-year-old's. This is normal physiology, and the app accounts for it", ["age": "\($0)"])
        } ?? "Age (HRV naturally decreases with age)"
        return [
            "Sleep quality and duration",
            "Training load and recovery status",
            "Stress (both physical and psychological)",
            "Alcohol consumption",
            "Illness and immune activation",
            ageBullet,
            "Fitness level (higher fitness generally = higher HRV)"
        ]
    }
}
