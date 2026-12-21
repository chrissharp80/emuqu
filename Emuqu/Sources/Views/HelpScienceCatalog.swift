import SwiftUI

// The sleep, training-load, vitals and HRV-science help categories.
//
// Its own enum rather than an extension of HelpContent: these four categories
// are a self-contained body of reference copy that nothing else in HelpContent
// reads, and the only references are the four names in the `categories` list.

// The metric band descriptions in this file state a
// range, not a verdict — never "potentially pathological", "clear
// parasympathetic dominance", "This IS your parasympathetic system in action"
// or "Strong sympathetic dominance — something significant is going on".
//
// One HRV-derived number cannot establish an autonomic state or a pathology,
// and App Review Guideline 1.4.1 judges a health app on whether it can
// substantiate what it asserts. The bands still say what is unusual; they no
// longer say what it means about the reader. `Tools/copy_linter` enforces the
// certainty patterns that caught these, so the wording cannot drift back.

enum HelpScienceCatalog {
    // MARK: HRV Science

    @MainActor static func hrvScience(forAge age: Int? = nil) -> HelpCategory {
        HelpCategory(
            id: "hrv-science",
            title: "HRV Science",
            icon: "brain",
            color: AppTheme.sdnnColor,
            articles: [whatIsHRV(forAge: age), metricsGuide(forAge: age), dfaExplainedArticle()]
        )
    }
}
