import Foundation

/// The identifier of the scoring algorithm that produced a recovery score.
///
/// Why it exists governs how the retained heuristics are handled:
///
/// > "Changing history" is a product-migration concern, not a scientific
/// > justification. The correct solution may be score-versioning rather than
/// > silently rewriting history — but historical compatibility is not evidence
/// > for retaining a mechanism.
///
/// That is right. Several inputs to the composite are unvalidated heuristics
/// (resting DFA α1, the PNS−SNS gap; the LF/HF window filter is registered but
/// dormant — the selector never supplies a per-window LF/HF), and training
/// readiness carries one more (the pull of training since the reading). The argument for leaving their arithmetic alone is that
/// changing it rewrites every stored score — which is a reason not to change
/// scores SILENTLY, not a reason to keep the mechanism. Stamping the version
/// onto each score removes that excuse: a future version can drop a heuristic
/// and old scores stay readable and correctly attributed, instead of the
/// archive becoming a silent mixture of two algorithms.
///
/// `Tools/science_register/register.json` records which heuristics each
/// version contains and their validation status.
enum ScoringVersion {
    /// The version this build computes. The assistant context, the knowledge
    /// base and the fact resolver reference it rather than retype it, so they
    /// cannot fall out of step.
    ///
    /// A scoring version names the whole algorithm, the z-score band table
    /// included: this version scores with
    /// `RecoveryScoreCalculator.defaultScoringParameters`
    /// (`scoringParametersV2`, the v2 band table). The band table's
    /// own `version` is not stored on a score; re-binding
    /// `defaultScoringParameters` is a scoring change, so it bumps this
    /// version, and the stored version then tells which table produced a score.
    /// `check_scoring_governance.sh` holds that: it hashes the scoring code
    /// token by token, with every constant it reaches wherever declared, the
    /// band tables and the table this binding names among them, and fails
    /// while the hash moves and this version does not.
    static let current = "v3.41.dec2026"

    /// What a score decoded without a version is called.
    ///
    /// Deliberately not `current`. Scores stored without a version
    /// carry none, and the archive genuinely cannot tell whether they came from
    /// v1 or v2 — the app has a v1→v2 history recompute the user may or may
    /// not have run. Defaulting them to `current` would assert something
    /// unknown; `unversioned` says what is true.
    static let unversioned = "unversioned"
}
