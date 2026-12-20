import StoreKit
import SwiftUI

/// Asks the system for an App Store rating once the dashboard's hero ring has
/// revealed a score, if `ReviewPromptPolicy` allows it. Kept out of
/// `DashboardV2View` so the dashboard only declares where the ask belongs.
struct ReviewPromptOnReveal: ViewModifier {
    @Environment(\.requestReview) private var requestReview
    @Environment(\.scenePhase) private var scenePhase
    /// The score the hero ring finished revealing; nil until it has.
    let revealedScore: Int?
    let isActive: Bool
    let baselineNights: Int

    func body(content: Content) -> some View {
        content.onChange(of: revealedScore) { _, score in
            requestIfEligible(revealedScore: score)
        }
    }

    /// Asks and records the ask in one step. The ask is recorded even though
    /// the system may decide to show nothing.
    private func requestIfEligible(revealedScore: Int?) {
        let defaults = UserDefaults.standard
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        guard !UITestLaunchArguments.isUITestRun,
              ReviewPromptGate.shouldAsk(
                  revealedScore: revealedScore, isActive: isActive, scenePhase: scenePhase,
                  policyAllows: policyAllows(version: version, defaults: defaults)
              ) else { return }
        defaults.set(version, forKey: ReviewPromptPolicy.lastVersionKey)
        defaults.set(Date(), forKey: ReviewPromptPolicy.lastDateKey)
        requestReview()
    }

    private func policyAllows(version: String, defaults: UserDefaults) -> Bool {
        ReviewPromptPolicy.shouldRequest(
            baselineNights: baselineNights,
            hasScore: true,
            currentVersion: version,
            lastRequestedVersion: defaults.string(forKey: ReviewPromptPolicy.lastVersionKey),
            lastRequestedDate: defaults.object(forKey: ReviewPromptPolicy.lastDateKey) as? Date,
            now: Date()
        )
    }
}

/// Whether the dashboard may ask for a rating now: a score has been revealed,
/// the dashboard tab is selected, the app is in the foreground, and the policy
/// allows it.
enum ReviewPromptGate {
    static func shouldAsk(revealedScore: Int?, isActive: Bool, scenePhase: ScenePhase, policyAllows: Bool) -> Bool {
        revealedScore != nil && isActive && scenePhase == .active && policyAllows
    }
}
