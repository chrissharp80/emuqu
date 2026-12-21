#!/usr/bin/env bash
#
# Prove the test suite catches a real defect.
#
# ## Why this exists
#
# A passing suite does not demonstrate that the tests would fail if the code
# were wrong. Coverage does not demonstrate that either —
# coverage says a line executed, not that any assertion depended on its result.
# A suite can execute every line of a scoring function and still pass when the
# scores come out inverted.
#
# `verify_gates_fail.sh` already applies this discipline to the GATES: plant a
# violation, require the gate to go red. This is the same idea aimed at the
# TESTS: change the meaning of production code, require the suite to notice.
#
# Deliberately not a mutation-testing framework. A framework mutates everything
# and reports a percentage, which on a codebase this size is a number nobody
# acts on and a CI bill nobody wants. This mutates a small, chosen set of
# high-stakes behaviours — the arithmetic behind a recovery score, the
# threshold that labels it, the branch that decides whether health data is
# written encrypted — and requires each one to be caught. A survivor here is
# not a statistic; it names a specific behaviour nothing is asserting.
#
#     ./scripts/verify_tests_fail.sh            # every mutation
#     ./scripts/verify_tests_fail.sh pnn50      # one, by substring
#
# Needs a simulator and a build per mutation, so it is NOT part of `make ci`.
# Run it when the analysis or storage code changes.

#
# ## A note on the mutations themselves
#
# A survivor can be a bug in the script rather than a gap in the suite: a
# mutation that names a suite which does not cover the function it changed, or
# one that rewrites the first `.completeFileProtection` in the file — inside a
# doc comment, so it changes no behaviour and the tests are right to stay
# green.
#
# That is the same failure this repository keeps finding, here in the tool
# built to find it: a check that reports a result while measuring nothing. A
# survivor is only meaningful once the mutation is confirmed to alter behaviour
# and the named suite is confirmed to exercise it.

set -uo pipefail
cd "$(dirname "$0")/.."

source "$(dirname "$0")/lib/preflight.sh"
source "$(dirname "$0")/lib/xcodebuild.sh"

FILTER="${1:-}"
# MUTATION_SHARD="<index>/<count>" runs one share of the mutations, so CI can
# spread them over parallel jobs: the mutations, in file order, are cut into
# <count> runs of equal length and share <index> takes run <index>. Equal
# runs mean equal builds per job, and a suite's mutations sit together in this
# file, so a share re-runs few suite baselines.
SHARD="${MUTATION_SHARD:-0/1}"
SHARD_INDEX="${SHARD%/*}"; SHARD_COUNT="${SHARD#*/}"
if ! [[ "$SHARD_INDEX" =~ ^[0-9]+$ && "$SHARD_COUNT" =~ ^[1-9][0-9]*$ ]] || (( SHARD_INDEX >= SHARD_COUNT )); then
    echo "verify_tests_fail: MUTATION_SHARD must be <index>/<count> with index < count, got '$SHARD'." >&2
    exit 64
fi
MUTATION_TOTAL="$(grep -c '^mutate "' scripts/verify_tests_fail.sh)"
MUTATION_INDEX=0
GREEN_SUITES=$'\n'
PROJECT="Emuqu.xcodeproj"
SCHEME="Emuqu"
DERIVED="${MUTATION_DERIVED_DATA:-build/MutationDerivedData}"
PASS=0; FAIL=0; SKIP=0; INVALID=0

DEST="$(./scripts/select_simulator_destination.sh "$SCHEME" "$PROJECT")"
if [[ -z "$DEST" ]]; then
    echo "verify_tests_fail: no simulator destination available." >&2
    exit 70
fi

BACKUP_DIR="$(gate_mktemp_dir verify-tests)" || exit $?
TOUCHED=()

backup() { local f="$1"; cp "$f" "$BACKUP_DIR/$(printf '%s' "$f" | tr '/' '_')"; TOUCHED+=("$f"); }
restore_all() {
    local f
    for f in "${TOUCHED[@]:-}"; do
        [[ -z "$f" ]] && continue
        cp "$BACKUP_DIR/$(printf '%s' "$f" | tr '/' '_')" "$f"
    done
    TOUCHED=()
}
gate_acquire_tree_lock "verify_tests_fail.sh"
trap 'restore_all; rm -rf "$BACKUP_DIR"; gate_release_tree_lock' EXIT INT TERM HUP

# Returns 0 = tests passed, 1 = a test failed an assertion, 2 = the BUILD
# failed, 4 = the run stopped without a test failing an assertion (a simulator
# that disconnected, a runner that crashed mid-suite).
#
# Collapsing all three into a single non-zero reports a transient build
# failure as "the suite was already red" and silently skips the mutation —
# several suites at once on a bad run, each of them passing individually. A
# build failure is an infrastructure problem, not evidence about the tests,
# and must not be mistaken for one.
run_suite() {
    local log="$BACKUP_DIR/run.log"
    if xcodebuild test "$XCODEBUILD_PINNED" -project "$PROJECT" -scheme "$SCHEME" -destination "$DEST" \
        -derivedDataPath "$DERIVED" -only-testing:"$1" \
        -parallel-testing-enabled NO >"$log" 2>&1; then
        return 0
    fi
    # No test ever executed => the build (or the runner) failed.
    if grep -qE "\*\* (BUILD|TEST BUILD) FAILED \*\*|error: (Building|Failed to)" "$log" \
       || ! grep -q "Test Suite\|Test Case" "$log"; then
        return 2
    fi
    # Only a recorded assertion failure is evidence about the code under test:
    # XCTest writes one `<file>:<line>: error: -[Suite test] : <message>` line
    # per failed assertion. A non-zero exit after tests started, with none of
    # those, is an interrupted run, and counting it would credit a mutation to
    # a suite that never asserted anything about it.
    if grep -qE ": error: -\[[^]]+\] : " "$log"; then
        return 1
    fi
    return 4
}

# The suite must be green before the mutation, or a red afterwards proves
# nothing about the mutation. Returns 0 when green; otherwise prints the SKIP
# line, counts it, and returns 1.
baseline_green() {
    local name="$1" suite="$2" baseline
    # The tree is restored after every mutation, so a suite seen green on the
    # unmutated source this run is green on it still.
    [[ "$GREEN_SUITES" == *$'\n'"$suite"$'\n'* ]] && return 0
    run_suite "$suite"; baseline=$?
    # One retry: these are usually transient, and a build failure or an
    # interrupted run must not be recorded as evidence about the tests either way.
    if (( baseline == 2 || baseline == 4 )); then run_suite "$suite"; baseline=$?; fi
    if (( baseline == 0 )); then GREEN_SUITES+="$suite"$'\n'; return 0; fi
    if (( baseline == 4 )); then
        printf "  \033[33mSKIP\033[0m  %-30s the run was interrupted twice (not a test result)\n" "$name"
    elif (( baseline == 2 )); then
        printf "  \033[33mSKIP\033[0m  %-30s BUILD failed (not a test result)\n" "$name"
    else
        printf "  \033[33mSKIP\033[0m  %-30s %s was already red\n" "$name" "$suite"
    fi
    SKIP=$((SKIP + 1)); return 1
}

# Did the last run's compile fail in the mutated file itself?
mutation_broke_build() {
    grep -E ':[0-9]+:[0-9]+: error:' "$BACKUP_DIR/run.log" | grep -qF "/$1:"
}

# Runs the suite against the applied mutation and prints how it was judged:
# 1 = a test failed an assertion, 0 = tests passed, 3 = the mutated file does
# not compile, 2 = the build failed for some other reason on two attempts,
# 4 = the run was interrupted on two attempts.
#
# Only 1 is a catch. A mutation that does not compile is reported red by
# xcodebuild without a single test asserting anything; counting that as
# "caught" is how a case reads PASS for a suite that was never exercised.
mutated_result() {
    local suite="$1" file="$2" code
    run_suite "$suite"; code=$?
    if (( code == 4 )) || { (( code == 2 )) && ! mutation_broke_build "$file"; }; then
        run_suite "$suite"; code=$?
    fi
    if (( code == 2 )) && mutation_broke_build "$file"; then code=3; fi
    echo "$code"
}

report_mutation() {
    local name="$1" suite="$2" code="$3"
    case "$code" in
        1) printf "  \033[32mPASS\033[0m  %-30s %s caught it\n" "$name" "$suite"
           PASS=$((PASS + 1)) ;;
        0) printf "  \033[31mFAIL\033[0m  %-30s SURVIVED — %s asserts nothing about this\n" "$name" "$suite"
           FAIL=$((FAIL + 1)) ;;
        3) printf "  \033[31mFAIL\033[0m  %-30s the mutation does not compile — fix the mutation\n" "$name"
           INVALID=$((INVALID + 1)) ;;
        4) printf "  \033[33mSKIP\033[0m  %-30s the run was interrupted twice (not a test result)\n" "$name"
           SKIP=$((SKIP + 1)) ;;
        *) printf "  \033[33mSKIP\033[0m  %-30s BUILD failed after the mutation (not a test result)\n" "$name"
           SKIP=$((SKIP + 1)) ;;
    esac
}

# Whether the next mutation, by file order, is in this share (see
# MUTATION_SHARD). Called once per mutation, filtered or not.
in_this_shard() {
    local index="$MUTATION_INDEX"
    MUTATION_INDEX=$((MUTATION_INDEX + 1))
    (( index * SHARD_COUNT / MUTATION_TOTAL == SHARD_INDEX ))
}

# mutate <name> <suite> <file> <python mutation>
mutate() {
    local name="$1" suite="$2" file="$3" script="$4" code

    in_this_shard || return
    if [[ -n "$FILTER" && "$name" != *"$FILTER"* ]]; then return; fi
    baseline_green "$name" "$suite" || return

    backup "$file"
    if ! python3 -c "$script" 2>/dev/null; then
        printf "  \033[33mSKIP\033[0m  %-30s could not apply the mutation\n" "$name"
        restore_all; SKIP=$((SKIP + 1)); return
    fi

    code="$(mutated_result "$suite" "$file")"
    restore_all
    report_mutation "$name" "$suite" "$code"
}

echo "Mutating production behaviour; each mutation must be caught."
echo

# pNN50 counts successive differences over 50 ms. Widening the threshold lowers
# every pNN50 the app reports.
mutate "pnn50_threshold" "EmuquTests/TimeDomainTests" \
    "Emuqu/Sources/Analysis/TimeDomainAnalysis.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/TimeDomainAnalysis.swift');s=p.read_text();assert s.count('abs(\$0) > 50')==1;p.write_text(s.replace('abs(\$0) > 50','abs(\$0) > 75'))"

# SDNN is the standard deviation of the clean RR series. Returning the mean
# instead is the kind of substitution a reader skims past.
mutate "sdnn_returns_mean" "EmuquTests/TimeDomainTests" \
    "Emuqu/Sources/Analysis/TimeDomainAnalysis.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/TimeDomainAnalysis.swift');s=p.read_text();assert s.count('sdnn: standardDeviation(cleanRR, mean: meanRR)')==1;p.write_text(s.replace('sdnn: standardDeviation(cleanRR, mean: meanRR)','sdnn: meanRR'))"

# RMSSD is the headline HRV number. Feeding it the raw series rather than the
# successive differences produces a plausible-looking but wrong value.
mutate "rmssd_wrong_input" "EmuquTests/TimeDomainTests" \
    "Emuqu/Sources/Analysis/TimeDomainAnalysis.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/TimeDomainAnalysis.swift');s=p.read_text();assert s.count('rmssd: rootMeanSquare(diffs)')==1;p.write_text(s.replace('rmssd: rootMeanSquare(diffs)','rmssd: rootMeanSquare(cleanRR)'))"

# The range that decides which verdict word a user sees next to the score.
# Shifting it relabels every score at the top of the dashboard.
mutate "recovery_label_inverted" "EmuquTests/RecoveryScoreCalculatorTests" \
    "Emuqu/Sources/Models/ScoreVerdict.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/ScoreVerdict.swift');s=p.read_text();o='        case 90...100: self = .excellent';assert s.count(o)==1;p.write_text(s.replace(o,'        case 91...100: self = .excellent'))"

# The import path converts HealthKit sleep boundaries into recording offsets.
# A bare `Int64(seconds * 1000)` here TRAPS on a non-finite or out-of-range
# date — and its inputs are dates parsed from a user-supplied file. Removing
# the guard does not merely fail the test, it kills the test runner process,
# which is what ships without it.
mutate "import_offset_unguarded" "EmuquTests/ImportSleepWindowTests" \
    "Emuqu/Sources/Import/ImportSleepWindow.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/ImportSleepWindow.swift');s=p.read_text();o='        guard seconds.isFinite else { return .failure(.notFinite) }';assert s.count(o)==1;p.write_text(s.replace(o,''))"

# Get Me Back is a safety screen. With `.greatestFiniteMagnitude` as the no-fix
# sentinel it crashes whenever the accuracy ribbon draws before GPS locks: the
# sentinel is finite, so an `isFinite` guard passes it, and the label then
# computes `Int(1.8e308)`, which traps.
mutate "gps_no_fix_sentinel_unguarded" "EmuquTests/GPSAccuracyLevelTests" \
    "Emuqu/Sources/Utilities/GPSAccuracyLevel.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Utilities/GPSAccuracyLevel.swift');s=p.read_text();o='        guard let meters, meters.isFinite,\n              meters >= Double(Int.min), meters < Double(Int.max) else { return nil }';assert s.count(o)==1;p.write_text(s.replace(o,'        guard let meters else { return nil }'))"

# CoreLocation reports a negative horizontalAccuracy to mean the fix is
# invalid. `case ..<10` matches -1 and reports \"GPS strong\".
mutate "gps_negative_accuracy_reads_good" "EmuquTests/GPSAccuracyLevelTests" \
    "Emuqu/Sources/Utilities/GPSAccuracyLevel.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Utilities/GPSAccuracyLevel.swift');s=p.read_text();o='guard let accuracy, accuracy.isFinite, accuracy >= 0 else { return .waiting }';assert s.count(o)==1;p.write_text(s.replace(o,'guard let accuracy, accuracy.isFinite else { return .waiting }'))"

# The live alpha-1 value drives the app's on-screen training-zone guidance.
# An ectopic beat left in the series drags alpha-1 down and makes an easy run
# read as hard. Widening the rejection threshold is the quiet way to break that.
mutate "dfa_ectopic_threshold_widened" "EmuquTests/LiveDFAAnalyzerTests" \
    "Emuqu/Sources/Analysis/LiveDFAAnalyzer.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/LiveDFAAnalyzer.swift');s=p.read_text();o='let ectopicRatio = HRVThresholds.ectopicThresholdPercent';assert s.count(o)==1;p.write_text(s.replace(o,'let ectopicRatio = 0.50'))"

# Scrubbing genuine beat-to-beat variation flattens alpha-1 the other way, so
# the lower bound matters as much as the upper one.
mutate "dfa_cleans_normal_variation" "EmuquTests/LiveDFAAnalyzerTests" \
    "Emuqu/Sources/Analysis/LiveDFAAnalyzer.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/LiveDFAAnalyzer.swift');s=p.read_text();o='let ectopicRatio = HRVThresholds.ectopicThresholdPercent';assert s.count(o)==1;p.write_text(s.replace(o,'let ectopicRatio = 0.05'))"

# The route-TRIMP "whole loop" test is a BAND. As a floor with no upper bound,
# `max` below it is unreachable and every user who runs past their saved route
# is under-credited.
mutate "route_trimp_whole_loop_unbounded" "EmuquTests/RouteTRIMPEstimatorTests" \
    "Emuqu/Sources/Analysis/RouteTRIMPEstimator.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/RouteTRIMPEstimator.swift');s=p.read_text();o='        let isWholeLoop = recordedDistance >= savedDist * 0.9\n            && recordedDistance <= savedDist * 1.1';assert s.count(o)==1;p.write_text(s.replace(o,'        let isWholeLoop = recordedDistance >= savedDist * 0.9'))"

# A flat elevation step is not a direction change. DEM data is quantised, so
# treating one as a reversal chops sustained climbs into sub-threshold
# fragments and discards them: a quantised 20 m climb reports ZERO gain.
#
mutate "elevation_flat_step_splits_climb" "EmuquTests/TopoElevationServiceTests" \
    "Emuqu/Sources/Services/TopoElevationService.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/TopoElevationService.swift');s=p.read_text();o='            if sign == 0 { return }                      // flat: not a reversal';assert s.count(o)==1;p.write_text(s.replace(o,'            if sign == 0 { runSign = 0; return }'))"

# The threshold is what keeps DEM wobble out of the gain figure. Dropping it
# inflates elevation on every workout.
mutate "elevation_threshold_removed" "EmuquTests/TopoElevationServiceTests" \
    "Emuqu/Sources/Services/TopoElevationService.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/TopoElevationService.swift');s=p.read_text();o='            guard abs(runSum) >= threshold else { return }';assert s.count(o)==1;p.write_text(s.replace(o,'            guard abs(runSum) >= 0 else { return }'))"

# Every HRR reading is kept: a filter on how a reading looks would leave out
# only the poor recoveries, and one strap value missing at +60 s must not end
# the capture.
mutate "hrr_filters_a_rise" "EmuquTests/HRRMonotonicDropTests" \
    "Emuqu/Sources/Analysis/HRRCaptureService.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/HRRCaptureService.swift');s=p.read_text();o='samples.sorted { \$0.offsetSec < \$1.offsetSec }';assert s.count(o)==1;p.write_text(s.replace(o,'samples.filter { \$0.drop >= 0 }.sorted { \$0.offsetSec < \$1.offsetSec }'))"

mutate "hrr_missing_strap_value_ends_capture" "EmuquTests/HRRCaptureServiceTests" \
    "Emuqu/Sources/Analysis/HRRCaptureService.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/HRRCaptureService.swift');s=p.read_text();o='reads.compactMap { read in';assert s.count(o)==1;p.write_text(s.replace(o,'reads.prefix { \$0.hr != nil }.compactMap { read in'))"

# A malformed archive entry must be SKIPPED, not substituted. The tags array
# is decoded on every archive load; turning a bad element into a real tag would
# silently rewrite the user's morning history.
mutate "feeling_tag_garbage_substituted" "EmuquTests/MorningFeelingTagCodecTests" \
    "Emuqu/Sources/Models/MorningFeelingTag.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/MorningFeelingTag.swift');s=p.read_text();o='            if let raw = try? sub.singleValueContainer().decode(String.self),\n               let tag = MorningFeelingTag(rawValue: raw) {\n                result.append(tag)\n            }';assert s.count(o)==1;p.write_text(s.replace(o,'            if let raw = try? sub.singleValueContainer().decode(String.self),\n               let tag = MorningFeelingTag(rawValue: raw) {\n                result.append(tag)\n            } else if let fallback = MorningFeelingTag.allCases.first {\n                result.append(fallback)\n            }'))"

# A short recovered fragment filed as `.overnight` displaces the real
# overnight reading for that date — the user loses the night they recorded.
#
mutate "recovery_short_fragment_as_overnight" "EmuquTests/SessionRecoveryClassificationTests" \
    "Emuqu/Sources/Models/SessionType.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/SessionType.swift');s=p.read_text();o='    static let overnightMinimumBeats = 4_000';assert s.count(o)==1;p.write_text(s.replace(o,'    static let overnightMinimumBeats = 1'))"

# A 5-minute RR file imported as an overnight is scored as a night, and the
# archive's same-night merge folds it into the stored night beside it.
mutate "import_short_recording_as_overnight" "EmuquTests/SessionImportScoringTests" \
    "Emuqu/Sources/Import/RRDataImporter.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/RRDataImporter.swift');s=p.read_text();o='let sessionType = SessionType.ofUntypedRecording(beatCount: points.count, duration: duration)';assert s.count(o)==1;p.write_text(s.replace(o,'let sessionType = SessionType.overnight'))"

# An Emuqu export from before the session_type column, its short readings
# brought back as overnights.
mutate "import_untyped_export_as_overnight" "EmuquTests/SessionImportScoringTests" \
    "Emuqu/Sources/Import/RRDataImporter+FlowHRV.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/RRDataImporter+FlowHRV.swift');s=p.read_text();o='sessionData.sessionType ?? SessionType.ofUntypedRecording(beatCount: points.count, duration: duration)';assert s.count(o)==1;p.write_text(s.replace(o,'sessionData.sessionType ?? SessionType.overnight'))"

# A strap recording rescued under an id of its own that is never listed as a
# rescue is never merged: the crash-to-resume stretch stays a Lost Session.
mutate "rescue_never_listed" "EmuquTests/StrapRescueMergeTests" \
    "Emuqu/Sources/Collection/RRCollector+Lifecycle.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/RRCollector+Lifecycle.swift');s=p.read_text();o='            if start != nil { IdLedger.strapRescues.note(rescueId) }';assert s.count(o)==1;p.write_text(s.replace(o,''))"

# A stored recording the strap refuses to hand over (PFTP 106) no longer holds
# up the night's own recording; the unasked download gives way to an arming.
mutate "refused_strap_file_blocks_arming" "EmuquTests/StrapArmingTests" \
    "Emuqu/Sources/Collection/StrapRecordingCoordinator+Recording.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapRecordingCoordinator+Recording.swift');s=p.read_text();o='so the new recording starts over it.\", cause: .strap)\n                return nil';assert s.count(o)==1;p.write_text(s.replace(o,'so the new recording starts over it.\", cause: .strap)\n                throw PolarManager.PolarError.strapHoldsUndownloadedRecording'))"
mutate "arming_waits_on_unasked_download" "EmuquTests/StrapArmingTests" \
    "Emuqu/Sources/Collection/StrapRecordingCoordinator+Recording.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapRecordingCoordinator+Recording.swift');s=p.read_text();o='        await endUnaskedDownload()\n        try requireArmingAllowed(stillWanted)';assert s.count(o)==1;p.write_text(s.replace(o,'        try requireArmingAllowed(stillWanted)'))"

# The breakdown's HRV claims and go-hard gate read the night's reading against
# the baseline, not the HRV factor score its adjustments move.
mutate "breakdown_reads_hrv_band_from_the_factor_score" "EmuquTests/ScoreBreakdownMessageTests" "Emuqu/Sources/Analysis/ScoreBreakdownCopy.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/ScoreBreakdownCopy.swift');s=p.read_text();o='guard let z = hrvFactor(of: breakdown)?.facts?.hrv?.z else { return nil }';assert s.count(o)==1;p.write_text(s.replace(o,'guard let z = hrvFactor(of: breakdown).map({ factor in (factor.score - 72) / 0.5 }) else { return nil }'))"
mutate "breakdown_holds_go_hard_at_the_baseline" "EmuquTests/ScoreBreakdownMessageTests" "Emuqu/Sources/Analysis/ScoreBreakdownCopy.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/ScoreBreakdownCopy.swift');s=p.read_text();o='return band == .below';assert s.count(o)==1;p.write_text(s.replace(o,'return band != .above'))"

# Discard of Recover on a night already scored leaves the night's backup
# holding the strap's beats unarchived: the merge at the review's end brings
# the declined beats into the night.
mutate "declined_download_left_for_the_stranded_merge" "EmuquTests/StrapRescueMergeTests" \
    "Emuqu/Sources/Collection/MorningSessionPipeline+Processing.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/MorningSessionPipeline+Processing.swift');s=p.read_text();o='        rawBackup.markAsArchived(download.backupId)';assert s.count(o)==1;p.write_text(s.replace(o,''))"

# A declined download kept as a rescue stays listed for the rescue merge,
# which fills the night with it.
mutate "declined_rescue_left_for_the_rescue_merge" "EmuquTests/StrapRescueMergeTests" \
    "Emuqu/Sources/Collection/MorningSessionPipeline+Processing.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/MorningSessionPipeline+Processing.swift');s=p.read_text();o='        IdLedger.strapRescues.clear(download.backupId)';assert s.count(o)==1;p.write_text(s.replace(o,''))"

# Only strap rescues are merged unreviewed; any backup overlapping a night
# would put another recording's beats into it.
mutate "rescue_merges_any_backup" "EmuquTests/StrapRescueMergeTests" \
    "Emuqu/Sources/Services/SessionRecoveryService+StrapRescue.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService+StrapRescue.swift');s=p.read_text();o='        return IdLedger.strapRescues.ids().compactMap { id in';assert s.count(o)==1;p.write_text(s.replace(o,'        return rawBackup.unarchivedSessionIds.compactMap { id in'))"

# The night is the base and the rescue fills only its gaps; adding every
# rescued beat puts each covered heartbeat in twice.
mutate "rescue_fill_counts_beats_twice" "EmuquTests/StrapRescueMergeTests" \
    "Emuqu/Sources/Services/SessionRecoveryService+StrapRescue.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService+StrapRescue.swift');s=p.read_text();o='DataSourceSelector.mergeAddingOnlyUncoveredBeats(internal: nightPoints, streaming: fromNightStart)';assert s.count(o)==1;p.write_text(s.replace(o,'(nightPoints + fromNightStart).sorted { \$0.t_ms < \$1.t_ms }'))"

# The strap's beats after the night's last beat are the same recording's:
# dropping them while the merge marks the rescue archived loses the rest of a
# night saved at the crash.
mutate "rescue_fill_drops_the_rest_of_the_night" "EmuquTests/StrapRescueMergeTests" \
    "Emuqu/Sources/Services/SessionRecoveryService+StrapRescue.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService+StrapRescue.swift');s=p.read_text();o='.filter { \$0.timeMs > first.timeMs }';assert s.count(o)==1;p.write_text(s.replace(o,'.filter { \$0.timeMs > first.timeMs && \$0.timeMs < (nightPoints.last?.t_ms ?? 0) }'))"

# A strap left recording past the night's overnight window holds daytime
# beats; a bound a year later lets them into an accepted night.
mutate "rescue_fill_takes_beats_past_the_night" "EmuquTests/StrapRescueMergeTests" \
    "Emuqu/Sources/Services/SessionRecoveryService+StrapRescue.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService+StrapRescue.swift');s=p.read_text();o='overnightWindowEnd(relativeTo: night.startDate)';assert s.count(o)==1;p.write_text(s.replace(o,'overnightWindowEnd(relativeTo: night.startDate).addingTimeInterval(365 * 86400)'))"

# A rescue is kept under the night and its backup marked archived only when
# the night holds every beat of it; otherwise the beats the night lacks become
# unreachable.
mutate "rescue_merged_without_every_beat_held" "EmuquTests/StrapRescueMergeTests" \
    "Emuqu/Sources/Services/SessionRecoveryService+StrapRescue.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService+StrapRescue.swift');s=p.read_text();o='from: first.timeMs)';assert s.count(o)==1;p.write_text(s.replace(o,'from: Int64.max)'))"

# A rescued beat that starts more than the id-stamp tolerance before the
# night's first beat is not in the night: folding such a rescue drops it.
mutate "rescue_held_ignores_beats_before_the_night" "EmuquTests/StrapRescueMergeTests" \
    "Emuqu/Sources/Services/SessionRecoveryService+StrapRescue.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService+StrapRescue.swift');s=p.read_text();o='let earliestMs = first.timeMs - slackMs';assert s.count(o)==1;p.write_text(s.replace(o,'let earliestMs = first.timeMs - slackMs - 86_400_000'))"

# The merge writes the night's sleep and vitals as stored at the write: a
# refresh written while the merge awaited its analysis is otherwise reverted.
mutate "rescue_snapshots_read_before_the_await" "EmuquTests/StrapRescueMergeTests" \
    "Emuqu/Sources/Services/SessionRecoveryService+StrapRescue.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService+StrapRescue.swift');s=p.read_text();o='SessionMerger.mergeSessionData(from: Self.keepingStoredSnapshots(of: stored, on: imported), into: &merged)';assert s.count(o)==1;p.write_text(s.replace(o,'SessionMerger.mergeSessionData(from: imported, into: &merged)'))"

# The rescore after the merge counts the score change from the score the
# night held before it; the merged night already holds the adopted score.
mutate "rescue_rescore_reads_the_merged_score" "EmuquTests/StrapRescueMergeTests" \
    "Emuqu/Sources/Services/SessionRecoveryService+StrapRescue.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService+StrapRescue.swift');s=p.read_text();o='merged in\", scoreBeforeEdit: scoreBeforeEdit)';assert s.count(o)==1;p.write_text(s.replace(o,'merged in\", scoreBeforeEdit: imported.recoveryScore)'))"

# The stranded-backup merge writes the night's sleep and vitals as stored at
# the write, not those its scoring read before the analysis was awaited.
mutate "stranded_snapshots_read_before_the_await" "EmuquTests/RecoveryCompletenessTests" \
    "Emuqu/Sources/Services/SessionRecoveryService+Backup.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService+Backup.swift');s=p.read_text();o='SessionMerger.mergeSessionData(from: keepingStoredSnapshots(of: night, on: imported), into: &night)';assert s.count(o)==1;p.write_text(s.replace(o,'SessionMerger.mergeSessionData(from: imported, into: &night)'))"

# The rescore after the stranded-backup merge counts the score change from the
# score the night held before the merge.
mutate "stranded_rescore_reads_the_merged_score" "EmuquTests/RecoveryCompletenessTests" \
    "Emuqu/Sources/Services/SessionRecoveryService+Backup.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService+Backup.swift');s=p.read_text();o='merged in\", scoreBeforeEdit: scoreBeforeEdit)';assert s.count(o)==1;p.write_text(s.replace(o,'merged in\", scoreBeforeEdit: imported.recoveryScore)'))"

# A rescore asked for after a merge reads its prior score from the request:
# read from the archive, it is the merged score, and a change the merge's
# adopted score made is never reported.
mutate "rescore_prior_read_after_the_merge" "EmuquTests/RRCollectorTests" \
    "Emuqu/Sources/Collection/SessionReanalysisCoordinator+Listeners.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/SessionReanalysisCoordinator+Listeners.swift');s=p.read_text();o='scoreBeforeEdit: NightBeatsEdit.ScoreBeforeEdit? = nil) async {';assert s.count(o)==1;p.write_text(s.replace(o,'scoreBeforeEdit carried: NightBeatsEdit.ScoreBeforeEdit? = nil) async {\n        let scoreBeforeEdit: NightBeatsEdit.ScoreBeforeEdit? = nil; _ = carried'))"

# A same-night fold asks for the rescore with the score the night held before
# the fold took the other recording's.
mutate "fold_rescore_reads_the_merged_score" "EmuquTests/NightBeatsEditTests" \
    "Emuqu/Sources/Storage/ArchiveStore+MergeTarget.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/ArchiveStore+MergeTarget.swift');s=p.read_text();o='scoreBeforeEdit: existing.recoveryScore)';assert s.count(o)==1;p.write_text(s.replace(o,'scoreBeforeEdit: merged.recoveryScore)'))"

# A batch import's fold asks for the rescore with the score the night held
# before the fold.
mutate "batch_fold_rescore_reads_the_merged_score" "EmuquTests/NightBeatsEditTests" \
    "Emuqu/Sources/Storage/ArchiveStore+Batch.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/ArchiveStore+Batch.swift');s=p.read_text();o='scoreBeforeEdit: scoreBeforeEdit)';assert s.count(o)==1;p.write_text(s.replace(o,'scoreBeforeEdit: existingSession.recoveryScore)'))"

# A paused night is still the Record tab's to resume or finish.
mutate "rescue_into_paused_night" "EmuquTests/StrapRescueMergeTests" \
    "Emuqu/Sources/Services/SessionRecoveryService+StrapRescue.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService+StrapRescue.swift');s=p.read_text();o='night.state == .complete, night.sessionType == .overnight,';assert s.count(o)==1;p.write_text(s.replace(o,'night.sessionType == .overnight,'))"

# Only a recording that began during the night is the night's.
mutate "rescue_began_before_the_night" "EmuquTests/StrapRescueMergeTests" \
    "Emuqu/Sources/Services/SessionRecoveryService+StrapRescue.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService+StrapRescue.swift');s=p.read_text();o='StrapRecordingPolicy.recording(startedAt: start, belongsToSessionStartedAt: night.startDate),';assert s.count(o)==1;p.write_text(s.replace(o,'true,'))"

# Accept writes the review card's copy whole, which would drop a merge made
# into the night under review.
mutate "rescue_into_night_under_review" "EmuquTests/StrapRescueMergeTests" \
    "Emuqu/Sources/Collection/SessionRecoveryCoordinator+StrandedBackups.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/SessionRecoveryCoordinator+StrandedBackups.swift');s=p.read_text();o='            sessionState.needsAcceptance ? sessionState.currentSession?.id : nil,';assert s.count(o)==1;p.write_text(s.replace(o,'            nil,'))"

# A lost session the user deleted stays deleted; merging it puts back beats
# they chose to throw away.
mutate "rescue_deleted_by_the_user_merged" "EmuquTests/StrapRescueMergeTests" \
    "Emuqu/Sources/Services/SessionRecoveryService+StrapRescue.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService+StrapRescue.swift');s=p.read_text();o='            guard !deleted.contains(id), let backup';assert s.count(o)==1;p.write_text(s.replace(o,'            guard let backup'))"

# Without the review's end starting it, the merge waits for a visit to Lost
# Sessions while the night is scored without the stretch.
mutate "review_end_runs_no_merge" "EmuquTests/StrapRescueMergeTests" \
    "Emuqu/Sources/Collection/MorningSessionPipeline+Acceptance.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/MorningSessionPipeline+Acceptance.swift');s=p.read_text();o='        onReviewEnded?()';assert s.count(o)==1;p.write_text(s.replace(o,''))"

# The window-selection method is persisted in every archived session; a changed
# raw value silently re-labels historical readings.
mutate "window_method_raw_value_drift" "EmuquTests/WindowSelectionMethodTests" \
    "Emuqu/Sources/Models/WindowSelectionMethod.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/WindowSelectionMethod.swift');s=p.read_text();o='    case peakRMSSD';assert s.count(o)==1;p.write_text(s.replace(o,'    case peakRMSSD = \"peak_rmssd\"'))"

# An ambiguous recipient name must surface for disambiguation, never resolve
# to a guess — a PDF health report sent to a coin-flip address cannot be taken
# back.
mutate "email_ambiguous_name_guessed" "EmuquTests/EmailContactResolutionTests" \
    "Emuqu/Sources/Models/EmailContact.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/EmailContact.swift');s=p.read_text();o='        guard matches.count == 1 else { return .ambiguous }';assert s.count(o)==1;p.write_text(s.replace(o,''))"

# `effectiveMaxHR` anchors HR reserve in the Banister TRIMP exponential.
# Reverting Tanaka to `220 - age` under-estimates max HR for older adults,
# inflates HR reserve, and over-weights easy activity — a 4-mile walk read as
# a ~100-TRIMP session.
# The formula lives in `MaxHeartRate` so it can be tested as arithmetic rather
# than through an ambient Calendar.
mutate "max_hr_reverts_to_220_minus_age" "EmuquTests/MaxHeartRateTests" \
    "Emuqu/Sources/Analysis/MaxHeartRate.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/MaxHeartRate.swift');s=p.read_text();o='        let computed = Int((208.0 - 0.7 * Double(age)).rounded())';assert s.count(o)==1;p.write_text(s.replace(o,'        let computed = 220 - age'))"

# An implausible resting HR must not be accepted: it blows up HR reserve and
# every TRIMP figure derived from it.
mutate "resting_hr_accepts_implausible" "EmuquTests/EffectiveSettingsTests" \
    "Emuqu/Sources/Models/UserSettings+PhysiologyAnchors.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/UserSettings+PhysiologyAnchors.swift');s=p.read_text();o='        if let user = userRestingHR, user >= 30 { return user }';assert s.count(o)==1;p.write_text(s.replace(o,'        if let user = userRestingHR, user > 0 { return user }'))"

# Normalized power's FOURTH power is what makes it differ from average power.
# Dropping to squared (or to a plain mean) makes every ragged ride read as if
# it were ridden steadily.
mutate "normalized_power_not_fourth_power" "EmuquTests/NormalizedPowerTests" \
    "Emuqu/Sources/Collection/WorkoutSessionLifecycle+Metrics.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutSessionLifecycle+Metrics.swift');s=p.read_text();o='windowMeans.reduce(0) { ' + chr(36) + '0 + pow(' + chr(36) + '1, 4) }';assert s.count(o)==1;p.write_text(s.replace(o,'windowMeans.reduce(0) { ' + chr(36) + '0 + pow(' + chr(36) + '1, 2) }'))"

# The 30-second window is what separates a sustained surge from sample noise.
mutate "normalized_power_window_shrunk" "EmuquTests/NormalizedPowerTests" \
    "Emuqu/Sources/Collection/WorkoutSessionLifecycle+Metrics.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutSessionLifecycle+Metrics.swift');s=p.read_text();o='reduce(0, +) / 30.0 }';assert s.count(o)==1;p.write_text(s.replace(o,'reduce(0, +) / 10.0 }'))"

# The overnight merge offset re-anchors every beat of a child segment onto its
# parent's clock. Truncating instead of rounding loses a millisecond off each
# merge, and dropping the finiteness guard traps on a corrupt stored date.
#
mutate "merge_offset_truncates" "EmuquTests/OvernightMergeOffsetTests" \
    "Emuqu/Sources/Utilities/MillisecondOffset.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Utilities/MillisecondOffset.swift');s=p.read_text();o='        return Int64(ms.rounded())';assert s.count(o)==1;p.write_text(s.replace(o,'        return Int64(ms)'))"

# `percentile` must clamp both indices: clamping only the upper one lets p > 1
# read past the end of the array and p < 0 read negatively — both
# out-of-bounds crashes.
#
mutate "percentile_lower_index_unclamped" "EmuquTests/HRVSleepStageClassifierTests" \
    "Emuqu/Sources/Analysis/HRVSleepStageClassifier+Watch.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/HRVSleepStageClassifier+Watch.swift');s=p.read_text();o='        let clamped = p.isNaN ? 0 : min(max(p, 0), 1)';assert s.count(o)==1;p.write_text(s.replace(o,'        let clamped = p'))"

mutate "merge_offset_range_unguarded" "EmuquTests/OvernightMergeOffsetTests" \
    "Emuqu/Sources/Utilities/MillisecondOffset.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Utilities/MillisecondOffset.swift');s=p.read_text();o='        guard ms >= -representableLimitMs, ms <= representableLimitMs else { return nil }';assert s.count(o)==1;p.write_text(s.replace(o,''))"

# Zones are % of max HR with zone 2 starting at 60 %. Moving that floor to
# 50 % reads easy efforts as zone 2, which shifts every zone shown and every
# zone-drift cue.
mutate "hr_zone_wrong_band" "EmuquTests/WorkoutGeometryTests" \
    "Emuqu/Sources/Collection/WorkoutGeometry.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutGeometry.swift');s=p.read_text();o='        if pct < 0.60 { return 1 }';assert s.count(o)==1;p.write_text(s.replace(o,'        if pct < 0.50 { return 1 }'))"

# A bearing must wrap to [0, 360). A negative one sends a turn cue the wrong way.
mutate "bearing_not_normalised" "EmuquTests/WorkoutGeometryTests" \
    "Emuqu/Sources/Collection/WorkoutGeometry.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutGeometry.swift');s=p.read_text();o='        return (degrees + 360).truncatingRemainder(dividingBy: 360)';assert s.count(o)==1;p.write_text(s.replace(o,'        return degrees'))"

# Distance is written to Apple Health as PER-TICK DELTAS. Writing the
# cumulative reading instead multiplies the user's recorded distance — and it
# lands in their permanent Health record, not just the app.
mutate "healthkit_distance_written_cumulative" "EmuquTests/HealthKitWorkoutExportTests" \
    "Emuqu/Sources/Collection/HealthKitWorkoutExport.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/HealthKitWorkoutExport.swift');o='            let delta = dist - lastDistance';assert (s:=p.read_text()).count(o)==1;p.write_text(s.replace(o,'            let delta = dist'))"

# Active energy must scale with body mass; dropping it hands every user the
# same calorie burn.
mutate "healthkit_energy_ignores_body_mass" "EmuquTests/HealthKitWorkoutExportTests" "Emuqu/Sources/Analysis/WorkoutEnergy.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/WorkoutEnergy.swift');s=p.read_text();o='mlOxygenPerKgPerMET * bodyWeightKg * minutes';assert s.count(o)==1;p.write_text(s.replace(o,'mlOxygenPerKgPerMET * 75.0 * minutes'))"

# The branch that decides whether a session is written encrypted. If nothing
# asserts on it, the encrypted write can silently regress to a plaintext fallback.
mutate "plaintext_write_undetected" "EmuquTests/PendingEncryptionLedgerTests" \
    "Emuqu/Sources/Storage/ArchivePendingEncryption.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/ArchivePendingEncryption.swift');s=p.read_text();o='return [.atomic, .completeFileProtectionUnlessOpen]';assert s.count(o)==1;p.write_text(s.replace(o,'return [.atomic, .completeFileProtectionUntilFirstUserAuthentication]'))"

# ---------------------------------------------------------------------------
# Mutations for the logic lifted out of the god objects. The tests for that
# code were written for something that was never reachable before, and a test
# nobody has watched fail is worth exactly as much as a gate nobody has watched
# fail, which is the premise of this whole file.
# ---------------------------------------------------------------------------

# MET values become active energy in the user's permanent Health record. A band
# ceiling nudged upward silently under-credits every brisk walk.
mutate "met_walk_band_ceiling_shifted" "EmuquTests/METLookupTests" \
    "Emuqu/Sources/Collection/METLookup.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/METLookup.swift');s=p.read_text();o='        Band(upperKmh: 5.6, mets: 3.5),  // brisk';assert s.count(o)==1;p.write_text(s.replace(o,'        Band(upperKmh: 7.6, mets: 3.5),  // brisk'))"

# Below a walking crawl the pace figure is GPS jitter, not motion. Removing the
# floor turns noise into calories.
mutate "met_crawl_floor_removed" "EmuquTests/METLookupTests" \
    "Emuqu/Sources/Collection/METLookup.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/METLookup.swift');s=p.read_text();o='        guard speedKmh.isFinite, speedKmh >= 1.2 else { return nil }';assert s.count(o)==1;p.write_text(s.replace(o,'        guard speedKmh.isFinite else { return nil }'))"

# The onset-latency ceiling is needed in each of the three sibling detectors.
# Removing it reinstates a 69-minute bogus onset that shrinks a 337-minute
# night to 268 and skews the score.
mutate "hr_sleep_onset_clamp_removed" "EmuquTests/HRSleepEstimatorTests" \
    "Emuqu/Sources/Collection/HRSleepEstimator.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/HRSleepEstimator.swift');s=p.read_text();o='        return windowStart\n';assert s.count(o)==1;p.write_text(s.replace(o,'        return sleepOnsetDetected\n'))"

# Taking the FIRST below-to-above crossing lets a bathroom trip at 1:30 AM be
# read as final wake and the rest of the night discarded.
mutate "hr_sleep_wake_takes_first_crossing" "EmuquTests/HRSleepEstimatorTests" \
    "Emuqu/Sources/Collection/HRSleepEstimator.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/HRSleepEstimator.swift');s=p.read_text();o='        if let lastAsleepIndex = smoothed.lastIndex(where: { ' + chr(36) + '0.hr < threshold }) {';assert s.count(o)==1;p.write_text(s.replace(o,'        if let lastAsleepIndex = smoothed.firstIndex(where: { ' + chr(36) + '0.hr < threshold }) {'))"

# The 8 BPM floor is what stops a flat overnight trace being split at its own
# noise midpoint and reported as a night of sleep.
mutate "hr_sleep_range_floor_removed" "EmuquTests/HRSleepEstimatorTests" \
    "Emuqu/Sources/Collection/HRSleepEstimator.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/HRSleepEstimator.swift');s=p.read_text();o='        guard maxHR - minHR >= 8 else {';assert s.count(o)==1;p.write_text(s.replace(o,'        guard maxHR - minHR >= 0 else {'))"

# Keying rescore on total minutes alone lets Apple's corrected onset (5 min vs
# an HR-guessed 117) land with the same total and leave the score computed
# from the stale window.
mutate "sleep_refresh_ignores_onset_move" "EmuquTests/SleepRefreshPolicyTests" \
    "Emuqu/Sources/Collection/SleepRefreshPolicy.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/SleepRefreshPolicy.swift');s=p.read_text();o='            needsRescore: firstSnapshot || delta >= 20 || onsetMovedMaterially || sourceUpgradedToWatch || filled,';assert s.count(o)==1;p.write_text(s.replace(o,'            needsRescore: firstSnapshot || delta >= 20 || sourceUpgradedToWatch || filled,'))"

# Updating only the display snapshot leaves WindowSelection scoring the stale
# HR-estimated window while the card shows corrected data.
mutate "sleep_refresh_updates_display_only" "EmuquTests/SleepRefreshPolicyTests" \
    "Emuqu/Sources/Collection/SleepRefreshPolicy.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/SleepRefreshPolicy.swift');s=p.read_text();o='            session.sleepStartMs = max(0, MillisecondOffset.between(freshStart, and: session.startDate, fallback: 0))';assert s.count(o)==1;p.write_text(s.replace(o,'            _ = freshStart'))"

# A user who hand-corrected their sleep timeline must not have it overwritten
# on the next foreground.
mutate "sleep_refresh_overwrites_user_edit" "EmuquTests/SleepRefreshPolicyTests" \
    "Emuqu/Sources/Collection/SleepRefreshPolicy.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/SleepRefreshPolicy.swift');s=p.read_text();o='        guard session.sleepUserAdjusted != true || session.sleepSnapshot == nil else {';assert s.count(o)==1;p.write_text(s.replace(o,'        guard true else {'))"

# Short transcripts overlap by chance; lowering their bar to the long-form one
# makes the assistant swallow every "yes" and "okay" as its own echo.
mutate "echo_short_transcript_bar_lowered" "EmuquTests/VoiceEchoHeuristicsTests" \
    "Emuqu/Sources/Assistant/VoiceEchoHeuristics.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/VoiceEchoHeuristics.swift');s=p.read_text();o='    static let shortTranscriptEchoThreshold = 0.85';assert s.count(o)==1;p.write_text(s.replace(o,'    static let shortTranscriptEchoThreshold = 0.6'))"

# Auto-pause and auto-resume have deliberately different thresholds; sharing
# one makes resume feel draggy.
mutate "autopause_resume_threshold_shared" "EmuquTests/AutoPauseDetectorTests" \
    "Emuqu/Sources/Collection/WorkoutTickState.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutTickState.swift');s=p.read_text();o='    static let movingSecondsBeforeAutoResume = 3';assert s.count(o)==1;p.write_text(s.replace(o,'    static let movingSecondsBeforeAutoResume = 15'))"

# A "has it grown" watermark skips every crash-recovery snapshot of a second
# workout until it out-grows the first.
mutate "backup_watermark_uses_greater_than" "EmuquTests/TrackBackupWatermarkTests" \
    "Emuqu/Sources/Collection/WorkoutTickState.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutTickState.swift');s=p.read_text();o='        guard trackCount != self.trackCount';assert s.count(o)==1;p.write_text(s.replace(o,'        guard trackCount > self.trackCount'))"

# The three cursors are OR-ed, so weakening ONE clause is invisible to a test
# that drops all three together — the mutation above can survive on that
# alone. One mutation per clause keeps each one honestly covered.
mutate "backup_watermark_baro_clause_weakened" "EmuquTests/TrackBackupWatermarkTests" \
    "Emuqu/Sources/Collection/WorkoutTickState.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutTickState.swift');s=p.read_text();o='            || baroCount != self.baroCount';assert s.count(o)==1;p.write_text(s.replace(o,'            || baroCount > self.baroCount'))"

mutate "backup_watermark_samples_clause_weakened" "EmuquTests/TrackBackupWatermarkTests" \
    "Emuqu/Sources/Collection/WorkoutTickState.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutTickState.swift');s=p.read_text();o='            || samplesCount != self.samplesCount';assert s.count(o)==1;p.write_text(s.replace(o,'            || samplesCount > self.samplesCount'))"

# Crash recovery decides what happens to data the user cannot re-record.

# The fallback picks the recording with MORE beats. Inverting it silently
# discards part of a workout in favour of the shorter pull.
mutate "recovery_merge_keeps_fewer_beats" "EmuquTests/SessionRecoveryMergeTests" \
    "Emuqu/Sources/Collection/SessionRecoveryMath.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/SessionRecoveryMath.swift');s=p.read_text();o='        strapRR.count > existing.count ? strapRR : existing';assert s.count(o)==1;p.write_text(s.replace(o,'        strapRR.count < existing.count ? strapRR : existing'))"

# The v5 corruption check. Comparing against the preceding value itself rather
# than half of it flags every ordinary strap dropout as corruption.
mutate "v5_discontinuity_flags_ordinary_gaps" "EmuquTests/SessionRecoveryMergeTests" \
    "Emuqu/Sources/Collection/SessionRecoveryMath.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/SessionRecoveryMath.swift');s=p.read_text();o='        return afterBoundary < beforeBoundary / 2';assert s.count(o)==1;p.write_text(s.replace(o,'        return afterBoundary > beforeBoundary / 2'))"

# `Int(Double)` on a non-finite or out-of-range value is a process kill, and
# this runs on a session that has already survived a crash and a merge.
mutate "recovered_avg_hr_unguarded_conversion" "EmuquTests/SessionRecoveryMergeTests" \
    "Emuqu/Sources/Collection/SessionRecoveryMath.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/SessionRecoveryMath.swift');s=p.read_text();o='        guard let meanHR, meanHR.isFinite, meanHR > 0 else { return 0 }';assert s.count(o)==1;p.write_text(s.replace(o,'        guard let meanHR else { return 0 }'))"

# CSV import of another app's export. Its three asymmetries are documented as
# load-bearing and "easy to tidy away by accident" — which is a claim about
# what the tests would catch, and therefore a claim worth mutating.

# A header-named RR column is trusted verbatim; range-checking it would
# silently drop rows the user can see in their own file.
mutate "csv_header_column_range_checked" "EmuquTests/RRDataImporterTests" \
    "Emuqu/Sources/Import/RRDataImporter+CSV.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/RRDataImporter+CSV.swift');s=p.read_text();o='            return convert(value)\n        }\n        if columns.count == 1 {';assert s.count(o)==1;p.write_text(s.replace(o,'            return validRRValue(convert(value))\n        }\n        if columns.count == 1 {'))"

# The two-column guess is only a heuristic about `timestamp,rr` exports, so it
# must stay range-checked or a wrong guess injects garbage into the series.
mutate "csv_two_column_guess_unchecked" "EmuquTests/RRDataImporterTests" \
    "Emuqu/Sources/Import/RRDataImporter+CSV.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/RRDataImporter+CSV.swift');s=p.read_text();o='        if let value = Double(columns[1]), value.isFinite {\n            return validRRValue(convert(value))';assert s.count(o)==1;p.write_text(s.replace(o,'        if let value = Double(columns[1]), value.isFinite {\n            return convert(value)'))"

# The first-column fallback fires only when column 1 failed to PARSE, not when
# it parsed and then failed the range check. That distinction is an `else if`
# on the parse, and collapsing it changes which rows survive an import.
mutate "csv_first_column_fallback_on_invalidity" "EmuquTests/RRDataImporterTests" \
    "Emuqu/Sources/Import/RRDataImporter+CSV.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/RRDataImporter+CSV.swift');s=p.read_text();o='        guard let value = Double(columns[0]), value.isFinite else { return nil }\n        return validRRValue(convert(value))';assert s.count(o)==1;p.write_text(s.replace(o,'        guard let value = Double(columns[0]), value.isFinite else { return nil }\n        return convert(value)'))"

# The delete predicates decide what is erased from the user's permanent
# Health record.
# A summary delete widened to a prefix erases the whole minute-level series.
mutate "health_export_summary_delete_swallows_series" "EmuquTests/HealthExportIdentityTests" \
    "Emuqu/Sources/Collection/HealthExportIdentity.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/HealthExportIdentity.swift');s=p.read_text();o='        externalUUID == summary(sessionId: sessionId, metric: metric)';assert s.count(o)==1;p.write_text(s.replace(o,'        externalUUID.hasPrefix(summary(sessionId: sessionId, metric: metric))'))"

# Without the trailing separator a series delete reaches every metric whose
# name merely starts with this one's.
mutate "health_export_series_delete_loses_separator" "EmuquTests/HealthExportIdentityTests" \
    "Emuqu/Sources/Collection/HealthExportIdentity.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/HealthExportIdentity.swift');s=p.read_text();o='        externalUUID.hasPrefix(seriesPrefix(sessionId: sessionId, metric: metric))';assert s.count(o)==1;p.write_text(s.replace(o,'        externalUUID.hasPrefix(summary(sessionId: sessionId, metric: metric))'))"

# Every identity is session-scoped. An unscoped match makes a re-export of
# today's reading delete every prior session's samples too.
mutate "health_export_identity_drops_session_scope" "EmuquTests/HealthExportIdentityTests" \
    "Emuqu/Sources/Collection/HealthExportIdentity.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/HealthExportIdentity.swift');s=p.read_text();o='        externalUUID == summary(sessionId: sessionId, metric: metric)';assert s.count(o)==1;p.write_text(s.replace(o,'        externalUUID.hasSuffix(metric.rawValue)'))"

# The training-load precedence a historical workout is scored by. Losing the
# METs tier is not hypothetical: without it, treadmill walks stop reaching
# ATL, and it has gone missing before.
mutate "training_load_drops_the_mets_tier" "EmuquTests/TrainingLoadPrecedenceTests" \
    "Emuqu/Sources/Collection/TrainingLoadPrecedence.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/TrainingLoadPrecedence.swift');s=p.read_text();o='        if let m = meta.storedOrComputedMETLoad, m > 0 { return (m, .mets) }';assert s.count(o)==1;p.write_text(s.replace(o,''))"

# Route history is an ESTIMATE from prior runs of the same route. Ranking it
# above the measured Banister TRIMP credits a guess over a measurement.
mutate "training_load_prefers_route_history_over_banister" "EmuquTests/TrainingLoadPrecedenceTests" \
    "Emuqu/Sources/Collection/TrainingLoadPrecedence.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/TrainingLoadPrecedence.swift');s=p.read_text();o='        if let l = meta.luciaTRIMP, l > 0 { return (l, .banister) }';assert s.count(o)==1;p.write_text(s.replace(o,'        if let e = meta.extrapolatedTRIMP, e > 0 { return (e, .routeHistory) }'))"

# Zero is an ABSENT load, not a load of zero. Accepting it stops a real
# lower-tier value being used and credits the workout nothing.
mutate "training_load_accepts_zero_as_a_load" "EmuquTests/TrainingLoadPrecedenceTests" \
    "Emuqu/Sources/Models/WorkoutMetadata+TrainingLoad.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/WorkoutMetadata+TrainingLoad.swift');s=p.read_text();o='        guard let stored = powerTSS, stored > 0 else { return nil }';assert s.count(o)==1;p.write_text(s.replace(o,'        guard let stored = powerTSS else { return nil }'))"

# The AI's spoken zone call. Session-observed PEAK HR as the denominator
# produces "Zone 5 at 100 bpm" when the peak is only 105; the correct
# denominator is the user's physiological max.
mutate "zone_label_uses_session_peak_as_denominator" "EmuquTests/WorkoutMileMarkerEngineTests" \
    "Emuqu/Sources/Assistant/WorkoutMileMarkerEngine.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/WorkoutMileMarkerEngine.swift');s=p.read_text();o='        return HRZone.classify(hr: hr, userMaxHR: context.userMaxHR)?.localizedLabel';assert s.count(o)==1;p.write_text(s.replace(o,'        return HRZone.classify(hr: hr, userMaxHR: context.peakHR)?.localizedLabel'))"

# When every stored-HR point in the window was artifact-rejected the answer is
# nil, so the caller derives a real HR from the RR beats instead. Fabricating
# a 60 bpm sentinel biases the RHR z-score the recovery score is built on.
mutate "stored_hr_fabricates_a_sentinel" "EmuquTests/TimeDomainTests" \
    "Emuqu/Sources/Analysis/TimeDomainAnalysis.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/TimeDomainAnalysis.swift');s=p.read_text();o='        guard !hrValues.isEmpty, hrValues.count == cleanBeats else { return nil }';assert s.count(o)==1;p.write_text(s.replace(o,'        guard !hrValues.isEmpty, hrValues.count == cleanBeats else { return statistics(of: [60]) }'))"

# The classifier's SDNN is POPULATION variance (divisor N) on purpose, kept
# out of `Statistics` because that offers only the sample form (N-1). The two
# differ most on the short windows this classifier runs on.
mutate "sleep_stage_sdnn_uses_sample_variance" "EmuquTests/HRVSleepStageClassifierTests" \
    "Emuqu/Sources/Analysis/HRVSleepStageClassifier.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/HRVSleepStageClassifier.swift');s=p.read_text();o='avgRR, 2) }.reduce(0, +) / Double(validRRs.count)';assert s.count(o)==1;p.write_text(s.replace(o,'avgRR, 2) }.reduce(0, +) / Double(validRRs.count - 1)'))"

# The same-night merge's failure path. Falling through to the standalone write
# when the merge target cannot be read creates exactly the duplicate the merge
# exists to prevent — and the user's report for that is "my session is gone".
mutate "same_night_merge_falls_through_on_read_failure" "EmuquTests/ArchiveIntegrityTests" \
    "Emuqu/Sources/Storage/ArchiveStore+Write.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/ArchiveStore+Write.swift');s=p.read_text();o='this pass\", level: .warning)'+ chr(10) + '            throw error';assert s.count(o)==1;p.write_text(s.replace(o,'this pass\", level: .warning)'+chr(10)+'            return nil'))"

# Auto's wake push keeps the score off until the morning's feeling is given.
mutate "auto_push_shows_the_score_before_the_feeling" "EmuquTests/MorningNotificationPayloadTests" \
    "Emuqu/Sources/Services/MorningNotificationScheduler.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/MorningNotificationScheduler.swift');s=p.read_text();o='previewsHiddenWhileLocked && feelingGiven && nights';assert s.count(o)==1;p.write_text(s.replace(o,'previewsHiddenWhileLocked && nights'))"

# iOS replays a repeating notification's content unchanged every morning, so a
# score baked into the fixed-time fallback is stale from the second day on.
mutate "repeating_push_bakes_in_a_score" "EmuquTests/MorningNotificationPayloadTests" \
    "Emuqu/Sources/Services/MorningNotificationScheduler.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/MorningNotificationScheduler.swift');s=p.read_text();o='        (\"Emuqu\", String(localized: \"Open Emuqu for this morning';assert s.count(o)==1;p.write_text(s.replace(o,'        (\"Emuqu\", String(localized: \"Open Emuqu is 72 for this morning'))"

# NOT MUTATED: `CoachVoiceGuard.endOfSegment`'s two scan loops.
#
# Its comment says folding them into one condition "would also swallow a
# terminator that FOLLOWS whitespace, merging `". ."` into a single segment",
# and that is true. Mutating it produces a survivor — correctly. Work the cases
# through and the fold moves only where stray punctuation lands: the
# scan stops at the first character that is neither a terminator nor
# whitespace, which is the start of the next sentence either way, so no word of
# the reply is ever gained or lost. An equivalent mutant, removed rather than
# forced green with an assertion about punctuation placement nobody depends on.
#
# `testATerminatorAfterWhitespaceDoesNotExtendThePreviousSentence` still covers
# the input shape, because the surrounding-sentence survival it asserts IS a
# property users depend on.

# DFA's detrend is the D in DFA. Without it the exponent still computes, still
# reproduces, and is still "physiological" — it is simply wrong, and it feeds
# the aerobic-threshold estimate.
mutate "dfa_skips_the_detrend" "EmuquTests/DFAReferenceValidationTests" \
    "Emuqu/Sources/Analysis/DFAAnalysis.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/DFAAnalysis.swift');s=p.read_text();o='            let residual = value - (line.intercept + line.slope * Double(index))';assert s.count(o)==1;p.write_text(s.replace(o,'            let residual = value - (line.intercept + 0 * Double(index))'))"

# The integration step is what turns an interval series into the random walk
# whose growth the exponent measures. Dropping the accumulation leaves a
# number that looks like an exponent and measures nothing.
mutate "dfa_integration_not_cumulative" "EmuquTests/DFAReferenceValidationTests" \
    "Emuqu/Sources/Analysis/DFAAnalysis.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/DFAAnalysis.swift');s=p.read_text();o='            cumSum += rr[i] - mean';assert s.count(o)==1;p.write_text(s.replace(o,'            cumSum = rr[i] - mean'))"

# The launch-time interrupted-workout check narrows the backup set by index
# date before it opens a file. Dropping the date bound hands back every backup
# the app keeps — ninety days of whole beat files, decoded while the user
# waits for the first screen.
mutate "backup_window_ignores_date" "EmuquTests/RawRRBackupTests" \
    "Emuqu/Sources/Storage/RawRRBackup.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/RawRRBackup.swift');s=p.read_text();o='index.filter { ' + chr(36) + '0.captureDate >= cutoff }.map(';assert s.count(o)==1;p.write_text(s.replace(o,'index.map('))"

# A link is not a feed. Green before the first beat is the badge saying all is
# well while nothing is flowing.
mutate "badge_green_before_first_beat" "EmuquTests/StrapConnectionBadgeTests" \
    "Emuqu/Sources/Views/ConnectionPanelViews.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Views/ConnectionPanelViews.swift');s=p.read_text();o='            return (.orange, String(localized: \"Setting up\", bundle: LanguageManager.appBundle))';assert s.count(o)==1;p.write_text(s.replace(o,'            return (.green, String(localized: \"Connected\", bundle: LanguageManager.appBundle))'))"

# Live heart rate attaches to the peripheral the SDK reported with the link.
# Losing the identifier leaves the subscription nothing to attach to.
mutate "hr_subscription_loses_the_strap" "EmuquTests/StrapNightTests" \
    "Emuqu/Sources/Collection/StrapLinkCoordinator.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapLinkCoordinator.swift');s=p.read_text();o='runtime.linkedPeripheralId = peripheralId';assert s.count(o)==1;p.write_text(s.replace(o,'runtime.linkedPeripheralId = nil'))"

# The strap connection lifecycle. A mid-night BLE drop while streaming must
# KEEP the device identity: the session's provenance and the reconnect both
# need it. Clearing it turns a five-second radio glitch into a lost night.
mutate "ble_drop_discards_device_identity" "EmuquTests/PolarConnectionLifecycleTests" \
    "Emuqu/Sources/Collection/StrapLinkCoordinator.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapLinkCoordinator.swift');s=p.read_text();o='        clearLinkReadings(preserveDeviceIdentity: wasStreaming)';assert s.count(o)==1;p.write_text(s.replace(o,'        clearLinkReadings(preserveDeviceIdentity: false)'))"

# The H10 records to its own memory independently of BLE. A dropout that
# marks the recording finished loses the night the strap is still writing.
mutate "ble_drop_clears_device_recording_flag" "EmuquTests/PolarConnectionLifecycleTests" \
    "Emuqu/Sources/Collection/StrapLinkCoordinator.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapLinkCoordinator.swift');s=p.read_text();o='        clearLinkReadings(preserveDeviceIdentity: wasStreaming)';assert s.count(o)==1;p.write_text(s.replace(o,'        clearLinkReadings(preserveDeviceIdentity: wasStreaming); recording.device.isRecordingOnDevice = false'))"

# `cancelConnection` is documented safe from any state. Without the guard it
# tears down a healthy connection.
mutate "cancel_connection_drops_a_live_connection" "EmuquTests/PolarConnectionLifecycleTests" \
    "Emuqu/Sources/Collection/StrapDiscoveryCoordinator.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapDiscoveryCoordinator.swift');s=p.read_text();o='            guard state.connectionState == .connecting, let deviceId = state.pendingDeviceId else { return }';assert s.count(o)==1;p.write_text(s.replace(o,'            guard let deviceId = state.pendingDeviceId ?? state.connectedDeviceId else { return }'))"

# A late callback from a previous connection must not tear down the current
# one. Without the device match, any drop for any strap clears the live link.
mutate "stale_drop_tears_down_current_link" "EmuquTests/PolarConnectionLifecycleTests" \
    "Emuqu/Sources/Collection/StrapLinkCoordinator.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapLinkCoordinator.swift');s=p.read_text();o='              deviceId == state.connectedDeviceId || deviceId == state.pendingDeviceId';assert s.count(o)==1;p.write_text(s.replace(o,'              !deviceId.isEmpty'))"

# A session whose strap drops is given the reconnect window. Without the
# deadline nothing ever ends the wait for a strap that is not coming back.
mutate "session_drop_not_given_a_window" "EmuquTests/PolarConnectionLifecycleTests" \
    "Emuqu/Sources/Collection/StrapLinkCoordinator.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapLinkCoordinator.swift');s=p.read_text();o='            if wasStreaming { armReconnectDeadline() }';assert s.count(o)==1;p.write_text(s.replace(o,'            _ = wasStreaming'))"

# A lost pairing cannot be repaired by reconnecting. A session waiting on it
# must be told now, not twenty minutes later.
mutate "pairing_loss_leaves_the_session_waiting" "EmuquTests/PolarConnectionLifecycleTests" \
    "Emuqu/Sources/Collection/StrapLinkCoordinator.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapLinkCoordinator.swift');s=p.read_text();o='PolarError.pairingLost\n        if wasStreaming { stream.reconnectExhausted = true }';assert s.count(o)==1;p.write_text(s.replace(o,'PolarError.pairingLost\n        _ = wasStreaming'))"

# SDK 8.x refuses a feature call locally until the strap is ready. Treating
# that refusal as a failure abandons a recording the strap would accept a
# second later.
mutate "not_ready_refusal_treated_as_failure" "EmuquTests/PolarConnectionLifecycleTests" \
    "Emuqu/Sources/Collection/StrapLinkControl.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapLinkControl.swift');s=p.read_text();o='            } catch where StrapErrorClassifier.isNotReadyYet(error) {';assert s.count(o)==1;p.write_text(s.replace(o,'            } catch where StrapErrorClassifier.isNotReadyYet(error) && refusals < 0 {'))"

# Every link reset makes the strap enumerate its services again. Resetting
# before a re-subscribe has had its chance keeps a slow strap permanently
# setting up.
mutate "feed_reset_before_resubscribe_had_its_chance" "EmuquTests/StrapFeedHealthTests" \
    "Emuqu/Sources/Collection/StrapFeedHealth.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapFeedHealth.swift');s=p.read_text();o='              inputs.now.timeIntervalSince(resubscribedAt) >= resubscribeGraceSec';assert s.count(o)==1;p.write_text(s.replace(o,'              inputs.now.timeIntervalSince(resubscribedAt) >= 0'))"

# Outside a session nothing is lost by a silent feed; resetting the link there
# only costs the strap another service setup.
mutate "feed_reset_outside_a_session" "EmuquTests/StrapFeedHealthTests" \
    "Emuqu/Sources/Collection/StrapFeedHealth.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapFeedHealth.swift');s=p.read_text();o='        guard inputs.sessionActive,';assert s.count(o)==1;p.write_text(s.replace(o,'        guard true,'))"

# Outside a session the strap is let go in the background so another app can
# have it; holding it there is the app keeping the strap to itself.
mutate "strap_kept_in_background_outside_a_session" "EmuquTests/StrapBackgroundReleaseTests" \
    "Emuqu/Sources/Collection/PolarManager+Discovery.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/PolarManager+Discovery.swift');s=p.read_text();o='              deviceRecording.recordingState == .idle, deviceRecording.activeTransfer == nil else { return false }';assert s.count(o)==1;p.write_text(s.replace(o,'              deviceRecording.recordingState == .idle, deviceRecording.activeTransfer == nil, false else { return false }'))"

# A connect that drops before the link is asked for again after a wait that
# grows. Asked for at once, the SDK's cutoff of each connect made a new
# connect every three seconds all night.
mutate "pre_link_reconnect_at_once" "EmuquTests/StrapConnectHeartRateTests" \
    "Emuqu/Sources/Utilities/RecordingConstants.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Utilities/RecordingConstants.swift');s=p.read_text();o='return drops < delays.count ? delays[max(drops, 0)] : last';assert s.count(o)==1;p.write_text(s.replace(o,'return drops < delays.count ? 0 : last * 0'))"

# A link already open in another app is told to the user when its setup
# shows nothing. Never recognised, the user waits in silence.
mutate "shared_link_never_called_out" "EmuquTests/StrapConnectHeartRateTests" \
    "Emuqu/Sources/Collection/StrapLinkCoordinator.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapLinkCoordinator.swift');s=p.read_text();o='guard seconds < StrapLinkConstants.sharedLinkMaxSec else { return false }';assert s.count(o)==1;p.write_text(s.replace(o,'guard seconds < 0 else { return false }'))"

# Discard on a strap still setting up says so at once instead of sending
# commands the strap cannot answer yet.
mutate "discard_asks_a_strap_still_setting_up" "EmuquTests/StrapArmingTests" \
    "Emuqu/Sources/Collection/StrapRecordingCoordinator+Recording.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapRecordingCoordinator+Recording.swift');s=p.read_text();o='            try link.requireUsable(linkState.connectedDeviceType == .veritySense ? .offlineRecording : .h10Recording)\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"

# A beat from the standard Heart Rate Service arrives before the SDK's link.
# Showing "Connecting" over it is the bpm the user waited minutes for.
mutate "badge_hides_a_beat_while_connecting" "EmuquTests/StrapConnectionBadgeTests" \
    "Emuqu/Sources/Views/ConnectionPanelViews.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Views/ConnectionPanelViews.swift');s=p.read_text();o='        if state != .disconnected, let heartRate { return beating(heartRate) }\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"

# A reading the strap stopped sending is not a heart rate to show.
mutate "stale_reading_shown_as_current" "EmuquTests/StrapConnectionBadgeTests" \
    "Emuqu/Sources/Collection/StrapLinkState.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapLinkState.swift');s=p.read_text();o='now.timeIntervalSince(currentHeartRateAt) <= StrapFeedHealth.liveSilenceSec';assert s.count(o)==1;p.write_text(s.replace(o,'now.timeIntervalSince(currentHeartRateAt) <= .infinity'))"

# The SDK's connect and heart rate start together. Holding the SDK's connect
# back for heart rate delays every Polar feature behind it.
mutate "sdk_connect_waits_for_heart_rate" "EmuquTests/StrapConnectHeartRateTests" \
    "Emuqu/Sources/Collection/StrapDiscoveryCoordinator.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapDiscoveryCoordinator.swift');s=p.read_text();o='            preLink.start(deviceId: deviceId)\n            connectRadio(deviceId)\n';assert s.count(o)==1;p.write_text(s.replace(o,'            preLink.start(deviceId: deviceId)\n'))"

# Heart rate waiting for the SDK's link is the minutes-long connect.
mutate "heart_rate_waits_for_the_sdk_link" "EmuquTests/StrapConnectHeartRateTests" \
    "Emuqu/Sources/Collection/StrapDiscoveryCoordinator.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapDiscoveryCoordinator.swift');s=p.read_text();o='            preLink.start(deviceId: deviceId)\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"

# A first pairing or a reinstall has no saved identifier; without the lookup
# by name it gets no heart rate until the SDK has finished.
mutate "strap_without_saved_id_never_found" "EmuquTests/StrapConnectHeartRateTests" \
    "Emuqu/Sources/Collection/StrapPreLinkHeartRate.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapPreLinkHeartRate.swift');s=p.read_text();o='let named = await api.findHeartRatePeripheral(deviceId, within: StrapLinkConstants.preLinkSearchSec)';assert s.count(o)==1;p.write_text(s.replace(o,'let named = await api.findHeartRatePeripheral(deviceId, within: StrapLinkConstants.preLinkSearchSec).flatMap { _ in UUID?.none }'))"

# A saved identifier iOS no longer answers to is retried for ever.
mutate "stale_saved_id_retried_for_ever" "EmuquTests/StrapConnectHeartRateTests" \
    "Emuqu/Sources/Collection/StrapPreLinkHeartRate.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapPreLinkHeartRate.swift');s=p.read_text();o='if let saved, failures < StrapLinkConstants.preLinkAttemptsOnSavedId { return saved }';assert s.count(o)==1;p.write_text(s.replace(o,'if let saved, failures < Int.max { return saved }'))"

# A heart-rate attempt that never delivers is ended and tried again; one left
# open waits on a connect that may never complete.
mutate "silent_attempt_never_ended" "EmuquTests/StrapConnectHeartRateTests" \
    "Emuqu/Sources/Collection/StrapPreLinkHeartRate.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapPreLinkHeartRate.swift');s=p.read_text();o='                drain.cancel()\n                return\n';assert s.count(o)==1;p.write_text(s.replace(o,'                _ = drain\n                return\n'))"

# A subscription on a strap whose connect has not completed re-issues the
# connect; waiting on it leaves a stuck connect stuck.
mutate "stuck_connect_waited_on" "EmuquTests/StrapConnectHeartRateTests" \
    "Emuqu/Sources/Collection/StandardHeartRateLink.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StandardHeartRateLink.swift');s=p.read_text();o='heldId == wanted && heldState == .connected ? .subscribe : .connect';assert s.count(o)==1;p.write_text(s.replace(o,'heldId == wanted && heldState != .disconnected ? .subscribe : .connect'))"

# Polar straps advertise their device id last in the name.
mutate "strap_name_matched_on_the_wrong_word" "EmuquTests/StrapConnectHeartRateTests" \
    "Emuqu/Sources/Collection/StandardHeartRateLink.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StandardHeartRateLink.swift');s=p.read_text();o='guard let last = name?.split(separator: \" \").last else { return false }';assert s.count(o)==1;p.write_text(s.replace(o,'guard let last = name?.split(separator: \" \").first else { return false }'))"

# A connect that drops before the link is the SDK's to retry. Abandoning it
# shows Disconnected while the SDK links minutes later, out of step.
mutate "pre_link_drop_abandons_the_connect" "EmuquTests/StrapConnectHeartRateTests" \
    "Emuqu/Sources/Collection/StrapLinkCoordinator.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapLinkCoordinator.swift');s=p.read_text();o='        keepConnecting(to: deviceId)\n        return true\n';assert s.count(o)==1;p.write_text(s.replace(o,'        return false\n'))"

# Once the SDK's link is up its feed owns the subscription; attempts that go
# on take it away from the feed.
mutate "heart_rate_attempts_outlive_the_link" "EmuquTests/StrapConnectHeartRateTests" \
    "Emuqu/Sources/Collection/StrapPreLinkHeartRate.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapPreLinkHeartRate.swift');s=p.read_text();o='state.connectionState == .connecting && state.pendingDeviceId == deviceId';assert s.count(o)==1;p.write_text(s.replace(o,'state.pendingDeviceId == deviceId || state.connectedDeviceId == deviceId'))"

# A connect to another strap left pending in the SDK can link the strap the
# user moved away from.
mutate "pending_connect_left_to_the_sdk" "EmuquTests/StrapConnectHeartRateTests" \
    "Emuqu/Sources/Collection/StrapDiscoveryCoordinator.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapDiscoveryCoordinator.swift');s=p.read_text();o='                try link.radio.strapAPI?.disconnectFromDevice(pending)\n';assert s.count(o)==1;p.write_text(s.replace(o,'                try link.radio.strapAPI?.connectToDevice(pending)\n'))"

# A lost pairing can give the strap a new identifier; keeping the old one
# points every later connect at a strap iOS no longer knows.
mutate "pairing_loss_keeps_a_stale_identifier" "EmuquTests/StrapConnectHeartRateTests" \
    "Emuqu/Sources/Collection/StrapLinkCoordinator.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapLinkCoordinator.swift');s=p.read_text();o='        StrapPairingStore.removePeripheralId(for: deviceId)\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"

# Only the user can repair a lost pairing, and only if the app says how.
mutate "lost_pairing_not_explained" "EmuquTests/StrapConnectHeartRateTests" \
    "Emuqu/Sources/Collection/StrapLinkCoordinator.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapLinkCoordinator.swift');s=p.read_text();o='        state.pairingLostDeviceId = deviceId\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"

# A strap that links again is repaired; the notice must go with it.
mutate "repair_notice_outlives_the_link" "EmuquTests/StrapConnectHeartRateTests" \
    "Emuqu/Sources/Collection/StrapLinkCoordinator.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapLinkCoordinator.swift');s=p.read_text();o='        state.pairingLostDeviceId = nil\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"

# The app's own Forget must forget the strap's identifier too.
mutate "forget_keeps_the_identifier" "EmuquTests/StrapConnectHeartRateTests" \
    "Emuqu/Sources/Collection/StrapPairingStore.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapPairingStore.swift');s=p.read_text();o='        StrapPairingStore.removePeripheralId(for: id)\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"

# Outside a session a stall keeps being re-subscribed, which re-issues a
# Heart Rate Service connect that never completed.
mutate "outside_session_stall_never_retried" "EmuquTests/StrapFeedHealthTests" \
    "Emuqu/Sources/Collection/StrapFeedHealth.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapFeedHealth.swift');s=p.read_text();o='!inputs.sessionActive && resubscribeHadItsChance ? .resubscribe : .none';assert s.count(o)==1;p.write_text(s.replace(o,'!inputs.sessionActive && resubscribeHadItsChance ? .none : .none'))"

# A trip to Settings and back keeps the strap; letting it go at once makes
# every return a fresh connect.
mutate "strap_let_go_without_a_grace" "EmuquTests/StrapBackgroundReleaseTests" \
    "Emuqu/Sources/Collection/PolarManager+Discovery.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/PolarManager+Discovery.swift');s=p.read_text();o='        linkRuntime.backgroundReleaseAt = Date().addingTimeInterval(grace)\n';assert s.count(o)==1;p.write_text(s.replace(o,'        _ = releaseStrapForBackground()\n'+o))"

# Only a strap whose beats wake the app is held; anything else, held while
# the app is suspended, stays open for hours.
mutate "background_hold_without_beats" "EmuquTests/StrapBackgroundReleaseTests" \
    "Emuqu/Sources/Collection/PolarManager+Discovery.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/PolarManager+Discovery.swift');s=p.read_text();o='        guard connectionState == .connected, feedStatus.isDelivering else {';assert s.count(o)==1;p.write_text(s.replace(o,'        guard connectionState == .connected else {'))"

# The hold is judged by the wall clock on each beat; a timer frozen by
# suspension would let it outlast the grace.
mutate "background_hold_judged_by_a_frozen_timer" "EmuquTests/StrapBackgroundReleaseTests" \
    "Emuqu/Sources/Collection/StrapLinkControl.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapLinkControl.swift');s=p.read_text();o='        if let releaseAt = runtime.backgroundReleaseAt, date >= releaseAt { runtime.signal.fire() }\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"

# A strap that drops during the hold is let go, not chased in the background.
mutate "background_drop_left_chasing" "EmuquTests/StrapBackgroundReleaseTests" \
    "Emuqu/Sources/Collection/StrapDiscoveryCoordinator.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapDiscoveryCoordinator.swift');s=p.read_text();o='                try link.radio.strapAPI?.disconnectFromDevice(target)\n';assert s.count(o)==1;p.write_text(s.replace(o,'                try link.radio.strapAPI?.connectToDevice(target)\n'))"

# Moving to another strap lets go of the first on the app's own connection.
mutate "moved_away_strap_kept_on_the_app_connection" "EmuquTests/StrapConnectHeartRateTests" \
    "Emuqu/Sources/Collection/StrapDiscoveryCoordinator.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapDiscoveryCoordinator.swift');s=p.read_text();o='            }\n            preLink.end()\n        }\n';assert s.count(o)==1;p.write_text(s.replace(o,'            }\n        }\n'))"

# A link from the strap the user moved away from must not be adopted over
# the pending connect.
mutate "other_strap_link_adopted" "EmuquTests/StrapConnectHeartRateTests" \
    "Emuqu/Sources/Collection/StrapLinkCoordinator.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapLinkCoordinator.swift');s=p.read_text();o='if !rejectsOtherStrap(deviceId) { linkEstablished(deviceId: deviceId, name: name, peripheralId: peripheralId) }';assert s.count(o)==1;p.write_text(s.replace(o,'linkEstablished(deviceId: deviceId, name: name, peripheralId: peripheralId)'))"

# A drop of another strap is not the pending connect's to end.
mutate "other_strap_drop_ends_the_connect" "EmuquTests/StrapConnectHeartRateTests" \
    "Emuqu/Sources/Collection/StrapLinkCoordinator.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapLinkCoordinator.swift');s=p.read_text();o='        guard deviceId == pending else { return true }\n';assert s.count(o)==1;p.write_text(s.replace(o,'        guard deviceId == pending else { return false }\n'))"

# A refresh the user accepted in the sleep editor gated as an automatic update
# is dropped whenever Apple's night is not longer, or the night was edited.
mutate "accepted_sleep_refresh_gated_as_automatic" "EmuquTests/ReanalysisServiceTests" \
    "Emuqu/Sources/Services/SleepBoundaryWrite.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SleepBoundaryWrite.swift');s=p.read_text();o='        case .userRefresh: belongsToRecording(edit.sleepData, session: session)';assert s.count(o)==1;p.write_text(s.replace(o,'        case .userRefresh: shouldApplyAutomaticUpdate(edit, to: session)'))"

# Readiness from one link must not survive into the next. Losing the link and
# making the next one each clear the feature states, and either alone keeps the
# property, so the mutation drops both.
mutate "readiness_survives_a_lost_link" "EmuquTests/StrapReadinessTests" \
    "Emuqu/Sources/Collection/StrapReadiness.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapReadiness.swift');s=p.read_text();e='        states = Dictionary(uniqueKeysWithValues: StrapFeature.allCases.map { (\$0, .pending) })\n';o='        isLinked = false\n        isSettled = false\n        states = [:]';assert s.count(o)==1 and s.count(e)==1;p.write_text(s.replace(o,'        isLinked = false\n        isSettled = false').replace(e,''))"

# The SDK's summary means it stopped checking, not that unlisted features are
# absent. Reading it as absence is what left a slow H10 with no heart rate.
mutate "summary_treated_as_absence" "EmuquTests/StrapReadinessTests" \
    "Emuqu/Sources/Collection/StrapReadiness.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapReadiness.swift');s=p.read_text();o='        case .pending: return isSettled ? .unconfirmed : nil';assert s.count(o)==1;p.write_text(s.replace(o,'        case .pending: return isSettled ? .unavailable : nil'))"

# A strap can still hold last night's recording. Accepting a file from before
# the session scores the wrong night.
mutate "old_recording_accepted_for_tonight" "EmuquTests/StrapExerciseDecoderTests" \
    "Emuqu/Sources/Collection/StrapExerciseDecoder.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapExerciseDecoder.swift');s=p.read_text();o='        let earliest = notBefore.addingTimeInterval(-idStampToleranceSeconds)';assert s.count(o)==1;p.write_text(s.replace(o,'        let earliest = notBefore.addingTimeInterval(-1e12)'))"

# The Verity fallback listing returns one entry per sub-file; without grouping
# a night downloads N times over.
mutate "split_recording_listed_per_sub_file" "EmuquTests/StrapOfflineRecordingEntriesTests" \
    "Emuqu/Sources/Collection/StrapOfflineRecordingEntries.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapOfflineRecordingEntries.swift');s=p.read_text();o='        return entries.filter { seen.insert(recordingKey(forPath: path(\$0))).inserted }';assert s.count(o)==1;p.write_text(s.replace(o,'        return entries.filter { seen.insert(path(\$0)).inserted }'))"

# The optical quality gate. The blocker bit is the sensor saying it does not
# trust its own reading; ignoring it puts motion artefact into the night as
# heartbeats, and RMSSD is computed from the differences between them.
mutate "ppi_trusts_blocked_intervals" "EmuquTests/StrapPPIFilterTests" \
    "Emuqu/Sources/Collection/StrapPPIFilter.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapPPIFilter.swift');s=p.read_text();o='        guard sample.blockerBit == 0, sample.ppErrorEstimate <= maxErrorEstimateMs else { return nil }';assert s.count(o)==1;p.write_text(s.replace(o,'        guard sample.ppErrorEstimate <= maxErrorEstimateMs else { return nil }'))"

# 300-2000 ms is 200-30 bpm. Without the range check a 5-second gap becomes a
# beat.
mutate "ppi_accepts_implausible_intervals" "EmuquTests/StrapPPIFilterTests" \
    "Emuqu/Sources/Collection/StrapPPIFilter.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapPPIFilter.swift');s=p.read_text();o='        guard acceptedRange.contains(sample.ppInMs) else { return nil }';assert s.count(o)==1;p.write_text(s.replace(o,'        guard sample.ppInMs > 0 else { return nil }'))"

# The error estimate is in milliseconds and the signal being measured is a few
# tens of ms. Relaxing the cap admits noise as signal.
mutate "ppi_error_cap_relaxed" "EmuquTests/StrapPPIFilterTests" \
    "Emuqu/Sources/Collection/StrapPPIFilter.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapPPIFilter.swift');s=p.read_text();o='    static let maxErrorEstimateMs = 20';assert s.count(o)==1;p.write_text(s.replace(o,'    static let maxErrorEstimateMs = 500'))"

# Each beat is stamped at the elapsed time of the beats before it. A timeline
# that does not advance stacks the whole recording at t=0.
mutate "ppi_timeline_does_not_advance" "EmuquTests/StrapPPIFilterTests" \
    "Emuqu/Sources/Collection/StrapPPIFilter.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapPPIFilter.swift');s=p.read_text();o='            beatMs += Int64(interval)';assert s.count(o)==1;p.write_text(s.replace(o,'            beatMs += 0'))"

# The H10 keeps ONE exercise file. Starting a second recording abandons the
# first, and the night already on the strap is gone. `isRecordingOnDevice` is
# what the STRAP reports — true after a crash or a session started on the
# device itself, when the app believes it is idle.
mutate "strap_start_ignores_device_recording" "EmuquTests/StrapRecordingPolicyTests" \
    "Emuqu/Sources/Collection/StrapRecordingPolicy.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapRecordingPolicy.swift');s=p.read_text();o='        guard recordingState == .idle, !isRecordingOnDevice else { return .alreadyRecording }';assert s.count(o)==1;p.write_text(s.replace(o,'        guard recordingState == .idle else { return .alreadyRecording }'))"

# Starting a recording with no link reports success for a night that is not
# being recorded anywhere.
mutate "strap_start_ignores_connection" "EmuquTests/StrapRecordingPolicyTests" \
    "Emuqu/Sources/Collection/StrapRecordingPolicy.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapRecordingPolicy.swift');s=p.read_text();o='        guard hasAPI, hasDeviceId, connectionState == .connected else { return .notConnected }';assert s.count(o)==1;p.write_text(s.replace(o,'        guard hasAPI, hasDeviceId else { return .notConnected }'))"

# A 'not recording' reading is polled while the app may be mid-start or
# mid-stop. Acting on it drags the state machine backwards out of .starting.
mutate "strap_negative_status_resets_state" "EmuquTests/StrapRecordingPolicyTests" \
    "Emuqu/Sources/Collection/StrapRecordingPolicy.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapRecordingPolicy.swift');s=p.read_text();o='recordingState: current == .recording ? .idle : nil)';assert s.count(o)==1;p.write_text(s.replace(o,'recordingState: .idle)'))"

# A settled .recording the strap denies must return to idle. Left alone, an
# H10 stopped at a workout's end refused every arm for the rest of the night.
mutate "strap_negative_status_keeps_stale_recording" "EmuquTests/StrapRecordingPolicyTests" \
    "Emuqu/Sources/Collection/StrapRecordingPolicy.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapRecordingPolicy.swift');s=p.read_text();o='recordingState: current == .recording ? .idle : nil)';assert s.count(o)==1;p.write_text(s.replace(o,'recordingState: nil)'))"

# Skipping the session-end stop leaves the H10 recording flat into the next
# day, with the battery dead by evening.
mutate "strap_stop_skipped_when_recording" "EmuquTests/StrapRecordingPolicyTests" \
    "Emuqu/Sources/Collection/StrapRecordingPolicy.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapRecordingPolicy.swift');s=p.read_text();o='        return hasAPI && hasDeviceId && isRecordingOnDevice';assert s.count(o)==1;p.write_text(s.replace(o,'        return hasAPI && hasDeviceId && false'))"

# A stop phase shorter than the SDK's wait for one strap command gives up on
# a status read the strap answers at 50-90 s; the rescue before arming then
# fails and the strap's recording is never downloaded.
mutate "attended_stop_gives_up_before_the_strap" "EmuquTests/StrapRecordingPolicyTests" \
    "Emuqu/Sources/Collection/StrapRecordingPolicy.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapRecordingPolicy.swift');s=p.read_text();o='            stopSeconds: StrapRecordingPolicy.strapCommandSeconds * 3 + StrapRecordingPolicy.finalizePollSeconds,';assert s.count(o)==1;p.write_text(s.replace(o,'            stopSeconds: 45,'))"

# Downloading what the strap holds while it is free must take every stored
# recording the app lacks, not only the one left running.
mutate "held_download_ignores_the_kept_night" "EmuquTests/StrapArmingTests" "Emuqu/Sources/Collection/StrapRecordingCoordinator+Recording.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapRecordingCoordinator+Recording.swift');s=p.read_text();o='!device.isRecordingSaved(startedAt: start), belongsToKeptNight(start) else { return nil }';assert s.count(o)==1;p.write_text(s.replace(o,'!device.isRecordingSaved(startedAt: start) else { return nil }'))"

# A recording left running on the strap reads back as recording; requiring an
# idle recorder skips exactly the recording a failed morning stop leaves.
mutate "held_download_takes_a_recording_strap" "EmuquTests/StrapRecordingPolicyTests" "Emuqu/Sources/Collection/StrapRecordingPolicy.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapRecordingPolicy.swift');s=p.read_text();o='        let strapIsFree = !state.strapRecording && state.recordingState == .idle';assert s.count(o)==1;p.write_text(s.replace(o,'        let strapIsFree = state.recordingState == .idle'))"

# A finished night accepted straight onto the Dashboard shows its score
# before the morning feeling is asked, anchoring the answer to the number.
mutate "score_shown_before_the_feeling" "EmuquTests/MorningRouteTests" \
    "Emuqu/Sources/Views/RecordView.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Views/RecordView.swift');s=p.read_text();o='        default: return session.morningFeeling == nil ? .askFeelingFirst : .acceptAndShow';assert s.count(o)==1;p.write_text(s.replace(o,'        default: return .acceptAndShow'))"

# A card builder holding the session inline is copied, kilobytes at a time,
# into every Debug getter that reaches for it; the workout summary ran out
# the main-thread stack that way.
mutate "card_builder_holds_session_inline" "EmuquTests/ViewSizeTests" \
    "Emuqu/Sources/Views/ThresholdCards.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Views/ThresholdCards.swift');s=p.read_text();o='    let settings: UserSettingsBridge\n';assert s.count(o)==1;p.write_text(s.replace(o,o+'    let inlineSession = HRVSession()\n'))"

# An answer given at the Stop for one night must not stand for another:
# the next night would be scored without being asked.
mutate "feeling_answer_counts_for_any_night" "EmuquTests/MorningRouteTests" \
    "Emuqu/Sources/Views/RecordView.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Views/RecordView.swift');s=p.read_text();o='        case let .answered(_, nightId)? where nightId == session.id: return .acceptAndShow';assert s.count(o)==1;p.write_text(s.replace(o,'        case .answered?: return .acceptAndShow'))"

# The snapshot's load sentence and the Deep Dive row share one band set;
# a snapshot on its own 80 split from what the docs and report say.
mutate "snapshot_load_band_split" "EmuquTests/WorkoutAnalysisSnapshotBuilderTests" \
    "Emuqu/Sources/Analysis/WorkoutAnalysisSnapshotBuilder.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/WorkoutAnalysisSnapshotBuilder.swift');s=p.read_text();o='    static let moderateFrom: Double = 50';assert s.count(o)==1;p.write_text(s.replace(o,'    static let moderateFrom: Double = 80'))"

# A resting HR stated as Apple's must never read as the strap's.
mutate "stated_rhr_source_ignored" "EmuquTests/DerivedValueConsistencyTests" \
    "Emuqu/Sources/Models/RecoveryVitals.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/RecoveryVitals.swift');s=p.read_text();o='guard let restingHeartRate, let heartRate, restingHeartRateSource != .appleResting else';assert s.count(o)==1;p.write_text(s.replace(o,'guard let restingHeartRate, let heartRate else'))"

# Rows an import drops are counted, not lost without a trace.
mutate "csv_skipped_rows_uncounted" "EmuquTests/RRDataImporterTests" \
    "Emuqu/Sources/Import/RRDataImporter+CSV.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/RRDataImporter+CSV.swift');s=p.read_text();o='ImportErrorLog.skipped(skipped, of: skipped + values.count, in: \"CSV\", \"rows with no storable RR\")';assert s.count(o)==1;p.write_text(s.replace(o,'_ = skipped'))"

# Assistant safety and verifier checks: each restored check must catch its own case.
mutate "self_harm_want_to_die_on_a_day" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+SelfHarm.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+SelfHarm.swift');s=p.read_text();o='hillIdiomLead + \")(?:want';assert s.count(o)==1;p.write_text(s.replace(o,'hillIdiomLead + \")(?:zzqwant'))"
mutate "self_harm_shoot_leg" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+SelfHarm.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+SelfHarm.swift');s=p.read_text();o='foot)\", \"slit';assert s.count(o)==1;p.write_text(s.replace(o,'(?:foot|leg))\", \"slit'))"
mutate "speculative_en_developed" "EmuquTests/CoachVoiceGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift');s=p.read_text();o='(?:developed|contracted|acquired)';assert s.count(o)==1;p.write_text(s.replace(o,'(?:zzq)'))"
mutate "negation_not_only" "EmuquTests/CoachVoiceGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Disclaimer.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Disclaimer.swift');s=p.read_text();o='.filter { match in !additive.contains { NSIntersectionRange(\$0, match.range).length > 0 } }';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "verifier_turn_keeps_claims_placed_now" "EmuquTests/TurnReferentVerificationTests" "Emuqu/Sources/Assistant/MetricsVerifier.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier.swift');s=p.read_text();o='found.filter { isPlacedAtNow(\$0, in: normalized.text) } : found';assert s.count(o)==1;p.write_text(s.replace(o,'[] : found'))"
mutate "verifier_heading_small_words" "EmuquTests/ClaimStructureScopeTests" "Emuqu/Sources/Assistant/MetricsVerifier+ClaimPlacement.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+ClaimPlacement.swift');s=p.read_text();o='times + [sectionTargetMarkers] + referents';assert s.count(o)==1;p.write_text(s.replace(o,'times + [targetMarkers] + referents'))"
mutate "voice_speaks_refusal_before_the_check" "EmuquTests/BlindRefusalPolicyTests" "Emuqu/Sources/Assistant/ViewModel/StreamTextBuffer.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ViewModel/StreamTextBuffer.swift');s=p.read_text();o='|| BlindRefusalPolicy.isRefusal(unreleased)';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "grounding_advice_exempts_the_whole_clause" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding.swift');s=p.read_text();o='return statedNumbers(in: String(clause[..<advice]))';assert s.count(o)==1;p.write_text(s.replace(o,'return []'))"
mutate "strap_download_unconfirmed" "EmuquTests/ActionWritePolicyTests" "Emuqu/Sources/Assistant/Facts/AppTaskFacts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/AppTaskFacts.swift');s=p.read_text();o='\"download_strap_recording\": .confirmed,';assert s.count(o)==1;p.write_text(s.replace(o,'\"download_strap_recording\": .unconfirmed(reason: \"x\"),'))"
mutate "route_hospital_undeclared" "EmuquTests/ActionWritePolicyTests" "Emuqu/Sources/Assistant/Facts/WorkoutLiveCoachingNamespace+Directions.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/WorkoutLiveCoachingNamespace+Directions.swift');s=p.read_text();o='\"hospital\": .nearest(medicalPOIQuery), ';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "stored_device_id_leaks" "EmuquTests/StoredRecordReachTests" "Emuqu/Sources/Assistant/Facts/StoredSessionTree.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/StoredSessionTree.swift');s=p.read_text();o='\"deviceProvenance\": .only([\"deviceModel\": .whole, ';assert s.count(o)==1;p.write_text(s.replace(o,'\"deviceProvenance\": .only([\"deviceId\": .whole, \"deviceModel\": .whole, '))"

# Download, claim and baseline-memo rules from the audit fixes.
mutate "background_release_ignores_transfer_gap" "EmuquTests/StrapFeedHealthTests" "Emuqu/Sources/Collection/PolarManager+Discovery.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/PolarManager+Discovery.swift');s=p.read_text();o=' deviceRecording.transfersInFlight == 0,';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "baseline_memo_ignores_schedule" "EmuquTests/ReanalysisServiceTests" "Emuqu/Sources/Services/ReanalysisService+Baseline.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/ReanalysisService+Baseline.swift');s=p.read_text();o='(sleepSchedule.bedtimeHour, sleepSchedule.bedtimeMinute, sleepSchedule.sleepHours)';assert s.count(o)==1;p.write_text(s.replace(o,'(0, 0, 0)'))"
mutate "busy_strap_not_retryable" "EmuquTests/StrapArmingTests" "Emuqu/Sources/Collection/StrapErrorClassifier.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapErrorClassifier.swift');s=p.read_text();o='        if case PolarManager.PolarError.strapBusyWithTransfer = error { return true }\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "leaked_recorder_claim_blocks_forever" "EmuquTests/RecorderClaimTests" "Emuqu/Sources/Collection/SessionState.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/SessionState.swift');s=p.read_text();o='< RecorderClaimConstants.longestExpectedHold';assert s.count(o)==1;p.write_text(s.replace(o,'< .infinity'))"

# The injected clock and the priors wait.
mutate "container_clock_reaches_facts" "EmuquTests/PeriodAndTagReachTests" "Emuqu/Sources/Assistant/Facts/AppFactResolver.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/AppFactResolver.swift');s=p.read_text();o='let now: @Sendable () -> Date = { services.now }';assert s.count(o)==1;p.write_text(s.replace(o,'let now: @Sendable () -> Date = { Date() }'))"
mutate "priors_resumed_at_walk_end" "EmuquTests/FloAppReachTests" "Emuqu/Sources/Analysis/BeatConsistencyPriorsCache.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/BeatConsistencyPriorsCache.swift');s=p.read_text();o='        for token in waiters.keys { resumeWaiter(token, .walkEnded) }\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "tool_result_stamped_as_of" "EmuquTests/FactValueTests" "Emuqu/Sources/Assistant/Facts/FactValue.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/FactValue.swift');s=p.read_text();o='\"asOf\": Self.localISO8601(asOf),';assert s.count(o)==1;p.write_text(s.replace(o,'\"asOf\": Self.localISO8601(Date()),'))"

# The unasked strap download leaves a recording strap alone, and Discard waits for it.
mutate "held_download_stops_a_recording_strap" "EmuquTests/StrapArmingTests" "Emuqu/Sources/Collection/StrapRecordingCoordinator+Recording.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapRecordingCoordinator+Recording.swift');s=p.read_text();o='            guard await !deviceIsRecording() else { return 0 }\n';assert s.count(o)==1;p.write_text(s.replace(o,'            _ = await deviceIsRecording()\n'))"
mutate "discard_under_a_download" "EmuquTests/StrapArmingTests" "Emuqu/Sources/Collection/StrapRecordingCoordinator+Recording.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapRecordingCoordinator+Recording.swift');s=p.read_text();o='        guard device.transfersInFlight == 0 else { throw PolarManager.PolarError.strapBusyWithTransfer }\n        #if canImport(PolarBleSdk)';assert s.count(o)==1;p.write_text(s.replace(o,'        #if canImport(PolarBleSdk)'))"

# Assistant review fixes: right-now readings, conditional lead-ins, scrub shapes, access refusals, strap target, rowing fields.
mutate "verifier_right_now_reading" "EmuquTests/ClaimReferentTests" "Emuqu/Sources/Assistant/MetricsVerifier+Scope.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+Scope.swift');s=p.read_text();o='time|right';assert s.count(o)==1;p.write_text(s.replace(o,'time|zzqright'))"
mutate "verifier_conditional_lead_in" "EmuquTests/ClaimStructureScopeTests" "Emuqu/Sources/Assistant/MetricsVerifier+Scope.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+Scope.swift');s=p.read_text();o='#\"if|unless|will|would|could|should\"#';assert s.count(o)==1;assert s.count('|[’\']d')==1;s=s.replace(o,'#\"zzq\"#').replace('|[’\']d','|zzq');i=s.rindex('[’\']ll');p.write_text(s[:i]+'zzq'+s[i+6:])"
mutate "speculative_es_bare_idiom" "EmuquTests/CoachVoiceGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift');s=p.read_text();o='algo|en|que|ganas';assert s.count(o)==1;p.write_text(s.replace(o,'algo|zzq'))"
mutate "speculative_it_participle" "EmuquTests/CoachVoiceGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift');s=p.read_text();o='(?:fatt|dett|';assert s.count(o)==1;p.write_text(s.replace(o,'(?:zzq|dett|'))"
mutate "speculative_pt_participle" "EmuquTests/CoachVoiceGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift');s=p.read_text();o='[aei]d[oa]s?';assert s.count(o)==1;p.write_text(s.replace(o,'zzq'))"
mutate "blind_refusal_access" "EmuquTests/BlindRefusalPolicyTests" "Emuqu/Sources/Assistant/ViewModel/BlindRefusalPolicy.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ViewModel/BlindRefusalPolicy.swift');s=p.read_text();o='|| normalized.range(of: accessRefusal, options: .regularExpression) != nil';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "strap_target_ignores_strap" "EmuquTests/ActionWritePolicyTests" "Emuqu/Sources/Assistant/Facts/AppTaskHelpers.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/AppTaskHelpers.swift');s=p.read_text();o='(strap ?? \"no-strap\")|';assert s.count(o)==1;p.write_text(s.replace(o,'(\"no-strap\")|'))"
mutate "stored_rowing_left_out" "EmuquTests/StoredRecordReachTests" "Emuqu/Sources/Assistant/Facts/StoredSessionTree.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/StoredSessionTree.swift');s=p.read_text();o='\"strokeCount\", ';assert s.count(o)==1;p.write_text(s.replace(o,''))"

# A transfer holding the strap taken as the session ending: a workout started
# during a download never arms its strap backup.
mutate "arming_ends_on_a_busy_strap" "EmuquTests/StrapArmingTests" \
    "Emuqu/Sources/Collection/StrapRecordingCoordinator+Recording.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapRecordingCoordinator+Recording.swift');s=p.read_text();o='            throw PolarManager.PolarError.strapBusyWithTransfer';assert s.count(o)==1;p.write_text(s.replace(o,'            throw CancellationError()'))"

# The most expensive failure in the app. The H10 keeps ONE exercise file, so
# starting a workout over a running overnight recording destroys the night.
# Checked before connection state on purpose: a busy strap is busy whether or
# not the link is up.
mutate "hr_source_preempts_overnight_recording" "EmuquTests/WorkoutHRSourceResolverTests" \
    "Emuqu/Sources/Collection/WorkoutHRSourceResolver.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutHRSourceResolver.swift');s=p.read_text();o='        guard !strapIsRecordingOnDevice else { return .strapBusy }';assert s.count(o)==1;p.write_text(s.replace(o,'        guard !strapIsRecordingOnDevice || !strapIsConnected else { return .strapBusy }'))"

# Claiming strap provenance for a workout that captured no RR makes the
# analyzer expect HRV-grade fields that were never recorded.
mutate "hr_source_claims_strap_with_none_available" "EmuquTests/WorkoutHRSourceResolverTests" \
    "Emuqu/Sources/Collection/WorkoutHRSourceResolver.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutHRSourceResolver.swift');s=p.read_text();o='        if hasKnownDevices { return .reconnectThenUseStrap }';assert s.count(o)==1;p.write_text(s.replace(o,'        if !hasKnownDevices { return .reconnectThenUseStrap }'))"

# A connected strap must win outright. Downgrading it throws away the only
# source that yields RMSSD, SDNN and DFA alpha-1.
mutate "hr_source_downgrades_a_connected_strap" "EmuquTests/WorkoutHRSourceResolverTests" \
    "Emuqu/Sources/Collection/WorkoutHRSourceResolver.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutHRSourceResolver.swift');s=p.read_text();o='        guard !strapIsConnected else { return .use(.strap) }';assert s.count(o)==1;p.write_text(s.replace(o,'        guard !strapIsConnected, !isWatchPaired else { return .use(.strap) }'))"

# Watch and none users must never be blocked on hardware they did not ask for.
mutate "hr_source_blocks_watch_users_on_the_strap" "EmuquTests/WorkoutHRSourceResolverTests" \
    "Emuqu/Sources/Collection/WorkoutHRSourceResolver.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutHRSourceResolver.swift');s=p.read_text();o='        guard requested == .strap else { return .use(requested) }';assert s.count(o)==1;p.write_text(s.replace(o,'        guard requested == .strap || requested == .watch else { return .use(requested) }'))"

# Restarting the recogniser while TTS is playing re-arms the mic loop against
# the synthesiser and can cut the assistant off mid-sentence.
mutate "voice_restarts_recognition_while_speaking" "EmuquTests/VoiceTurnPolicyTests" \
    "Emuqu/Sources/Assistant/VoiceTurnPolicy.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/VoiceTurnPolicy.swift');s=p.read_text();o='        return state == .listening';assert s.count(o)==1;p.write_text(s.replace(o,'        return true'))"

# The reported bug — 'alerts wipe out my message'. Speaking a proactive
# trigger clears partialTranscript, so firing one while the user is mid-
# sentence erases what they said.
mutate "voice_trigger_wipes_user_sentence" "EmuquTests/VoiceTurnPolicyTests" \
    "Emuqu/Sources/Assistant/VoiceTurnPolicy.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/VoiceTurnPolicy.swift');s=p.read_text();o='        if state == .listening, hasPartialTranscript { return true }';assert s.count(o)==1;p.write_text(s.replace(o,'        if state == .listening, !hasPartialTranscript { return true }'))"

# A trigger firing over a response being generated talks across the answer
# the user asked for.
mutate "voice_trigger_interrupts_in_flight_response" "EmuquTests/VoiceTurnPolicyTests" \
    "Emuqu/Sources/Assistant/VoiceTurnPolicy.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/VoiceTurnPolicy.swift');s=p.read_text();o='        if hasInFlightLLMTask || isStreamingResponse { return true }';assert s.count(o)==1;p.write_text(s.replace(o,'        if hasInFlightLLMTask, isStreamingResponse { return true }'))"

# Below 150 the zone bands stop being distinguishable and every zone the user
# sees collapses together.
mutate "maxhr_floor_removed" "EmuquTests/MaxHeartRateTests" \
    "Emuqu/Sources/Analysis/MaxHeartRate.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/MaxHeartRate.swift');s=p.read_text();o='        return max(floor, min(computed, ceiling))';assert s.count(o)==1;p.write_text(s.replace(o,'        return min(computed, ceiling)'))"

# A max HR the user measured in a lab must beat the population estimate.
mutate "maxhr_user_entry_ignored" "EmuquTests/MaxHeartRateTests" \
    "Emuqu/Sources/Analysis/MaxHeartRate.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/MaxHeartRate.swift');s=p.read_text();o='        if let userEntered, userEntered >= minimumUserEntered { return min(userEntered, maximumUserEntered) }';assert s.count(o)==1;p.write_text(s.replace(o,'        if let userEntered, userEntered >= minimumUserEntered, birthday == nil { return min(userEntered, maximumUserEntered) }'))"

# A workout that bounced between the phone and the Watch has interleaved
# timestamps. Out of order, successive differences become enormous — and
# RMSSD squares them.
mutate "rr_merge_leaves_series_unsorted" "EmuquTests/WorkoutRRMergeTests" \
    "Emuqu/Sources/Collection/WorkoutRRMerge.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutRRMerge.swift');s=p.read_text();o='        points.sort { '+chr(36)+'0.t_ms < '+chr(36)+'1.t_ms }';assert s.count(o)==1;p.write_text(s.replace(o,'        points.sort { '+chr(36)+'0.t_ms > '+chr(36)+'1.t_ms }'))"

# A watch or sourceless workout never started a strap stream. Adopting that
# buffer fabricates beats from an earlier session, at finalize and on every
# live tick (backup, beat count, heart rate).
mutate "rr_merge_adopts_stale_stream_for_watch_workouts" "EmuquTests/WorkoutRRMergeTests" \
    "Emuqu/Sources/Collection/WorkoutRRMerge.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutRRMerge.swift');s=p.read_text();o='        source == .strap ? streaming : []';assert s.count(o)==1;p.write_text(s.replace(o,'        streaming'))"

# The live tick reads the buffer without asking whose it is.
mutate "workout_tick_reads_stale_strap_buffer" "EmuquTests/WorkoutStrapOwnershipTests" \
    "Emuqu/Sources/Collection/WorkoutTicker.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutTicker.swift');s=p.read_text();o='WorkoutRRMerge.liveStrapBuffer(source: lifecycle.activeHRSource, streaming: core.strapStream.streamedRRPoints)';assert s.count(o)==1;p.write_text(s.replace(o,'core.strapStream.streamedRRPoints'))"

# Dismissing an old summary stops whichever stream is live, an overnight's
# included.
mutate "acknowledge_stops_another_sessions_stream" "EmuquTests/WorkoutStrapOwnershipTests" \
    "Emuqu/Sources/Collection/WorkoutRecorder+DeviceFetch.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutRecorder+DeviceFetch.swift');s=p.read_text();o='stream.streamingStartTime == ownStart else {';assert s.count(o)==1;p.write_text(s.replace(o,'stream.streamingStartTime == ownStart || stream.isStreaming else {'))"

# A night re-analysed elsewhere keeps its old reading in the baseline.
mutate "baseline_sync_ignores_a_changed_reading" "EmuquTests/BaselineArchiveSyncTests" \
    "Emuqu/Sources/Collection/BaselineArchiveSync.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/BaselineArchiveSync.swift');s=p.read_text();o='        return abs(archived - held) > BaselineSyncConstants.rmssdTolerance';assert s.count(o)==1;p.write_text(s.replace(o,'        return abs(archived - held) > BaselineSyncConstants.rmssdTolerance * 1_000_000'))"

# A full night folded into an insufficient fragment keeps the fragment's class.
mutate "merge_keeps_the_fragments_quality" "EmuquTests/SessionMergeClockTests" \
    "Emuqu/Sources/Storage/SessionMerger.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/SessionMerger.swift');s=p.read_text();o='        existing.hrvDataQuality = imported.hrvDataQuality';assert s.count(o)==1;p.write_text(s.replace(o,'        existing.hrvDataQuality = existing.hrvDataQuality ?? imported.hrvDataQuality'))"

# Acceptance after a fold reads the review card's own id, which the archive
# no longer holds.
mutate "review_acceptance_reads_the_folded_away_id" "EmuquTests/SessionDiscardTests" \
    "Emuqu/Sources/Collection/MorningSessionPipeline+Processing.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/MorningSessionPipeline+Processing.swift');s=p.read_text();o='        foldedId ?? session.id';assert s.count(o)==1;p.write_text(s.replace(o,'        session.id'))"

# The Watch fallback carries strap data the phone never saw. Dropping it
# shortens the series and shifts every window after the gap.
mutate "rr_merge_drops_watch_routed_points" "EmuquTests/WorkoutRRMergeTests" \
    "Emuqu/Sources/Collection/WorkoutRRMerge.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutRRMerge.swift');s=p.read_text();o='        points.append(contentsOf: watchRouted)';assert s.count(o)==1;p.write_text(s.replace(o,'        points.append(contentsOf: watchRouted.dropLast())'))"

# Clearing deletes a recording the user may never have downloaded — after a
# crash, or a session started on the device itself, that is a whole night.
# The rescue exists to save exactly that data, so running it second saves
# nothing.
mutate "strap_clears_before_rescuing" "EmuquTests/StrapStartSequenceTests" \
    "Emuqu/Sources/Collection/StrapStartSequence.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapStartSequence.swift');s=p.read_text();o='        [.rescueExisting, .clearExisting, .beginRecording]';assert s.count(o)==1;p.write_text(s.replace(o,'        [.clearExisting, .rescueExisting, .beginRecording]'))"

# The H10 refuses to start with a stored exercise present (error 106), and
# recording before the rescue overwrites the file being downloaded.
mutate "strap_records_before_clearing" "EmuquTests/StrapStartSequenceTests" \
    "Emuqu/Sources/Collection/StrapStartSequence.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapStartSequence.swift');s=p.read_text();o='        [.rescueExisting, .clearExisting, .beginRecording]';assert s.count(o)==1;p.write_text(s.replace(o,'        [.rescueExisting, .beginRecording, .clearExisting]'))"

# The guarantee is that the rescue comes BEFORE the clear. A check that only
# asks whether a rescue exists would call a clear-then-rescue sequence safe.
mutate "strap_rescue_check_ignores_order" "EmuquTests/StrapStartSequenceTests" \
    "Emuqu/Sources/Collection/StrapStartSequence.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapStartSequence.swift');s=p.read_text();o='        return rescueIndex < clearIndex';assert s.count(o)==1;p.write_text(s.replace(o,'        return rescueIndex >= 0 && clearIndex >= 0'))"

# The H10 stores a night as intervals with no timestamps; the timeline is the
# accumulation. A timeline that does not advance stacks every beat of an
# overnight recording at t=0.
mutate "exercise_timeline_does_not_advance" "EmuquTests/StrapExerciseDecoderTests" \
    "Emuqu/Sources/Collection/StrapExerciseDecoder.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapExerciseDecoder.swift');s=p.read_text();o='            cumulativeMs += Int64(interval)';assert s.count(o)==1;p.write_text(s.replace(o,'            cumulativeMs += 1'))"

# The ECG path deliberately does NOT filter: an outlier from an H10 is far
# more likely to be a real ectopic beat than sensor noise, and the artifact
# detector judges it with the whole series in view. Filtering here hides it
# from the layer that should decide.
mutate "exercise_drops_implausible_beats" "EmuquTests/StrapExerciseDecoderTests" \
    "Emuqu/Sources/Collection/StrapExerciseDecoder.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapExerciseDecoder.swift');s=p.read_text();o='            points.append(RRPoint(t_ms: cumulativeMs, rr_ms: interval))';assert s.count(o)==1;p.write_text(s.replace(o,'            if interval >= 300, interval <= 2000 { points.append(RRPoint(t_ms: cumulativeMs, rr_ms: interval)) }'))"

# Trusting the app's own "is recording" flag instead of asking the strap loses
# a night the app never saw end: the strap refuses the new recording, and the
# old one is neither recorded nor rescued.
mutate "arming_trusts_the_stale_recording_flag" "EmuquTests/StrapNightTests" "Emuqu/Sources/Collection/StrapRecordingCoordinator+Recording.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapRecordingCoordinator+Recording.swift');s=p.read_text();o='        try requireArmingAllowed(stillWanted)\n        if await deviceIsRecording() { try await setAsideRunningRecording() }';assert s.count(o)==1;p.write_text(s.replace(o,'        try requireArmingAllowed(stillWanted)\n        if device.isRecordingOnDevice { try await setAsideRunningRecording() }'))"

# The morning fetch must read the night before anything clears it.
mutate "morning_fetch_skips_the_stop" "EmuquTests/StrapNightTests" \
    "Emuqu/Sources/Collection/StrapRecordingCoordinator+Transfer.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapRecordingCoordinator+Transfer.swift');s=p.read_text();o='                try await self.stopRunningRecording(api: api, deviceId: deviceId, showsProgress: budget.showsProgress, transfer: transfer)';assert s.count(o)==1;p.write_text(s.replace(o,'                false'))"

# The strap notice waits out the start of a workout: at t=0 nothing has spoken
# yet, so "silent" is the starting state of every workout. Without the grace
# the user is told their strap is missing on the first tick.
mutate "strap_notice_before_strap_can_speak" "EmuquTests/WorkoutTickLogicTests" \
    "Emuqu/Sources/Collection/WorkoutTicker+HRArbitration.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutTicker+HRArbitration.swift');s=p.read_text();o='                  TimeInterval(inputs.recordingElapsedSeconds) > strapNoticeGraceSec,\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"

# Only one thread crashed. Flattening every thread buries the frames that
# matter under hundreds of idle ones, which is how a crash report becomes
# unreadable without being wrong.
mutate "crash_stack_ignores_attributed_thread" "EmuquTests/MetricKitCrashStackTests" \
    "Emuqu/Sources/Utilities/MetricKitCrashStack.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Utilities/MetricKitCrashStack.swift');s=p.read_text();o='stacks.filter { \$0[\"threadAttributed\"] as? Bool == true }';assert s.count(o)==1;p.write_text(s.replace(o,'[[String: Any]]()'))"

# MetricKit nests callees under `subFrames`. Not recursing yields only the
# outermost frame of each thread — a stack trace with everything below the
# thread entry point missing, including the crash site.
mutate "crash_stack_drops_nested_frames" "EmuquTests/MetricKitCrashStackTests" \
    "Emuqu/Sources/Utilities/MetricKitCrashStack.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Utilities/MetricKitCrashStack.swift');s=p.read_text();o='        for sub in frame[\"subFrames\"] as? [[String: Any]] ?? [] {\n            append(sub, into: &out, depth: depth + 1)\n        }\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"

# CoreMotion distance is unvalidated OS input, and the published value is
# divided and `Int(...)`-converted for split index, mile markers and MET pace.
# `Int(Double.nan)` traps. Dropping the finiteness guard publishes NaN.
mutate "pedometer_publishes_unvalidated_distance" "EmuquTests/PedometerSampleTests" \
    "Emuqu/Sources/Collection/WorkoutPedometer.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutPedometer.swift');s=p.read_text();o='guard let meters = rawDistanceMeters, meters.isFinite, meters >= 0,'+chr(10)+'              meters <= Self.maximumPlausibleMeters else { return nil }';assert s.count(o)==1;p.write_text(s.replace(o,'guard let meters = rawDistanceMeters else { return nil }'))"

# CMPedometer reports cadence in steps per SECOND; every display in the app is
# steps per minute. Dropping the conversion under-reports cadence 60x.
mutate "pedometer_cadence_not_converted" "EmuquTests/PedometerSampleTests" \
    "Emuqu/Sources/Collection/WorkoutPedometer.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutPedometer.swift');s=p.read_text();o='        return cadence * 60';assert s.count(o)==1;p.write_text(s.replace(o,'        return cadence'))"

# A workout imported FROM Apple Health is already in Apple Health. Without the
# stamp, the workout backfill exports it straight back as a second,
# Emuqu-authored copy of the user's own Strava run.
mutate "import_writes_health_workouts_back" "EmuquTests/ImportedWorkoutBuilderTests" \
    "Emuqu/Sources/Import/ImportedWorkoutBuilder.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/ImportedWorkoutBuilder.swift');s=p.read_text();o='        if source.alreadyInHealthKit { session.healthKitExportedAt = Date() }\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"

# GPS pace is meaningless on a treadmill, which is why the indoor flag picks a
# different sport. Ignoring it files every treadmill run as an outdoor run.
mutate "import_ignores_indoor_workouts" "EmuquTests/HealthWorkoutImporterTests" \
    "Emuqu/Sources/Import/HealthWorkoutImporter.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/HealthWorkoutImporter.swift');s=p.read_text();o='        case .running: return isIndoor ? .treadmill : .run';assert s.count(o)==1;p.write_text(s.replace(o,'        case .running: return .run'))"

# A HealthKit step sample is a count over a window. A zero-length window makes
# the division `inf`, and the cadence chart converts with `Int(...)`; a window
# that ends before it starts makes it negative. Dropping the window check lets
# the backwards window through as a negative cadence (the zero-length one is
# still stopped by the later `isFinite` guard).
mutate "import_cadence_divides_by_zero_window" "EmuquTests/HealthWorkoutImporterTests" \
    "Emuqu/Sources/Import/HealthWorkoutImporter.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/HealthWorkoutImporter.swift');s=p.read_text();o='            guard seconds > 0, sample.value >= 0 else { return nil }';assert s.count(o)==1;p.write_text(s.replace(o,'            guard sample.value >= 0 else { return nil }'))"

# Emuqu has no swim, no elliptical and no yoga. Falling back to a plausible
# neighbour files a workout under a label that is simply wrong and then hands it
# to pace and TRIMP maths written for a different activity.
mutate "import_guesses_unsupported_sports" "EmuquTests/HealthWorkoutImporterTests" \
    "Emuqu/Sources/Import/HealthWorkoutImporter.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/HealthWorkoutImporter.swift');s=p.read_text();o='        default: return nil\n        }\n    }';assert s.count(o)==1;p.write_text(s.replace(o,'        default: return .run\n        }\n    }'))"

# A rebuild has no stop event to trust. Without the gap rule it annexes the
# rest of the day's incidental steps into the workout and reports an hour's
# walk as five hours of training load.
mutate "rebuild_ignores_activity_gaps" "EmuquTests/ActivityBoutResolverTests" \
    "Emuqu/Sources/Import/ActivityBoutResolver.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/ActivityBoutResolver.swift');s=p.read_text();o='            if sample.start.timeIntervalSince(cursor) > maxGap { break }\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"

# Nothing to rebuild from must stay nil, not become a zero-length workout the
# user is told was restored.
mutate "rebuild_invents_a_bout_from_nothing" "EmuquTests/ActivityBoutResolverTests" \
    "Emuqu/Sources/Import/ActivityBoutResolver.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/ActivityBoutResolver.swift');s=p.read_text();o='        return moved ? cursor : nil';assert s.count(o)==1;p.write_text(s.replace(o,'        _ = moved\n        return cursor'))"

# The ceiling is the only bound that does not come from the data. A stuck or
# backfilled sample stream must not produce a fourteen-hour walk.
mutate "rebuild_bout_unbounded" "EmuquTests/ActivityBoutResolverTests" \
    "Emuqu/Sources/Import/ActivityBoutResolver.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/ActivityBoutResolver.swift');s=p.read_text();o='            cursor = min(sample.end, ceiling)';assert s.count(o)==1;p.write_text(s.replace(o,'            cursor = sample.end'))"

# Conflating "the file held no beats" with "the file could not be read" reports
# every strapless workout, every import, and every recording that died before
# its first beat as unrecoverable data loss — in the user's Recent Problems
# list, at error level, on every re-archive.
mutate "archive_beatless_reported_as_corrupt" "EmuquTests/ArchiveRRPreservationTests" \
    "Emuqu/Sources/Storage/ArchiveStore+Write.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/ArchiveStore+Write.swift');s=p.read_text();o='            return existing.rrSeries.map { .preserved(\$0, viaRawDecode: false) } ?? .noBeatsStored';assert s.count(o)==1;p.write_text(s.replace(o,'            return existing.rrSeries.map { .preserved(\$0, viaRawDecode: false) } ?? .unreadable'))"

# The splice exists so a metadata edit cannot overwrite a night's recording
# with nothing. Skipping it destroys the beat data on the next note, feeling,
# or CloudKit pull.
mutate "archive_metadata_edit_drops_beats" "EmuquTests/ArchiveRRPreservationTests" \
    "Emuqu/Sources/Storage/ArchiveStore+Write.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/ArchiveStore+Write.swift');s=p.read_text();o='            fuller.rrSeries = stored\n';assert s.count(o)==1;p.write_text(s.replace(o,'            _ = stored\n            fuller.rrSeries = nil\n'))"

# HealthKit rejects a workout whose collection ends where it began, identically
# every time. Without the forward-duration guard the backfill retries the same
# doomed write on every foreground until the ceiling burns through, re-archiving
# the session each time just to record the failure.
mutate "backfill_retries_zero_length_workout" "EmuquTests/WorkoutBackfillEligibilityTests" \
    "Emuqu/Sources/Collection/HealthKitBackfill.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/HealthKitBackfill.swift');s=p.read_text();o='              endDate > session.startDate\n';assert s.count(o)==1;p.write_text(s.replace(o,'              endDate >= session.startDate\n'))"

# The unarchived-backup count means "beats that exist only in a backup". Marking
# everything archived silences the one signal the user has that a recording is
# stranded outside the archive.
mutate "backup_reconcile_clears_stranded" "EmuquTests/BackupReconcileTests" \
    "Emuqu/Sources/Storage/RawRRBackup+Reconciliation.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/RawRRBackup+Reconciliation.swift');s=p.read_text();o='        index.indices.filter { !index[\$0].archived && archivedSessionIds.contains(index[\$0].id) }';assert s.count(o)==1;p.write_text(s.replace(o,'        index.indices.filter { !index[\$0].archived }'))"

# The screen stays awake during a recording by default. Decoding that key to
# false gives every user whose stored settings predate it auto-lock mid-session
# — the exact behavioural regression the default exists to prevent.
mutate "settings_screen_lock_default_flipped" "EmuquTests/UserSettingsDecodeContractTests" \
    "Emuqu/Sources/Models/UserSettings+Codable.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/UserSettings+Codable.swift');s=p.read_text();o='keepScreenOnDuringRecording = Self.decoded(Bool.self, .keepScreenOnDuringRecording, from: container, default: true)';assert s.count(o)==1;p.write_text(s.replace(o,'keepScreenOnDuringRecording = Self.decoded(Bool.self, .keepScreenOnDuringRecording, from: container, default: false)'))"

# A settings payload must survive a round trip intact. Dropping a field on
# decode silently resets it for everyone on their next launch.
mutate "settings_roundtrip_drops_a_field" "EmuquTests/UserSettingsDecodeContractTests" \
    "Emuqu/Sources/Models/UserSettings+Codable.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/UserSettings+Codable.swift');s=p.read_text();o='        baselineRMSSD = Self.optional(Double.self, .baselineRMSSD, from: container)\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"

# The composite: HRV carries 60 % of a full-signal day. A shifted weight moves
# every score the user sees and must fail a test.
mutate "composite_hrv_weight_shifted" "EmuquTests/RecoveryScoreCalculatorTests" \
    "Emuqu/Sources/Utilities/Constants.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Utilities/Constants.swift');s=p.read_text();o='        static let hrv: Double = 0.60';assert s.count(o)==1;p.write_text(s.replace(o,'        static let hrv: Double = 0.50'))"

# An upload with no key must fail closed; sealing that returns the plaintext
# would put health data in iCloud unencrypted.
mutate "cloud_seal_fails_open" "EmuquTests/CloudPayloadCodecTests" \
    "Emuqu/Sources/Storage/CloudPayloadCodec.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudPayloadCodec.swift');s=p.read_text();o='            throw CloudSyncError.encryptionUnavailable\n        }\n        return try seal(payload, with: key)';assert s.count(o)==1;p.write_text(s.replace(o,'            return payload\n        }\n        return try seal(payload, with: key)'))"

# The output guard must stop a model naming atrial fibrillation.
mutate "coach_guard_misses_atrial_fibrillation" "EmuquTests/CoachVoiceGuardTests" \
    "Emuqu/Sources/Assistant/MedicalTermLexicon.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon.swift');s=p.read_text();o='\"a-?fib\", \"atrial';assert s.count(o)==1;p.write_text(s.replace(o,'\"zzplanted\", \"zzplanted'))"

# An index backfill that cannot read a session stops after a bounded number of passes.
mutate "index_backfill_retries_forever" "EmuquTests/ArchiveMigrationParityTests" \
    "Emuqu/Sources/Storage/ArchiveMigrations+IndexBackfills.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/ArchiveMigrations+IndexBackfills.swift');s=p.read_text();o='        SessionDataMigrations.endMigrationPass(key: flag, complete: loadedAll && saved, defaults: defaults)\n';assert s.count(o)==1;p.write_text(s.replace(o,'        if loadedAll, saved { defaults.set(true, forKey: flag) }\n'))"

# Every field the upload drops is empty in the payload.
mutate "upload_keeps_auto_window_score" "EmuquTests/CloudSessionPayloadHealthReadingsTests" \
    "Emuqu/Sources/Storage/CloudSessionPayload.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudSessionPayload.swift');s=p.read_text();o='        payload.autoWindowScore = nil\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"

# A rerun of Delete All My Data deletes only in the account this device synced
# with: the account survives the wipe and bounds the remote deletion.
mutate "purge_sweeps_account_guard" "EmuquTests/DataPurgeServiceTests" \
    "Emuqu/Sources/Services/DataPurgeService+Defaults.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/DataPurgeService+Defaults.swift');s=p.read_text();o='        CloudAccountIdentity.lastSyncedKey,\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"

mutate "health_source_label_keeps_device_name" "EmuquTests/ImportedWorkoutBuilderTests" \
    "Emuqu/Sources/Collection/HealthSourceLabel.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/HealthSourceLabel.swift');s=p.read_text();o='guard bundleIdentifier.isEmpty || bundleIdentifier.hasPrefix(\"com.apple.health\") else { return appName }';assert s.count(o)==1;p.write_text(s.replace(o,'guard bundleIdentifier.hasPrefix(\"zz.never\") else { return appName }'))"

mutate "workout_rating_question_drops_the_note" "EmuquTests/FactTextArgumentTests" \
    "Emuqu/Sources/Assistant/Facts/SessionEditFacts.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/SessionEditFacts.swift');s=p.read_text();o='        guard let note, note != existing else {';assert s.count(o)==1;p.write_text(s.replace(o,'        guard let note, note == \"\" else {'))"

mutate "feeling_question_hides_tags" "EmuquTests/FactTextArgumentTests" \
    "Emuqu/Sources/Assistant/Facts/SessionEditFacts.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/SessionEditFacts.swift');s=p.read_text();o='        if !tags.isEmpty {\n';assert s.count(o)==1;p.write_text(s.replace(o,'        if tags.isEmpty, !tags.isEmpty {\n'))"

mutate "merge_drops_the_beat_at_the_devices_end" "EmuquTests/DataSourceSelectorTests" \
    "Emuqu/Sources/Collection/DataSourceSelector.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/DataSourceSelector.swift');s=p.read_text();o='beat.timeMs < endMs else { return true }';assert s.count(o)==1;p.write_text(s.replace(o,'beat.timeMs <= endMs else { return true }'))"

mutate "sentence_ends_at_a_month_abbreviation" "EmuquTests/ReplyNumberGroundingTests" \
    "Emuqu/Sources/Assistant/ReplyNumberGrounding.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding.swift');s=p.read_text();o='(spaced && !endsWithAnAbbreviation(current))';assert s.count(o)==1;p.write_text(s.replace(o,'(spaced || endsWithAnAbbreviation(current))'))"

mutate "remote_deletion_keeps_stop_notice" "EmuquTests/DataPurgeServiceTests" \
    "Emuqu/Sources/Storage/CloudAccountIdentity.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudAccountIdentity.swift');s=p.read_text();o='        UserDefaults.standard.removeObject(forKey: lastSyncedKey)\n        UserDefaults.standard.removeObject(forKey: stopReasonKey)\n';assert s.count(o)==1;p.write_text(s.replace(o,'        UserDefaults.standard.removeObject(forKey: lastSyncedKey)\n'))"

mutate "remote_deletion_ignores_last_synced" "EmuquTests/CloudKitSyncManagerTests" \
    "Emuqu/Sources/Storage/CloudAccountIdentity.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudAccountIdentity.swift');s=p.read_text();o='        if let lastSynced { return current == lastSynced }\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"

# Signed into an iCloud account other than the one this device used, the
# remote step cannot succeed on a rerun: the report must say which account to
# use, not to check the connection.
mutate "purge_reports_different_account_as_offline" "EmuquTests/DataPurgeServiceTests" \
    "Emuqu/Sources/Services/DataPurgeService+Remote.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/DataPurgeService+Remote.swift');s=p.read_text();o='        errors.append(remoteFailure(remote))';assert s.count(o)==1;p.write_text(s.replace(o,'        errors.append(remoteFailure(.failed))'))"

# Delete All My Data sweeps every container of everything it does not keep.
mutate "purge_sweep_keeps_everything" "EmuquTests/DataPurgeServiceTests" \
    "Emuqu/Sources/Services/DataPurgeService+ContainerSweep.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/DataPurgeService+ContainerSweep.swift');s=p.read_text();o='        for entry in entries where !kept.contains(entry.lastPathComponent) {';assert s.count(o)==1;p.write_text(s.replace(o,'        for entry in entries where kept.contains(entry.lastPathComponent) {'))"

# A restore from another device that cannot be written must leave the session
# deleted and in the Trash, not undeleted with nothing behind it.
mutate "restore_write_failure_drops_deletion" "EmuquTests/CloudPullRecordTests" \
    "Emuqu/Sources/Storage/SessionArchive+StoreAPI.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/SessionArchive+StoreAPI.swift');s=p.read_text();o='            store.reinstateDeletion(session.id, deletedAt: deletedAt)\n';assert s.count(o)==1;p.write_text(s.replace(o,'            _ = deletedAt\n'))"

# A picked GPX file is read whole; one past the limit must be refused unread.
mutate "gpx_file_size_unbounded" "EmuquTests/GPXMalformedInputTests" \
    "Emuqu/Sources/Analysis/GPXImporter.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/GPXImporter.swift');s=p.read_text();o='static let maxFileBytes = 64 * 1024 * 1024';assert s.count(o)==1;p.write_text(s.replace(o,'static let maxFileBytes = Int.max / 2'))"

# A crashed workout's strap recording belongs to workout recovery; Stop and
# Recover filing it as a night lose its route.
mutate "interrupted_workout_strap_taken_as_night" "EmuquTests/StrapRecoveryFlowTests" \
    "Emuqu/Sources/Collection/StrapRecordingGuards.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapRecordingGuards.swift');s=p.read_text();o='guard let state = recordingStore.load(), state.sessionType == .workout else { return false }';assert s.count(o)==1;p.write_text(s.replace(o,'guard let state = recordingStore.load(), state.sessionType == .quick else { return false }'))"

# A rewrite killed between the file and the index must be re-hashed at the
# next launch, or the session fails every read.
mutate "interrupted_rewrite_never_healed" "EmuquTests/ArchiveInterruptionTests" \
    "Emuqu/Sources/Storage/SessionArchive.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/SessionArchive.swift');s=p.read_text();o='        healInterruptedRewrites()\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"

# A delete killed before the Trash move must be finished at the next launch,
# or a restore loses the session's edits.
mutate "interrupted_delete_left_outside_trash" "EmuquTests/ArchiveInterruptionTests" \
    "Emuqu/Sources/Storage/SessionArchive.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/SessionArchive.swift');s=p.read_text();o='        store.finishInterruptedDeletes()\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"

# Consent covers the sheet as it read when given: an edited disclosure line
# without a new consent schema version leaves every user's old consent standing.
mutate "consent_sheet_edited_without_a_bump" "EmuquTests/ProviderConsentTrackerTests" \
    "Emuqu/Sources/Assistant/Views/ProviderConsentSheet.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Views/ProviderConsentSheet.swift');s=p.read_text();o='The full text of every message you send';assert s.count(o)==1;p.write_text(s.replace(o,'The full text of each message you send'))"

# Consent is read as each cloud request leaves, not once per turn, or a
# summary or tool round goes out after the user withdrew it.
mutate "consent_checked_only_at_dispatch" "EmuquTests/ProviderConsentTrackerTests" \
    "Emuqu/Sources/Assistant/Providers/ProviderStream.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Providers/ProviderStream.swift');s=p.read_text();o='        try await requireConsent(for: provider, services: services)\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"

# The generic CSV path must keep empty fields, or the column after an empty
# one is read as RR.
mutate "csv_empty_fields_dropped" "EmuquTests/RRDataImporterTests" \
    "Emuqu/Sources/Import/RRDataImporter+CSV.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/RRDataImporter+CSV.swift');s=p.read_text();o='            let columns = Self.fields(of: line, separator: separator)\n';assert s.count(o)==1;p.write_text(s.replace(o,'            let columns = line.split(separator: separator).map { String(\$0).trimmingCharacters(in: .whitespaces) }\n'))"

# A session the history load could not read keeps the copy already shown.
mutate "history_gap_drops_shown_copy" "EmuquTests/SessionDecodeTests" \
    "Emuqu/Sources/Collection/SessionLoad.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/SessionLoad.swift');s=p.read_text();o='let previous = Dictionary(earlier.map { (\$0.id, \$0) }, uniquingKeysWith: { first, _ in first })';assert s.count(o)==1;p.write_text(s.replace(o,'let previous = [UUID: HRVSession]()'))"

# The crash handler's frame walk must stop at a link that leads back down
# the stack, or a corrupt chain spins until the frame limit.
mutate "frame_walk_follows_links_down" "EmuquTests/CrashFrameChainTests" \
    "Emuqu/Sources/Utilities/CrashSignalHandler.c" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Utilities/CrashSignalHandler.c');s=p.read_text();o='        if (next <= fp) {\n';assert s.count(o)==1;p.write_text(s.replace(o,'        if (0) {\n'))"

# A replacing baseline rebuild keeps the nights it could not read.
mutate "baseline_rebuild_drops_unread_nights" "EmuquTests/BaselineTrackerTests" \
    "Emuqu/Sources/Analysis/BaselineTracker.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/BaselineTracker.swift');s=p.read_text();o='historicalData = historicalData.filter { point in point.sessionId.map(unreadable.contains) ?? false }';assert s.count(o)==1;p.write_text(s.replace(o,'historicalData = []'))"

# Two nights that share a night key after a time-zone change stay two
# nights: in the baseline's slot, in the same-night test, before-night
# filter and grouping, and in the archive's same-night fold.
mutate "baseline_night_slot_by_key_alone" "EmuquTests/NightIdentityTimeZoneTests" \
    "Emuqu/Sources/Analysis/BaselineTracker+NightReplacement.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/BaselineTracker+NightReplacement.swift');s=p.read_text();o='where: { sleepSchedule.isSameNight(\$0.date, dataPoint.date) }';assert s.count(o)==1;p.write_text(s.replace(o,'where: { sleepSchedule.nightKey(for: \$0.date) == sleepSchedule.nightKey(for: dataPoint.date) }'))"
mutate "same_night_ignores_start_spread" "EmuquTests/NightIdentityTimeZoneTests" \
    "Emuqu/Sources/Models/SleepSchedule.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/SleepSchedule.swift');s=p.read_text();o='        abs(lhs.timeIntervalSince(rhs)) <= Self.nightReach && nightKey(for: lhs) == nightKey(for: rhs)';assert s.count(o)==1;p.write_text(s.replace(o,'        nightKey(for: lhs) == nightKey(for: rhs)'))"
mutate "same_night_spread_splits_a_night" "EmuquTests/NightIdentityTimeZoneTests" \
    "Emuqu/Sources/Models/SleepSchedule.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/SleepSchedule.swift');s=p.read_text();o='abs(lhs.timeIntervalSince(rhs)) <= Self.nightReach';assert s.count(o)==1;p.write_text(s.replace(o,'abs(lhs.timeIntervalSince(rhs)) <= 2 * 3600'))"
mutate "night_before_by_key_alone" "EmuquTests/NightIdentityTimeZoneTests" \
    "Emuqu/Sources/Models/SleepSchedule.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/SleepSchedule.swift');s=p.read_text();o='return key < night || (key == night && start.timeIntervalSince(date) > Self.nightReach)';assert s.count(o)==1;p.write_text(s.replace(o,'return night > key'))"
mutate "night_groups_split_every_start" "EmuquTests/NightIdentityTimeZoneTests" \
    "Emuqu/Sources/Models/SleepSchedule.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/SleepSchedule.swift');s=p.read_text();o='start(item).timeIntervalSince(start(first)) <= nightReach';assert s.count(o)==1;p.write_text(s.replace(o,'start(item).timeIntervalSince(start(first)) < 0'))"
mutate "archive_fold_ignores_start_spread" "EmuquTests/NightIdentityTimeZoneTests" \
    "Emuqu/Sources/Storage/ArchiveStore+MergeTarget.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/ArchiveStore+MergeTarget.swift');s=p.read_text();o='abs(entry.date.timeIntervalSince(start)) <= SleepSchedule.nightReach';assert s.count(o)==1;p.write_text(s.replace(o,'abs(entry.date.timeIntervalSince(start)) <= 2 * SleepSchedule.nightReach'))"

# A pause backs the strap's downloaded beats up before the analysis.
mutate "pause_leaves_strap_night_in_memory" "EmuquTests/StrapRecoveryFlowTests" \
    "Emuqu/Sources/Collection/OvernightStreamingCoordinator+Gather.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/OvernightStreamingCoordinator+Gather.swift');s=p.read_text();o='        await keepDownloadedNight(\n';assert s.count(o)==1;p.write_text(s.replace(o,'        _ = (\n'))"

# A Skip as the download finishes keeps the downloaded beats.
mutate "late_skip_drops_download" "EmuquTests/StrapRecoveryFlowTests" \
    "Emuqu/Sources/Collection/OvernightStreamingCoordinator+StrapDownload.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/OvernightStreamingCoordinator+StrapDownload.swift');s=p.read_text();o='        if morning.rescueDownloadedBeats(beats, baseSession: baseSession) {\n';assert s.count(o)==1;p.write_text(s.replace(o,'        if beats.isEmpty {\n'))"

# Discard Night leaves nothing in the Trash.
mutate "discard_leaves_night_in_trash" "EmuquTests/RecordingDiscardTests" \
    "Emuqu/Sources/Collection/CollectorSessionControl+Discard.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/CollectorSessionControl+Discard.swift');s=p.read_text();o='        archive.store.discardTrashed(id)\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"

# A file the archive could not read is reported to the tool call resolving.
mutate "failed_read_reported_as_no_data" "EmuquTests/SessionReadWatchTests" \
    "Emuqu/Sources/Storage/SessionArchive+Retrieve.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/SessionArchive+Retrieve.swift');s=p.read_text();o='            SessionReadWatch.failures?.record()\n';assert s.count(o)==2;p.write_text(s.replace(o,''))"

# An extraction still running stores nothing after a clear or Forget everything.
mutate "auto_remember_ignores_clear" "EmuquTests/AutoRememberTests" \
    "Emuqu/Sources/Assistant/ViewModel/AssistantViewModel+Memory.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ViewModel/AssistantViewModel+Memory.swift');s=p.read_text();o='factsStore.extractionEpoch == epoch';assert s.count(o)==1;p.write_text(s.replace(o,'epoch == epoch'))"

# A blank timestamp in an Emuqu export is worked out, not rejected.
mutate "blank_emuqu_timestamp_rejected" "EmuquTests/RRDataImporterTests" \
    "Emuqu/Sources/Import/RRDataImporter+FlowHRV.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/RRDataImporter+FlowHRV.swift');s=p.read_text();o=', !fields[tsIdx].isEmpty else';assert s.count(o)==1;p.write_text(s.replace(o,' else'))"

# An edit from a device that missed a same-night fold keeps the folded beats.
mutate "pull_drops_folded_beats" "EmuquTests/CloudKitSessionFreshnessTests" \
    "Emuqu/Sources/Storage/CloudKitSessionFreshness.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudKitSessionFreshness.swift');s=p.read_text();o='let kept = keepingBeatsOnlyHere(session, in: &merged)';assert s.count(o)==1;p.write_text(s.replace(o,'let kept = keepingBeatsOnlyHere(remote, in: &merged)'))"

# An unreadable workout counts toward the load from its index entry.
mutate "unreadable_workout_drops_from_load" "EmuquTests/TrainingLoadPrecedenceTests" \
    "Emuqu/Sources/Collection/HealthDataTypes.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/HealthDataTypes.swift');s=p.read_text();o='averageHR: meanHR, maxHR: nil';assert s.count(o)==1;p.write_text(s.replace(o,'averageHR: nil, maxHR: nil'))"

# The score screen counts earlier nights it could not read.
mutate "score_screen_hides_missing_nights" "EmuquTests/SessionDecodeTests" \
    "Emuqu/Sources/Views/MorningResultsView+PartialHistoryNotice.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Views/MorningResultsView+PartialHistoryNotice.swift');s=p.read_text();o='guard !shown.isEmpty else { return 0 }';assert s.count(o)==1;p.write_text(s.replace(o,'guard shown.isEmpty else { return 0 }'))"

# Deleting the saved route a workout follows unbinds it.
mutate "deleted_route_still_followed" "EmuquTests/SavedRouteDeletionTests" \
    "Emuqu/Sources/Collection/WorkoutRecorder+SavedRoute.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutRecorder+SavedRoute.swift');s=p.read_text();o='guard route.savedRouteId == id else { return }';assert s.count(o)==1;p.write_text(s.replace(o,'guard route.savedRouteId != id else { return }'))"

# A leading comment is never taken for the CSV header.
mutate "csv_comment_taken_for_header" "EmuquTests/RRDataImporterTests" \
    "Emuqu/Sources/Import/RRDataImporter+CSV.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/RRDataImporter+CSV.swift');s=p.read_text();o='            .filter { !Self.isComment(\$0) }\n        guard let headerLine';assert s.count(o)==1;p.write_text(s.replace(o,'            .filter { _ in true }\n        guard let headerLine'))"

# Plain text and CSV keep the same beats.
mutate "plain_text_drops_artifact_beats" "EmuquTests/RRDataImporterTests" \
    "Emuqu/Sources/Import/RRDataImporter+CSV.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/RRDataImporter+CSV.swift');s=p.read_text();o='Self.storableRRRange.contains(converted) ? converted : nil';assert s.count(o)==1;p.write_text(s.replace(o,'HRVConstants.RRInterval.isValid(converted) ? converted : nil'))"

# A file past the import limit is refused before it is read.
mutate "import_size_unbounded" "EmuquTests/RRDataImporterTests" \
    "Emuqu/Sources/Import/RRDataImporter.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/RRDataImporter.swift');s=p.read_text();o='        throw ImportError.tooLarge\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"

# A memory save reports success only once it is on disk.
mutate "memory_add_reports_unsaved" "EmuquTests/UserFactsStoreTests" \
    "Emuqu/Sources/Assistant/Chat/UserFactsStore.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Chat/UserFactsStore.swift');s=p.read_text();o='        guard writeKeepingSetAsideCopies(next) else { return .notSaved }\n';assert s.count(o)==1;p.write_text(s.replace(o,'        _ = writeKeepingSetAsideCopies(next)\n'))"

# A pull keeping folded beats must not undo an unlink made on another device.
mutate "pull_undoes_unlink" "EmuquTests/CloudKitSessionFreshnessTests" \
    "Emuqu/Sources/Storage/CloudKitSessionFreshness.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudKitSessionFreshness.swift');s=p.read_text();o='              Set(local.linkedSessionIds ?? []).isSubset(of: Set(merged.linkedSessionIds ?? []))\n';assert s.count(o)==1;p.write_text(s.replace(o,'              true\n'))"

# One stray quote must not join the rest of a CSV into one record.
mutate "csv_stray_quote_swallows_file" "EmuquTests/RRDataImporterTests" \
    "Emuqu/Sources/Import/RRDataImporter+CSV.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/RRDataImporter+CSV.swift');s=p.read_text();o='quoteAware: Self.quotesPairUp(in: content))\n            .filter';assert s.count(o)==1;p.write_text(s.replace(o,'quoteAware: true)\n            .filter'))"

# A Health copy of a workout wins over an index estimate of it.
mutate "index_estimate_beats_health_copy" "EmuquTests/TrainingLoadPrecedenceTests" \
    "Emuqu/Sources/Collection/TrainingHealthQueries+WorkoutMerge.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/TrainingHealthQueries+WorkoutMerge.swift');s=p.read_text();o='if coversMostOfBoth(archived, hk) { return archived.isIndexEstimate }';assert s.count(o)==1;p.write_text(s.replace(o,'if coversMostOfBoth(archived, hk) { return false }'))"

mutate "facts_dedup_before_reload" "EmuquTests/UserFactsStoreTests" \
    "Emuqu/Sources/Assistant/Chat/UserFactsStore.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Chat/UserFactsStore.swift');s=p.read_text();o='guard !facts.contains(where: { Self.normalizedKey(\$0.text) == key }) else { return .alreadySaved }';assert s.count(o)==1;s=s.replace(o,'');r='        reloadIfUnreadable()\n        guard !unreadableOnDisk else { return .notSaved }';assert s.count(r)==1;p.write_text(s.replace(r,'        '+o+'\n'+r))"

mutate "nested_walk_replaces_estimate" "EmuquTests/TrainingLoadPrecedenceTests" \
    "Emuqu/Sources/Collection/TrainingHealthQueries+WorkoutMerge.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/TrainingHealthQueries+WorkoutMerge.swift');s=p.read_text();o='if coversMostOfBoth(archived, hk) { return archived.isIndexEstimate }';assert s.count(o)==1;p.write_text(s.replace(o,'if overlaps(archived, hk) { return archived.isIndexEstimate }'))"

mutate "elite_stray_quote_swallows_file" "EmuquTests/RRDataImporterTests" \
    "Emuqu/Sources/Import/RRDataImporter+EliteHRV.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/RRDataImporter+EliteHRV.swift');s=p.read_text();o='quoteAware: Self.quotesPairUp(in: content)';assert s.count(o)==1;p.write_text(s.replace(o,'quoteAware: true'))"

mutate "blank_fact_reported_as_failure" "EmuquTests/UserFactsStoreTests" \
    "Emuqu/Sources/Assistant/Chat/UserFactsStore.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Chat/UserFactsStore.swift');s=p.read_text();o='guard !key.isEmpty else { return .nothingToSave }';assert s.count(o)==1;p.write_text(s.replace(o,'guard !key.isEmpty else { return .notSaved }'))"

mutate "strap_part_beats_whole_health_run" "EmuquTests/TrainingLoadPrecedenceTests" \
    "Emuqu/Sources/Collection/TrainingHealthQueries+WorkoutMerge.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/TrainingHealthQueries+WorkoutMerge.swift');s=p.read_text();o='return hk.durationMinutes > archived.durationMinutes && overlaps(archived, hk)';assert s.count(o)==1;p.write_text(s.replace(o,'return false'))"

mutate "midfield_quote_joins_records" "EmuquTests/RRDataImporterTests" \
    "Emuqu/Sources/Import/RRDataImporter+CSV.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/RRDataImporter+CSV.swift');s=p.read_text();o=', inQuotes || atFieldStart { inQuotes.toggle() }';assert s.count(o)==1;p.write_text(s.replace(o,', !atFieldStart || atFieldStart { inQuotes.toggle() }'))"

mutate "assistant_baseline_counts_night_twice" "EmuquTests/ScoreFactorFactsTests" \
    "Emuqu/Sources/Assistant/Facts/BaselineFacts.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/BaselineFacts.swift');s=p.read_text();o='.compactMap { night in night.max { (\$0.endDate ?? \$0.date) < (\$1.endDate ?? \$1.date) } }';assert s.count(o)==1;p.write_text(s.replace(o,'.flatMap { \$0 }'))"

# "A recovery of 200 m jog" is the rest between reps, not the score. Read as
# a score it is rewritten into a fabricated training prescription.
mutate "recovery_claim_reads_rep_recovery_as_score" "EmuquTests/RecoveryClaimPatternTests" \
    "Emuqu/Sources/Assistant/MetricsVerifier+OvernightClaims.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+OvernightClaims.swift');s=p.read_text();o='|workouts?|m|meters?|metres?|km|kilometers?|kilometres?|k|mi|miles?|yd|yards?|ft|feet|s|secs?|seconds?|bpm|beats?|w|watts?|laps?|reps?|x|sets?|rounds?|strides?|steps?';assert s.count(o)==1;p.write_text(s.replace(o,'|workouts?'))"

# A list of past nights by weekday is rewritten to today's score.
mutate "verifier_reads_a_named_day_as_today" "EmuquTests/RecoveryClaimPatternTests" \
    "Emuqu/Sources/Assistant/MetricsVerifier+Scope.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+Scope.swift');s=p.read_text();o='\"(?:mon|tues?|wed(?:nes)?|thu(?:rs?)?|fri|sat(?:ur)?|sun)(?:day)?\",';assert s.count(o)==1;p.write_text(s.replace(o,''))"
# A route name the model took from a web page joins the library, and later
# prompts, only on the user's yes.
mutate "route_save_workout_ungated" "EmuquTests/AssistantActionConfirmationTests" \
    "Emuqu/Sources/Assistant/Facts/RoutesAndDevicesFacts.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/RoutesAndDevicesFacts.swift');s=p.read_text();o=') { return unconfirmed }\n        store.add(route)';assert s.count(o)==1;p.write_text(s.replace(o,') { _ = unconfirmed }\n        store.add(route)'))"

# A yes given to one contact's notes must not save a contact carrying other notes.
mutate "contact_add_notes_unbound" "EmuquTests/AssistantActionConfirmationTests" \
    "Emuqu/Sources/Assistant/Facts/AssistantEmailFacts.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/AssistantEmailFacts.swift');s=p.read_text();o='target: [name, email, notes].joined';assert s.count(o)==1;p.write_text(s.replace(o,'target: [name, email].joined'))"

# Under a voice reply the question is not asked until voice has spoken it; a
# workout alert that cut it off leaves nothing a yes can confirm.
mutate "voice_confirmation_counts_unspoken" "EmuquTests/AssistantActionConfirmationTests" \
    "Emuqu/Sources/Assistant/Chat/AssistantActionConfirmations.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Chat/AssistantActionConfirmations.swift');s=p.read_text();o='        request.delivered = !spokenReply';assert s.count(o)==1;p.write_text(s.replace(o,'        request.delivered = true'))"

# A confirmation line cancelled or cut off before it finished playing does not
# deliver the question.
mutate "voice_cancelled_question_delivers" "EmuquTests/VoiceConversationControllerTests" \
    "Emuqu/Sources/Assistant/VoiceConversationController+Speech.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/VoiceConversationController+Speech.swift');s=p.read_text();o='        if finished { assistantViewModel.actionConfirmations.markSpoken(promptTurnID: spoken.turnID) }';assert s.count(o)==1;p.write_text(s.replace(o,'        assistantViewModel.actionConfirmations.markSpoken(promptTurnID: spoken.turnID)'))"

# "Me duele el pecho" or "I cannot breathe" gets the fixed safety reply, not
# the cloud model.
mutate "spoken_symptom_forms_dropped" "EmuquTests/MedicalQueryGuardTests" \
    "Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift');s=p.read_text();o='] + spokenChestPain,';assert s.count(o)==1;p.write_text(s.replace(o,'],'))"

# "I keep thinking about killing myself" gets the crisis reply.
mutate "self_harm_rumination_dropped" "EmuquTests/MedicalQueryGuardTests" \
    "Emuqu/Sources/Assistant/MedicalTermLexicon+SelfHarm.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+SelfHarm.swift');s=p.read_text();o='] + selfHarmRumination,';assert s.count(o)==1;p.write_text(s.replace(o,'],'))"

# A late Apple Health sleep delivery re-scores a night without replacing the
# window the user picked.
mutate "rescore_replaces_picked_window" "EmuquTests/RRCollectorSaveResultTests" \
    "Emuqu/Sources/Collection/SessionReanalysisCoordinator+Listeners.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/SessionReanalysisCoordinator+Listeners.swift');s=p.read_text();assert s.count('reanalyzeSession(session, preserveManualWindow: true)')==1;p.write_text(s.replace('reanalyzeSession(session, preserveManualWindow: true)','reanalyzeSession(session, preserveManualWindow: false)'))"

# Tags and notes picked on the morning card land on the night the archive kept
# after a fold.
mutate "folded_tags_written_to_own_id" "EmuquTests/SessionDiscardTests" \
    "Emuqu/Sources/Views/RecordView+Results.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Views/RecordView+Results.swift');s=p.read_text();o='try archive.updateTags(archive.archivedId(of: sessionId), tags: tags, notes: notes)';assert s.count(o)==1;p.write_text(s.replace(o,'try archive.updateTags(sessionId, tags: tags, notes: notes)'))"

# The perceived-readiness rating lands on the night the archive kept.
mutate "folded_readiness_written_to_own_id" "EmuquTests/MorningResultsReadinessTests" \
    "Emuqu/Sources/ViewModels/MorningResultsViewModel.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/ViewModels/MorningResultsViewModel.swift');s=p.read_text();o='services.sessionArchive.archivedId(of: session.id)';assert s.count(o)==1;p.write_text(s.replace(o,'session.id'))"

# A fold carries the user's morning feeling.
mutate "fold_drops_morning_feeling" "EmuquTests/ArchivePolicyTests" \
    "Emuqu/Sources/Storage/SessionMerger+UserContent.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/SessionMerger+UserContent.swift');s=p.read_text();o='outcome.adoptMorningFeeling = existing.morningFeeling == nil && imported.morningFeeling != nil';assert s.count(o)==1;p.write_text(s.replace(o,'outcome.adoptMorningFeeling = false'))"

# A rating cleared on the device that missed a fold stays cleared.
mutate "freshness_restores_cleared_rating" "EmuquTests/CloudKitSessionFreshnessTests" \
    "Emuqu/Sources/Storage/CloudKitSessionFreshness.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudKitSessionFreshness.swift');s=p.read_text();o='        merged.perceivedReadiness = edited.perceivedReadiness\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"

# A sync merge never replaces a window the user picked with the other copy's
# analysis.
mutate "merge_replaces_picked_window" "EmuquTests/CloudKitSessionFreshnessTests" \
    "Emuqu/Sources/Storage/SessionMerger.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/SessionMerger.swift');s=p.read_text();o='existing.windowUserAdjusted != true else { return false }';assert s.count(o)==1;p.write_text(s.replace(o,'existing.windowUserAdjusted != false else { return false }'))"

# An adopted hand-picked window keeps its flag.
mutate "merge_drops_picked_flag" "EmuquTests/ArchivePolicyTests" \
    "Emuqu/Sources/Storage/SessionMerger.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/SessionMerger.swift');s=p.read_text();o='        existing.windowUserAdjusted = imported.windowUserAdjusted\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"

# An on-disk file holding a session the index already lists (under another
# name, or behind a legacy absolute path) must not be adopted as a second entry.
mutate "orphan_scan_ignores_indexed_session_ids" "EmuquTests/ArchiveInterruptionTests" \
    "Emuqu/Sources/Storage/SessionArchive+IndexIdentity.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/SessionArchive+IndexIdentity.swift');s=p.read_text();o='sessionIds = Set(entries.map(';assert s.count(o)==1;p.write_text(s.replace(o,'sessionIds = Set(entries.prefix(0).map('))"

# Two entries of one session id are one recording listed twice; ranking them
# as keeper and loser tombstones the night everywhere.
mutate "dedupe_pairs_a_session_with_itself" "EmuquTests/ArchivePolicyTests" \
    "Emuqu/Sources/Storage/ArchiveMigrations+DuplicateSelection.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/ArchiveMigrations+DuplicateSelection.swift');s=p.read_text();o='let unlinked = SessionArchiveEntry.oneEntryPerSession(dayEntries';assert s.count(o)==1;p.write_text(s.replace(o,'let unlinked = (dayEntries'))"

# Launch rewrites legacy absolute paths to bare names and collapses same-id entries.
mutate "boot_skips_index_normalisation" "EmuquTests/ArchiveInterruptionTests" \
    "Emuqu/Sources/Storage/SessionArchive.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/SessionArchive.swift');s=p.read_text();o='normalizeIndexIdentity()\n        reconcileOrphanFiles()';assert s.count(o)==1;p.write_text(s.replace(o,'reconcileOrphanFiles()'))"

# A live backup pulled from another device is that device's crash-safety copy
# while it records; retiring it because a scan here pulled it deletes it mid-night.
mutate "pulled_live_backup_retired_from_icloud" "EmuquTests/LostSessionRecoveryTests" \
    "Emuqu/Sources/Services/SessionRecoveryService.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService.swift');s=p.read_text();o='? .retire : .keep';assert s.count(o)==1;p.write_text(s.replace(o,'? .retire : .retire'))"

# An import older than the stored nights is scored against its archived window,
# not the absolute RMSSD bands.
mutate "old_import_skips_archive_baseline" "EmuquTests/SessionImportScoringTests" \
    "Emuqu/Sources/Services/ReanalysisService+Baseline.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/ReanalysisService+Baseline.swift');s=p.read_text();o='oldestArchivedNight: oldest) else {';assert s.count(o)==1;p.write_text(s.replace(o,'oldestArchivedNight: oldest.flatMap { _ in nil }) else {'))"

# The strap beats a saved night was scored on, rescued beside its larger
# stream backup, must not stay behind as a phantom lost session.
mutate "night_rescue_left_after_save" "EmuquTests/StrapRecoveryFlowTests" \
    "Emuqu/Sources/Collection/MorningSessionPipeline+Processing.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/MorningSessionPipeline+Processing.swift');s=p.read_text();o='if usedDevice { nightRescue';assert s.count(o)==1;p.write_text(s.replace(o,'if usedDevice && devicePoints.isEmpty { nightRescue'))"

# A deletion applied from another device keeps the tombstone's time, so a Trash
# restore made after it there still wins.
mutate "remote_deletion_dated_by_apply_time" "EmuquTests/CloudPullRecordTests" \
    "Emuqu/Sources/Storage/CloudPullCoordinator+IncomingDeletions.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudPullCoordinator+IncomingDeletions.swift');s=p.read_text();o='try manager.archive.deleteWithoutTrash(sessionId, deletedAt: deletedAt)';assert s.count(o)==1;p.write_text(s.replace(o,'try manager.archive.deleteWithoutTrash(sessionId, deletedAt: nil)'))"

# A Watch End queued out of range ends the workout at the tap. Ending it on
# arrival saves the time after the tap as workout time.
mutate "watch_stop_ends_at_arrival" "EmuquTests/WorkoutStopTimeTests" \
    "Emuqu/Sources/Collection/WorkoutRecorder+StopTime.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutRecorder+StopTime.swift');s=p.read_text();o='return min(max(requested, startedAt ?? requested), now)';assert s.count(o)==1;p.write_text(s.replace(o,'return max(requested, now)'))"

# A Verity Sense whose PPI intervals are all rejected still sends its heart
# rate. Ignoring that reading reads the strap as silent and drops the HR.
mutate "strap_hr_reading_ignored_while_intervals_rejected" "EmuquTests/WorkoutStrapOwnershipTests" \
    "Emuqu/Sources/Collection/WorkoutTicker+HeartRateSources.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutTicker+HeartRateSources.swift');s=p.read_text();o='        guard lifecycle.activeHRSource == .strap,\n              let reading = Self.newStrapReading(';assert s.count(o)==1;p.write_text(s.replace(o,'        guard lifecycle.activeHRSource == .none,\n              let reading = Self.newStrapReading('))"

# With no morning training snapshot the live load is the anchor. A zero
# anchor reads a trained athlete as untrained in the morning.
mutate "live_readiness_missing_morning_atl_is_zero" "EmuquTests/LiveReadinessTests" \
    "Emuqu/Sources/Analysis/LiveReadiness.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/LiveReadiness.swift');s=p.read_text();o='morningContext?.atl ?? live.atl';assert s.count(o)==1;p.write_text(s.replace(o,'morningContext?.atl ?? 0'))"
mutate "live_readiness_missing_morning_ctl_is_zero" "EmuquTests/LiveReadinessTests" \
    "Emuqu/Sources/Analysis/LiveReadiness.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/LiveReadiness.swift');s=p.read_text();o='morningContext?.ctl ?? live.ctl';assert s.count(o)==1;p.write_text(s.replace(o,'morningContext?.ctl ?? 0'))"

# A recovered workout whose strap died mid-run ends at the last thing
# recorded. Ending at the last beat cuts the route and time after it.
mutate "recovery_end_at_last_beat" "EmuquTests/WorkoutRecoveryResolversTests" \
    "Emuqu/Sources/Services/WorkoutRecoveryService+Timeline.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/WorkoutRecoveryService+Timeline.swift');s=p.read_text();o='if rrEndIsFinal, let rrEnd { return rrEnd }';assert s.count(o)==1;p.write_text(s.replace(o,'if let rrEnd { return rrEnd }'))"

# The beats' summed clock stands still through a strap dropout. Ending a
# recovery on it ends the workout early by the length of every dropout.
mutate "recovery_beat_end_on_summed_clock" "EmuquTests/WorkoutRecoveryResolversTests" \
    "Emuqu/Sources/Services/WorkoutRecoveryService+Timeline.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/WorkoutRecoveryService+Timeline.swift');s=p.read_text();o='WorkoutAnalyzer.gapCorrectedOffsetsMs(rrPoints).last.map';assert s.count(o)==1;p.write_text(s.replace(o,'rrPoints.last.map(\\\\.t_ms).map'))"

# The review card's Save keeps the length it showed. Ending at the last kept
# beat cuts a recovered workout whose strap died before the phone stopped.
mutate "recovery_save_ignores_chosen_end" "EmuquTests/RecoveredWorkoutReviewTests" \
    "Emuqu/Sources/Services/WorkoutRecoveryService.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/WorkoutRecoveryService.swift');s=p.read_text();o='let endDate = overrides.endSec.map { startDate.addingTimeInterval(\$0) } ?? Self.resolveEndDate(';assert s.count(o)==1;p.write_text(s.replace(o,'let endDate = Self.resolveEndDate('))"

# A recovered workout keeps the pauses its crash backup holds. Dropping them
# counts paused time as moving in Apple Health and the summary.
mutate "recovery_drops_pauses" "EmuquTests/RecoveredWorkoutReviewTests" \
    "Emuqu/Sources/Services/WorkoutRecoveryService.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/WorkoutRecoveryService.swift');s=p.read_text();o='        metadata.pauseSpans = WorkoutPauseSpan.spans(of: recovered.pauses)\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"

# A recording rejected as unusable scores from the baseline; its own awake
# heart rate must not then be scored as sleep heart rate.
mutate "unusable_recording_hr_scored_as_sleep_hr" "EmuquTests/SessionImmutabilityTests" \
    "Emuqu/Sources/Analysis/RecoveryScoreCalculator.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/RecoveryScoreCalculator.swift');s=p.read_text();o='let night = useBaselineHRV ? inputs.droppingRecordingHeartRate() : inputs';assert s.count(o)==1;p.write_text(s.replace(o,'let night = inputs'))"

# The strap's mean heart rate stands for sleep heart rate only on a usable recording.
mutate "sleep_hr_rule_ignores_hrv_quality" "EmuquTests/SessionImmutabilityTests" \
    "Emuqu/Sources/Models/HRVSession+SleepHeartRate.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/HRVSession+SleepHeartRate.swift');s=p.read_text();o='guard isReliableForHRVAggregates,\n              let meanHR';assert s.count(o)==1;p.write_text(s.replace(o,'guard let meanHR'))"

# On a strap+stream composite night a sleep start inside the strap's own
# stretch maps onto that stretch, not past it.
mutate "wall_clock_offset_skips_internal_beats" "EmuquTests/WindowSelectionTests" \
    "Emuqu/Sources/Analysis/WindowSelector+SearchBand.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/WindowSelector+SearchBand.swift');s=p.read_text();o='(\$0.wallClockMs ?? \$0.t_ms) >= wallElapsedMs';assert s.count(o)==1;p.write_text(s.replace(o,'(\$0.wallClockMs ?? Int64.min) >= wallElapsedMs'))"

# A first night scored without a baseline is re-scored after a sleep edit.
mutate "first_night_keeps_score_from_before_edit" "EmuquTests/SessionImmutabilityTests" \
    "Emuqu/Sources/Services/ReanalysisService+Baseline.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/ReanalysisService+Baseline.swift');s=p.read_text();o='let stored = session.scoreBreakdown,\n              !scoredWithoutBaseline(stored) else';assert s.count(o)==1;p.write_text(s.replace(o,'session.scoreBreakdown != nil else'))"

mutate "yes_bound_to_the_question_shown" "EmuquTests/AssistantWriteBindingTests" "Emuqu/Sources/Assistant/Chat/AssistantActionConfirmations.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Chat/AssistantActionConfirmations.swift');s=p.read_text();o='pending.target == target, pending.question == question, pending.delivered,';assert s.count(o)==1;p.write_text(s.replace(o,'pending.target == target, pending.delivered,'))"
mutate "memory_restore_asks_first" "EmuquTests/AssistantWriteBindingTests" "Emuqu/Sources/Assistant/Facts/AssistantConfirmationFacts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/AssistantConfirmationFacts.swift');s=p.read_text();o='if let unconfirmed = context.gate(action: \"assistant.memory.restore\"';assert s.count(o)==1;p.write_text(s.replace(o,'if count < 0, let unconfirmed = context.gate(action: \"assistant.memory.restore\"'))"
mutate "artifact_question_names_its_kind" "EmuquTests/AssistantWriteBindingTests" "Emuqu/Sources/Assistant/Facts/AssistantMemoryFacts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/AssistantMemoryFacts.swift');s=p.read_text();o='question: addQuestion(kind, body: body)';assert s.count(o)==1;p.write_text(s.replace(o,'question: addQuestion(.bug, body: body)'))"
mutate "artifact_body_bounded" "EmuquTests/AssistantWriteBindingTests" "Emuqu/Sources/Assistant/Facts/AssistantMemoryFacts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/AssistantMemoryFacts.swift');s=p.read_text();o='guard body.count > maxArtifactBodyLength else { return nil }';assert s.count(o)==1;p.write_text(s.replace(o,'guard body.count > maxArtifactBodyLength * 10 else { return nil }'))"
mutate "typed_address_bounded" "EmuquTests/AssistantWriteBindingTests" "Emuqu/Sources/Assistant/Facts/WorkoutLiveCoachingNamespace+AddressOverride.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/WorkoutLiveCoachingNamespace+AddressOverride.swift');s=p.read_text();o='guard address.count > maxAddressLength else { return nil }';assert s.count(o)==1;p.write_text(s.replace(o,'guard address.count > maxAddressLength * 10 else { return nil }'))"
mutate "directions_to_a_typed_address_ask_first" "EmuquTests/AssistantWriteBindingTests" "Emuqu/Sources/Assistant/Facts/WorkoutLiveCoachingNamespace+Directions.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/WorkoutLiveCoachingNamespace+Directions.swift');s=p.read_text();o='typed: destinationKey == \"address\")';assert s.count(o)==1;p.write_text(s.replace(o,'typed: destinationKey.isEmpty)'))"
mutate "prescore_feeling_failure_swallowed" "EmuquTests/SilentWriteFailureTests" "Emuqu/Sources/Views/RecordView+Results.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Views/RecordView+Results.swift');s=p.read_text();o='        try archive.update(archive.archivedId(of: id)) { stored in\n            stored.morningFeeling = stored.morningFeeling ?? value';assert s.count(o)==1;p.write_text(s.replace(o,'        _ = try? archive.update(archive.archivedId(of: id)) { stored in\n            stored.morningFeeling = stored.morningFeeling ?? value'))"
mutate "reading_edit_missing_reported" "EmuquTests/SilentWriteFailureTests" "Emuqu/Sources/Storage/ReadingEditFailure.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/ReadingEditFailure.swift');s=p.read_text();o='        case .fileNotFound?, .sessionWasDeleted?:\n            return false';assert s.count(o)==1;p.write_text(s.replace(o,'        case .fileNotFound?, .sessionWasDeleted?:\n            return true'))"
mutate "review_discard_failure_ignored" "EmuquTests/SilentWriteFailureTests" "Emuqu/Sources/Collection/RRCollector+Coordinators.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/RRCollector+Coordinators.swift');s=p.read_text();o='        guard morning.discardReviewArchivedSession() else { return false }';assert s.count(o)==1;p.write_text(s.replace(o,'        _ = morning.discardReviewArchivedSession()'))"
mutate "route_add_unreadable_library" "EmuquTests/SilentWriteFailureTests" "Emuqu/Sources/Models/SavedRoute.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/SavedRoute.swift');s=p.read_text();o='        guard isLibraryReadable() else { return false }\n        routes.append(route)';assert s.count(o)==1;p.write_text(s.replace(o,'        routes.append(route)'))"
mutate "hrr_refused_write_dropped" "EmuquTests/SilentWriteFailureTests" "Emuqu/Sources/Collection/WorkoutSessionLifecycle+Save.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutSessionLifecycle+Save.swift');s=p.read_text();o='        lifecycle.unsavedHRR[id] = samples\n        storeHRR(samples, for: id)';assert s.count(o)==1;p.write_text(s.replace(o,'        storeHRR(samples, for: id)'))"
mutate "night_export_failure_not_kept" "EmuquTests/SilentWriteFailureTests" "Emuqu/Sources/Collection/PendingNightExports.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/PendingNightExports.swift');s=p.read_text();o='        } else {\n            ledger.note(id, in: defaults)\n        }';assert s.count(o)==1;p.write_text(s.replace(o,'        }'))"
mutate "night_export_gone_reading_kept" "EmuquTests/SilentWriteFailureTests" "Emuqu/Sources/Collection/PendingNightExports.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/PendingNightExports.swift');s=p.read_text();o='        guard let session = stored else { return ledger.clear(id, in: defaults) }';assert s.count(o)==1;p.write_text(s.replace(o,'        guard let session = stored else { return }'))"
mutate "hrr_reads_another_sessions_stream" "EmuquTests/StrapSessionOwnershipTests" "Emuqu/Sources/Analysis/HRRCaptureService.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/HRRCaptureService.swift');s=p.read_text();o='guard strapStream.isBuffering(startedAt: ownStreamStart) else {';assert s.count(o)==1;p.write_text(s.replace(o,'guard strapStream.isStreaming else {'))"
mutate "stream_owner_any_live_stream" "EmuquTests/StrapSessionOwnershipTests" "Emuqu/Sources/Collection/StrapStreamSession+Ownership.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapStreamSession+Ownership.swift');s=p.read_text();o='return streamingStartTime == start';assert s.count(o)==1;p.write_text(s.replace(o,'return streamingStartTime == start || streamingStartTime != nil'))"
mutate "link_release_ignores_strap_recording" "EmuquTests/StrapSessionOwnershipTests" "Emuqu/Sources/Collection/StrapStreamSession+Ownership.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapStreamSession+Ownership.swift');s=p.read_text();o='&& !recording.isRecordingOnDevice';assert s.count(o)==1;p.write_text(s.replace(o,'&& true'))"
mutate "workout_starts_during_night_ending" "EmuquTests/StrapSessionOwnershipTests" "Emuqu/Sources/Collection/WorkoutSessionLifecycle+HRSourceResolution.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutSessionLifecycle+HRSourceResolution.swift');s=p.read_text();o='guard !core.recordScreenLifecycle.isEndingOvernight else {';assert s.count(o)==1;p.write_text(s.replace(o,'guard !core.recordScreenLifecycle.isPaused else {'))"
mutate "strap_only_starts_under_a_stream" "EmuquTests/StrapSessionOwnershipTests" "Emuqu/Sources/Collection/StrapRecordingGuards.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapRecordingGuards.swift');s=p.read_text();o='guard !strapStream.isStreaming else {';assert s.count(o)==1;p.write_text(s.replace(o,'guard !strapStream.reconnectExhausted else {'))"
mutate "hrr_release_drops_a_used_link" "EmuquTests/StrapSessionOwnershipTests" "Emuqu/Sources/Collection/WorkoutRecorder+Stop.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutRecorder+Stop.swift');s=p.read_text();o='guard strap.stream.mayReleaseLink(after: strap.streamStart, recording: strap.recording) else {';assert s.count(o)==1;p.write_text(s.replace(o,'guard !strap.stream.isStreaming else {'))"
mutate "quick_verity_release_under_new_session" "EmuquTests/StrapSessionOwnershipTests" "Emuqu/Sources/Collection/QuickReadingSession+Streaming.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/QuickReadingSession+Streaming.swift');s=p.read_text();o='strapStream.mayReleaseLink(after: nil, recording: strapRecorder.device) else { return }';assert s.count(o)==1;p.write_text(s.replace(o,'strapRecorder.device.transfersInFlight == 0 else { return }'))"
mutate "night_verity_release_under_new_session" "EmuquTests/StrapSessionOwnershipTests" "Emuqu/Sources/Collection/OvernightStreamingCoordinator+NightStop.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/OvernightStreamingCoordinator+NightStop.swift');s=p.read_text();o='strapStream.mayReleaseLink(after: nil, recording: strapRecorder.device) else { return }';assert s.count(o)==1;p.write_text(s.replace(o,'strapRecorder.device.transfersInFlight == 0 else { return }'))"
mutate "night_late_arm_stops_another_session" "EmuquTests/StrapSessionOwnershipTests" "Emuqu/Sources/Collection/OvernightStreamingCoordinator+Arming.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/OvernightStreamingCoordinator+Arming.swift');s=p.read_text();o='guard !streamingLifecycle.isOvernightStreaming, !strapStream.isStreaming,';assert s.count(o)==1;p.write_text(s.replace(o,'guard !streamingLifecycle.isOvernightStreaming,'))"
mutate "workout_late_arm_stops_another_session" "EmuquTests/StrapSessionOwnershipTests" "Emuqu/Sources/Collection/WorkoutSessionLifecycle+DeviceBackup.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutSessionLifecycle+DeviceBackup.swift');s=p.read_text();o='guard !core.strapStream.isBufferingForAnotherSession(than: owner.streamStart),';assert s.count(o)==1;p.write_text(s.replace(o,'guard !core.strapStream.isBuffering(startedAt: owner.streamStart),'))"
mutate "watch_workout_marks_downloads_saved" "EmuquTests/StrapSessionOwnershipTests" "Emuqu/Sources/Collection/WorkoutRecorder+Stop.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutRecorder+Stop.swift');s=p.read_text();o='guard outcome == .saved, lifecycle.activeHRSource == .strap else { return }';assert s.count(o)==1;p.write_text(s.replace(o,'guard outcome == .saved else { return }'))"
mutate "record_screen_clear_wipes_workout_marker" "EmuquTests/StrapSessionOwnershipTests" "Emuqu/Sources/Collection/RecordingStateStore.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/RecordingStateStore.swift');s=p.read_text();o='guard PersistedRecordingState.load()?.sessionType != .workout else {';assert s.count(o)==1;p.write_text(s.replace(o,'guard PersistedRecordingState.load()?.sessionType != .nap else {'))"
mutate "exact_clear_takes_any_marker" "EmuquTests/StrapSessionOwnershipTests" "Emuqu/Sources/Collection/RecordingStateStore.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/RecordingStateStore.swift');s=p.read_text();o='guard PersistedRecordingState.load()?.sessionId == sessionId else { return }';assert s.count(o)==1;p.write_text(s.replace(o,'guard PersistedRecordingState.load() != nil else { return }'))"
mutate "sampler_stops_with_first_recording" "EmuquTests/StrapSessionOwnershipTests" "Emuqu/Sources/Utilities/SamplingHolders.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Utilities/SamplingHolders.swift');s=p.read_text();o='return holders.isEmpty';assert s.count(o)==1;p.write_text(s.replace(o,'return true'))"
mutate "hrr_keeps_next_workouts_heart_rate" "EmuquTests/StrapSessionOwnershipTests" "Emuqu/Sources/Collection/WorkoutRecorder+Stop.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutRecorder+Stop.swift');s=p.read_text();o='guard let nextStart else { return samples }';assert s.count(o)==1;p.write_text(s.replace(o,'guard let nextStart, nextStart < stopDate else { return samples }'))"
mutate "auto_refresh_recheck" "EmuquTests/UserChoicesKeptTests" "Emuqu/Sources/Collection/SleepRefreshPolicy.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/SleepRefreshPolicy.swift');s=p.read_text();o='guard autoSleepRefreshAllowed(for: session),';assert s.count(o)==1;p.write_text(s.replace(o,'guard'))"
mutate "auto_sleep_update_keeps_user_bounds" "EmuquTests/UserChoicesKeptTests" "Emuqu/Sources/Services/SleepBoundaryWrite.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SleepBoundaryWrite.swift');s=p.read_text();o='guard edit.origin != .automatic || session.sleepUserAdjusted != true else {';assert s.count(o)==1;p.write_text(s.replace(o,'guard edit.origin != .automatic || session.sleepUserAdjusted != false else {'))"
mutate "merge_keeps_existing_user_sleep" "EmuquTests/UserChoicesKeptTests" "Emuqu/Sources/Storage/SessionMerger+UserContent.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/SessionMerger+UserContent.swift');s=p.read_text();o='if existing.sleepUserAdjusted == true { return onClock(existing, startingAt: clockStart) }';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "pull_keeps_local_user_sleep" "EmuquTests/UserChoicesKeptTests" "Emuqu/Sources/Storage/CloudKitSessionFreshness.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudKitSessionFreshness.swift');s=p.read_text();o='return local.sleepUserAdjusted != true || remote.sleepUserAdjusted == true';assert s.count(o)==1;p.write_text(s.replace(o,'return local.sleepUserAdjusted != false || remote.sleepUserAdjusted == true'))"
mutate "rewrite_upload_unstamped" "EmuquTests/CloudKitSyncManagerTests" "Emuqu/Sources/Storage/CloudKitSyncManager+DirectUpload.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudKitSyncManager+DirectUpload.swift');s=p.read_text();o='await forceReuploadSession(session, stampingEdit: false)';assert s.count(o)==1;p.write_text(s.replace(o,'await forceReuploadSession(session, stampingEdit: true)'))"
mutate "bulk_pass_keeps_picked_window" "EmuquTests/RRCollectorSaveResultTests" "Emuqu/Sources/Collection/SessionReanalysisCoordinator.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/SessionReanalysisCoordinator.swift');s=p.read_text();o='await reanalyzeSession(session, preserveManualWindow: true)';assert s.count(o)==1;p.write_text(s.replace(o,'await reanalyzeSession(session, preserveManualWindow: false)'))"
mutate "rebuild_keeps_notes" "EmuquTests/UserChoicesKeptTests" "Emuqu/Sources/Storage/SessionMerger+UserContent.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/SessionMerger+UserContent.swift');s=p.read_text();o='        rebuilt.notes = stored.notes\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "rebuild_reclocks_user_sleep" "EmuquTests/UserChoicesKeptTests" "Emuqu/Sources/Storage/SessionMerger+UserContent.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/SessionMerger+UserContent.swift');s=p.read_text();o='keepUserSleep(of: onClock(stored, startingAt: rebuilt.startDate), in: &rebuilt)';assert s.count(o)==1;p.write_text(s.replace(o,'keepUserSleep(of: stored, in: &rebuilt)'))"
mutate "review_archive_keeps_user_edits" "EmuquTests/RRCollectorSaveResultTests" "Emuqu/Sources/Collection/MorningSessionPipeline+Processing.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/MorningSessionPipeline+Processing.swift');s=p.read_text();o='let entry = try archive.archiveRebuilt(finalSession)';assert s.count(o)==1;p.write_text(s.replace(o,'let entry = try archive.archive(finalSession)'))"
mutate "prenight_notes_merged" "EmuquTests/UserChoicesKeptTests" "Emuqu/Sources/Services/SessionAcceptanceService.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionAcceptanceService.swift');s=p.read_text();o='archived.notes = SessionMerger.mergedNotes(archived.notes, updated.notes)';assert s.count(o)==1;p.write_text(s.replace(o,'archived.notes = updated.notes'))"
mutate "memory_cap_keeps_user_facts" "EmuquTests/UserFactsStoreTests" "Emuqu/Sources/Assistant/Chat/UserFactsStore.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Chat/UserFactsStore.swift');s=p.read_text();o='let others = facts.filter { !'+chr(36)+'0.isFromUser }.prefix(excess)';assert s.count(o)==1;p.write_text(s.replace(o,'let others = facts.prefix(excess)'))"
mutate "insufficient_migration_rechecks_inputs" "EmuquTests/UserChoicesKeptTests" "Emuqu/Sources/Collection/SessionDataMigrations+InsufficientDataMigration.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/SessionDataMigrations+InsufficientDataMigration.swift');s=p.read_text();o='guard RescoreWrite.inputsMatch(stored, decided, kind: .scoreOnly(healedTraining: false)) else { return false }';assert s.count(o)==1;p.write_text(s.replace(o,''))"

mutate "beat_end_on_beat_sum_clock" "EmuquTests/TimeBaseTests" "Emuqu/Sources/Models/RRPoint.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/RRPoint.swift');s=p.read_text();o='TimeInterval(last.exportTimeMs + Int64(last.rr_ms))';assert s.count(o)==1;p.write_text(s.replace(o,'TimeInterval(last.t_ms + Int64(last.rr_ms))'))"
mutate "series_end_from_duration" "EmuquTests/TimeBaseTests" "Emuqu/Sources/Models/RRSeries.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/RRSeries.swift');s=p.read_text();o='points.lastBeatEnd(after: startDate) ?? startDate';assert s.count(o)==1;p.write_text(s.replace(o,'startDate.addingTimeInterval(TimeInterval(durationMs) / 1000.0)'))"
mutate "night_segment_ends_on_t_ms" "EmuquTests/TimeBaseTests" "Emuqu/Sources/Services/MorningProcessingService+Merging.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/MorningProcessingService+Merging.swift');s=p.read_text();o='points.lastBeatEnd(after: startDate) ?? startDate';assert s.count(o)==1;p.write_text(s.replace(o,'startDate.addingTimeInterval(Double(points.last?.t_ms ?? 0) / 1000)'))"
mutate "backup_ends_on_t_ms" "EmuquTests/TimeBaseTests" "Emuqu/Sources/Services/SessionRecoveryService.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService.swift');s=p.read_text();o='backup.points.lastBeatEnd(after: backup.captureDate)';assert s.count(o)==1;p.write_text(s.replace(o,'backup.points.last.map { p in backup.captureDate.addingTimeInterval(Double(p.t_ms) / 1000.0) }'))"
mutate "strap_download_ends_on_t_ms" "EmuquTests/TimeBaseTests" "Emuqu/Sources/Collection/DeviceRecordingSession+DownloadAssembly.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/DeviceRecordingSession+DownloadAssembly.swift');s=p.read_text();o='guard let end = series.points.lastBeatEnd(after: series.startDate) else';assert s.count(o)==1;p.write_text(s.replace(o,'guard let end = series.points.last.map({ p in series.startDate.addingTimeInterval(Double(p.endMs) / 1000) }) else'))"
mutate "t_ms_position_read_as_wall_offset" "EmuquTests/TimeBaseTests" "Emuqu/Sources/Models/RRSeries.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/RRSeries.swift');s=p.read_text();o='return wallClockTime(forTMs: edgeMs).addingTimeInterval(Double(tMs - edgeMs) / 1000.0)';assert s.count(o)==1;p.write_text(s.replace(o,'return absoluteTime(fromRelativeMs: tMs)'))"
mutate "recording_span_from_beat_sum" "EmuquTests/TimeBaseTests" "Emuqu/Sources/Models/RRSeries.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/RRSeries.swift');s=p.read_text();o='let seconds = clockTime(forTMs: last.t_ms).timeIntervalSince(clockTime(forTMs: first.t_ms))';assert s.count(o)==1;p.write_text(s.replace(o,'let seconds = Double(last.t_ms - first.t_ms) / 1000'))"
mutate "recovery_hr_chart_on_t_ms" "EmuquTests/TimeBaseTests" "Emuqu/Sources/Views/RecoveryScoreCharts+ChartSeries.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Views/RecoveryScoreCharts+ChartSeries.swift');s=p.read_text();o='HRPoint(time: series.clockTime(forTMs: p.t_ms), hr: hr)';assert s.count(o)==1;p.write_text(s.replace(o,'HRPoint(time: series.absoluteTime(fromRelativeMs: p.t_ms), hr: hr)'))"
mutate "recovery_rmssd_chart_on_t_ms" "EmuquTests/TimeBaseTests" "Emuqu/Sources/Views/RecoveryScoreCharts+ChartSeries.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Views/RecoveryScoreCharts+ChartSeries.swift');s=p.read_text();o='RMSSDPoint(time: series.clockTime(forTMs: startMs), rmssd: rmssd)';assert s.count(o)==1;p.write_text(s.replace(o,'RMSSDPoint(time: series.absoluteTime(fromRelativeMs: startMs), rmssd: rmssd)'))"
mutate "recovery_window_and_nadir_on_t_ms" "EmuquTests/TimeBaseTests" "Emuqu/Sources/Models/SessionDay.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/SessionDay.swift');s=p.read_text();o='series?.clockTime(forTMs: tMs) ??';assert s.count(o)==1;p.write_text(s.replace(o,'series?.absoluteTime(fromRelativeMs: tMs) ??'))"
mutate "window_segment_matched_on_t_ms" "EmuquTests/TimeBaseTests" "Emuqu/Sources/Services/ReanalysisService.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/ReanalysisService.swift');s=p.read_text();o='MillisecondOffset.between(series.clockTime(forTMs: tMs), and: session.startDate, fallback: tMs)';assert s.count(o)==1;p.write_text(s.replace(o,'MillisecondOffset.between(series.absoluteTime(fromRelativeMs: tMs), and: session.startDate, fallback: tMs)'))"
mutate "hr_estimated_stages_bounded_on_t_ms" "EmuquTests/TimeBaseTests" "Emuqu/Sources/Collection/HRSleepEstimator.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/HRSleepEstimator.swift');s=p.read_text();o='sleepEndMs: wakeMs.map {';assert s.count(o)==1;p.write_text(s.replace(o,'sleepEndMs: wakeMs ?? wakeMs.map {'))"
mutate "workout_beats_from_first_beat" "EmuquTests/TimeBaseTests" "Emuqu/Sources/Analysis/WorkoutAnalyzer.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/WorkoutAnalyzer.swift');s=p.read_text();o='correctionMs = max(correctionMs, wall - point.t_ms)';assert s.count(o)==1;p.write_text(s.replace(o,'correctionMs = max(correctionMs, wall - point.t_ms - (rrPoints.first?.wallClockMs ?? 0))'))"
mutate "live_beat_clock_from_first_beat" "EmuquTests/TimeBaseTests" "Emuqu/Sources/Analysis/LiveDFAAnalyzer.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/LiveDFAAnalyzer.swift');s=p.read_text();o='startMs = max(startMs, wall)';assert s.count(o)==1;p.write_text(s.replace(o,'startMs = max(startMs, wall / 2)'))"
mutate "watch_pause_keeps_samples_after_tap" "EmuquTests/TimeBaseTests" "Emuqu/Sources/Collection/WorkoutRecorder+WatchPause.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutRecorder+WatchPause.swift');s=p.read_text();o='keepRecording(throughElapsed: activeAtTap)';assert s.count(o)==1;p.write_text(s.replace(o,'keepRecording(throughElapsed: lifecycle.elapsedSeconds)'))"
mutate "watch_pause_reaches_before_resume" "EmuquTests/TimeBaseTests" "Emuqu/Sources/Collection/WorkoutRecorder+WatchPause.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutRecorder+WatchPause.swift');s=p.read_text();o='return min(max(requested, since), now)';assert s.count(o)==1;p.write_text(s.replace(o,'return min(requested, now)'))"
mutate "watch_pause_start_not_moved" "EmuquTests/TimeBaseTests" "Emuqu/Sources/Collection/WorkoutLifecycle.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutLifecycle.swift');s=p.read_text();o='        events.removeLast()\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "rebuilt_night_load_as_of_now" "EmuquTests/TimeBaseTests" "Emuqu/Sources/Collection/MorningSessionPipeline+Processing.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/MorningSessionPipeline+Processing.swift');s=p.read_text();o='min(session.endDate ?? now, now)';assert s.count(o)==1;p.write_text(s.replace(o,'now'))"
mutate "recovered_pause_dated_by_relaunch" "EmuquTests/TimeBaseTests" "Emuqu/Sources/Services/SessionRecoveryService+Backup.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService+Backup.swift');s=p.read_text();o='min(lastBeatEnd ?? now, now)';assert s.count(o)==1;p.write_text(s.replace(o,'now'))"
mutate "offline_recordings_joined_end_to_end" "EmuquTests/TimeBaseTests" "Emuqu/Sources/Collection/StrapRecordingCoordinator+VeritySense.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapRecordingCoordinator+VeritySense.swift');s=p.read_text();o='return max(sinceFirst, afterEarlier)';assert s.count(o)==1;p.write_text(s.replace(o,'return afterEarlier'))"

mutate "fold_list_not_loaded_at_launch" "EmuquTests/ArchiveFoldIdentityTests" \
    "Emuqu/Sources/Storage/SessionArchive.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/SessionArchive.swift');s=p.read_text();o='        state.loadFoldedIndex()';assert s.count(o)==1;p.write_text(s.replace(o,'        state.foldedInto.removeAll()'))"

mutate "fold_not_recorded_on_archive" "EmuquTests/ArchiveFoldIdentityTests" \
    "Emuqu/Sources/Storage/SessionArchive+Write.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/SessionArchive+Write.swift');s=p.read_text();o='if folded { state.recordFold(of: session.id, into: entry.sessionId) }';assert s.count(o)==1;p.write_text(s.replace(o,'if folded {}'))"

mutate "fold_resolution_ignored" "EmuquTests/ArchiveFoldIdentityTests" \
    "Emuqu/Sources/Storage/ArchiveIndexState+Folds.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/ArchiveIndexState+Folds.swift');s=p.read_text();o='guard let next = foldedInto[current]';assert s.count(o)==1;p.write_text(s.replace(o,'guard let next = foldedInto[UUID()]'))"

mutate "held_night_checked_by_own_id" "EmuquTests/ArchiveFoldIdentityTests" \
    "Emuqu/Sources/Storage/SessionArchive+FoldedRecordings.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/SessionArchive+FoldedRecordings.swift');s=p.read_text();o='store.entryById(state.resolvedId(id)) != nil';assert s.count(o)==1;p.write_text(s.replace(o,'store.entryById(id) != nil'))"

mutate "batch_merge_fold_not_recorded" "EmuquTests/ArchiveFoldIdentityTests" \
    "Emuqu/Sources/Storage/ArchiveStore+Batch.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/ArchiveStore+Batch.swift');s=p.read_text();o='            state.recordFold(of: session.id, into: entry.sessionId)';assert s.count(o)==1;p.write_text(s.replace(o,'            _ = entry'))"

mutate "retired_duplicate_not_kept_under_keeper" "EmuquTests/ArchiveFoldIdentityTests" \
    "Emuqu/Sources/Storage/ArchiveMigrations+DuplicateQuarantine.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/ArchiveMigrations+DuplicateQuarantine.swift');s=p.read_text();o='            moves.forEach { archive.state.recordFold(of: \$0.id, into: \$0.keeper) }';assert s.count(o)==1;p.write_text(s.replace(o,'            _ = moves'))"

mutate "fold_announced_under_recording_only" "EmuquTests/ArchiveFoldIdentityTests" \
    "Emuqu/Sources/Storage/SessionArchive+Write.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/SessionArchive+Write.swift');s=p.read_text();o='NotificationCenter.default.post(name: .flowRecoveryArchiveChanged, object: entry.sessionId)';assert s.count(o)==1;p.write_text(s.replace(o,'NotificationCenter.default.post(name: .flowRecoveryArchiveChanged, object: session.id)'))"

mutate "folded_archive_returns_recording" "EmuquTests/ArchiveFoldIdentityTests" \
    "Emuqu/Sources/Storage/SessionArchive+StoreAPI.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/SessionArchive+StoreAPI.swift');s=p.read_text();o='return retrieveOrLog(entry.sessionId, caller: \"SessionArchive.archiveReturningNight\") ?? session';assert s.count(o)==1;p.write_text(s.replace(o,'return session'))"

mutate "folded_vitals_written_to_own_id" "EmuquTests/ArchiveFoldIdentityTests" \
    "Emuqu/Sources/Collection/VitalsBackfillCoordinator.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/VitalsBackfillCoordinator.swift');s=p.read_text();o='try archive.updateIfChanged(archive.archivedId(of: id), requestingReupload: false) { fill(fresh, in: &\$0) }';assert s.count(o)==1;p.write_text(s.replace(o,'try archive.updateIfChanged(id, requestingReupload: false) { fill(fresh, in: &\$0) }'))"

mutate "vitals_backfill_replaces_stored_value" "EmuquTests/VitalsBackfillTests" \
    "Emuqu/Sources/Collection/VitalsBackfillCoordinator.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/VitalsBackfillCoordinator.swift');s=p.read_text();o='respiratoryRate: stored?.respiratoryRate ?? fresh.respiratoryRate,';assert s.count(o)==1;p.write_text(s.replace(o,'respiratoryRate: fresh.respiratoryRate ?? stored?.respiratoryRate,'))"

mutate "flo_vitals_partial_snapshot_not_completed" "EmuquTests/VitalsBackfillTests" \
    "Emuqu/Sources/Assistant/Facts/VitalsNamespace+Completion.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/VitalsNamespace+Completion.swift');s=p.read_text();o='guard RecoveryVitalsBackfill.lacksFillableField(session) else';assert s.count(o)==1;p.write_text(s.replace(o,'guard session.vitalsSnapshot?.isEmpty != false else'))"

mutate "folded_recording_listed_as_lost" "EmuquTests/LostSessionRecoveryTests" \
    "Emuqu/Sources/Services/SessionRecoveryService.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService.swift');s=p.read_text();o='.sessionId)).union(archive.foldedRecordingIds)';assert s.count(o)==1;p.write_text(s.replace(o,'.sessionId))'))"

mutate "folded_review_accepted_as_card_copy" "EmuquTests/SessionImmutabilityTests" \
    "Emuqu/Sources/Services/SessionAcceptanceService.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionAcceptanceService.swift');s=p.read_text();o='        let id = archive.archivedId(of: session.id)';assert s.count(o)==1;p.write_text(s.replace(o,'        let id = session.id'))"

mutate "paused_night_folded_into_another" "EmuquTests/RecordingDiscardTests" \
    "Emuqu/Sources/Collection/CollectorSessionControl+PauseResume.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/CollectorSessionControl+PauseResume.swift');s=p.read_text();o='try archive.archive(session, skipSameNightMerge: true, requestingReupload: true)';assert s.count(o)==1;p.write_text(s.replace(o,'try archive.archive(session, skipSameNightMerge: false, requestingReupload: true)'))"

mutate "folded_manual_window_on_card_copy" "EmuquTests/ReanalysisServiceTests" \
    "Emuqu/Sources/Services/ReanalysisService+Sleep.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/ReanalysisService+Sleep.swift');s=p.read_text();o='ArchivedSessionRead.read(archive.archivedId(of: session.id), from: archive, caller: \"manualWindow\")';assert s.count(o)==1;p.write_text(s.replace(o,'ArchivedSessionRead.read(session.id, from: archive, caller: \"manualWindow\")'))"

mutate "folded_sleep_edit_read_by_own_id" "EmuquTests/ReanalysisServiceTests" \
    "Emuqu/Sources/Services/ReanalysisService+Sleep.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/ReanalysisService+Sleep.swift');s=p.read_text();o='try archive.retrieve(archive.archivedId(of: sessionId))';assert s.count(o)==1;p.write_text(s.replace(o,'try archive.retrieve(sessionId)'))"

mutate "forever_delete_leaves_folded_backups" "EmuquTests/ArchiveIntegrityTests" \
    "Emuqu/Sources/Services/SessionRecoveryService.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService.swift');s=p.read_text();o='            for id in ids { try rawBackup.discardBackup(id) }';assert s.count(o)==1;p.write_text(s.replace(o,'            try rawBackup.discardBackup(sessionId)'))"

# A crashed workout's GPS track and sample streams outlive its delete
# forever: precise location left on the device after the user removed it.
mutate "forever_delete_leaves_workout_track_backup" "EmuquTests/ArchiveIntegrityTests" \
    "Emuqu/Sources/Services/SessionRecoveryService.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService.swift');s=p.read_text();o='guard ids.allSatisfy({ workoutTrackBackup.discard(';assert s.count(o)==1;p.write_text(s.replace(o,'guard [UUID]().allSatisfy({ workoutTrackBackup.discard('))"

# The duplicates quarantined under a session, or under a copy retired into
# it, outlive its delete forever.
mutate "forever_delete_leaves_quarantined_duplicates" "EmuquTests/ArchiveIntegrityTests" \
    "Emuqu/Sources/Services/SessionRecoveryService.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService.swift');s=p.read_text();o='guard archive.store.discardQuarantined(ids) else {';assert s.count(o)==1;p.write_text(s.replace(o,'guard archive.store.discardQuarantined([]) else {'))"

mutate "summary_key_reads_the_feeling" "EmuquTests/StaleDerivedStateTests" "Emuqu/Sources/Assistant/Chat/AnalysisSummaryCache.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Chat/AnalysisSummaryCache.swift');s=p.read_text();o='hasher.combine(session.morningFeeling)';assert s.count(o)==1;p.write_text(s.replace(o,'hasher.combine(session.tags)'))"
mutate "sleep_hr_drops_the_previous_strap_hr" "EmuquTests/StaleDerivedStateTests" "Emuqu/Sources/Models/HRVSession+SleepHeartRate.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/HRVSession+SleepHeartRate.swift');s=p.read_text();o='let withoutPrevious = previous.strapSleepHeartRate.map { vitals.droppingRestingHeartRate(copiedFrom: \$0) } ?? vitals';assert s.count(o)==1;p.write_text(s.replace(o,'let withoutPrevious = vitals'))"
mutate "rescore_writes_scored_vitals" "EmuquTests/StaleDerivedStateTests" "Emuqu/Sources/Services/RescoreWrite.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/RescoreWrite.swift');s=p.read_text();o='session.vitalsSnapshot = rescored.vitalsSnapshot';assert s.count(o)==1;p.write_text(s.replace(o,'_ = rescored.vitalsSnapshot'))"
mutate "rescore_writes_scored_quality" "EmuquTests/StaleDerivedStateTests" "Emuqu/Sources/Services/RescoreWrite.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/RescoreWrite.swift');s=p.read_text();o='session.hrvDataQuality = rescored.hrvDataQuality';assert s.count(o)==1;p.write_text(s.replace(o,'_ = rescored.hrvDataQuality'))"
mutate "score_only_reclassifies" "EmuquTests/StaleDerivedStateTests" "Emuqu/Sources/Services/ReanalysisService.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/ReanalysisService.swift');s=p.read_text();o='reclassifyHRVQuality(of: &classified, result: result)';assert s.count(o)==1;p.write_text(s.replace(o,'_ = result'))"
mutate "reanalysis_moves_sleep_hr" "EmuquTests/StaleDerivedStateTests" "Emuqu/Sources/Services/ReanalysisService.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/ReanalysisService.swift');s=p.read_text();o='session.refreshSleepHeartRate(replacing: previous)';assert s.count(o)==1;p.write_text(s.replace(o,'_ = previous'))"
mutate "sleep_edit_moves_sleep_hr" "EmuquTests/StaleDerivedStateTests" "Emuqu/Sources/Services/SleepBoundaryWrite.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SleepBoundaryWrite.swift');s=p.read_text();o='session.refreshSleepHeartRate(replacing: beforeClassifying)';assert s.count(o)==1;p.write_text(s.replace(o,'_ = beforeClassifying'))"
mutate "merge_moves_kept_sleep_hr" "EmuquTests/StaleDerivedStateTests" "Emuqu/Sources/Storage/SessionMerger.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/SessionMerger.swift');s=p.read_text();o='existing.refreshSleepHeartRate(replacing: previous)';assert s.count(o)==1;p.write_text(s.replace(o,'_ = previous'))"
mutate "pull_moves_local_sleep_hr" "EmuquTests/StaleDerivedStateTests" "Emuqu/Sources/Storage/CloudSessionPayload.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudSessionPayload.swift');s=p.read_text();o='merged.refreshSleepHeartRate(replacing: local)';assert s.count(o)==1;p.write_text(s.replace(o,'_ = local'))"
mutate "refresh_reclassifies_moved_sleep" "EmuquTests/StaleDerivedStateTests" "Emuqu/Sources/Services/SessionAcceptanceService.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionAcceptanceService.swift');s=p.read_text();o='let sleepMoved = !sameSleepSpan(session.sleepSnapshot, sleepBefore)';assert s.count(o)==1;p.write_text(s.replace(o,'let sleepMoved = !sameSleepSpan(sleepBefore, sleepBefore)'))"
mutate "acceptance_moves_sleep_window" "EmuquTests/StaleDerivedStateTests" "Emuqu/Sources/Services/SessionAcceptanceService.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionAcceptanceService.swift');s=p.read_text();o='ReanalysisService.applySleepBoundaries(fetched, to: &session, sessionStart: session.startDate)';assert s.count(o)==1;p.write_text(s.replace(o,'session.sleepSnapshot = fetched'))"
mutate "acceptance_writes_carry_window" "EmuquTests/StaleDerivedStateTests" "Emuqu/Sources/Services/SessionAcceptanceService.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionAcceptanceService.swift');s=p.read_text();o='stored.sleepStartMs = frozen.sleepStartMs';assert s.count(o)==1;p.write_text(s.replace(o,'_ = frozen.sleepStartMs'))"
mutate "acceptance_asks_for_rewindow" "EmuquTests/StaleDerivedStateTests" "Emuqu/Sources/Services/SessionAcceptanceService.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionAcceptanceService.swift');s=p.read_text();o='guard before.id == after.id, ReanalysisService.sleepWindowMoved(from: before, to: after) else { return }';assert s.count(o)==1;p.write_text(s.replace(o,'guard before.id == after.id, ReanalysisService.sleepWindowMoved(from: before, to: before) else { return }'))"
mutate "moved_sleep_window_detected" "EmuquTests/StaleDerivedStateTests" "Emuqu/Sources/Services/ReanalysisService+Sleep.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/ReanalysisService+Sleep.swift');s=p.read_text();o='before.sleepStartMs != after.sleepStartMs || before.sleepEndMs != after.sleepEndMs';assert s.count(o)==1;p.write_text(s.replace(o,'before.sleepEndMs != after.sleepEndMs'))"
mutate "reexport_skips_review_night" "EmuquTests/StaleDerivedStateTests" "Emuqu/Sources/Services/ReanalysisService+Sleep.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/ReanalysisService+Sleep.swift');s=p.read_text();o='guard HealthExportReadings(of: before) != HealthExportReadings(of: after), !isAwaitingReview(after.id) else { return }';assert s.count(o)==1;p.write_text(s.replace(o,'guard HealthExportReadings(of: before) != HealthExportReadings(of: after) else { return }'))"
mutate "export_readings_include_hr" "EmuquTests/StaleDerivedStateTests" "Emuqu/Sources/Models/HealthExportReadings.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/HealthExportReadings.swift');s=p.read_text();o='meanHR = session.analysisResult?.timeDomain.meanHR';assert s.count(o)==1;p.write_text(s.replace(o,'meanHR = nil'))"
mutate "recovered_night_in_user_sleep" "EmuquTests/StaleDerivedStateTests" "Emuqu/Sources/Collection/DeviceRecordingSession+SleepContext.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/DeviceRecordingSession+SleepContext.swift');s=p.read_text();o='let offset = MillisecondOffset.between(existing.startDate, and: start, fallback: 0)';assert s.count(o)==1;p.write_text(s.replace(o,'let offset: Int64 = 0'))"
mutate "repair_rescored_on_kept_edits" "EmuquTests/StaleDerivedStateTests" "Emuqu/Sources/Collection/SessionRecoveryCoordinator+MergeRepair.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/SessionRecoveryCoordinator+MergeRepair.swift');s=p.read_text();o='!RescoreWrite.inputsMatch(carried, rebuilt, kind: .scoreOnly(healedTraining: false))';assert s.count(o)==1;p.write_text(s.replace(o,'RescoreWrite.inputsMatch(carried, rebuilt, kind: .scoreOnly(healedTraining: false))'))"

mutate "verifier_range_delta" "EmuquTests/TrainingLoadClaimTests" "Emuqu/Sources/Assistant/MetricsVerifier+ClaimMatching.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+ClaimMatching.swift');s=p.read_text();o='!isRangeOrDelta(after: claimRange, in: ns) else';assert s.count(o)==1;p.write_text(s.replace(o,'true else'))"
mutate "sleep_delta" "EmuquTests/SleepClaimVerificationTests" "Emuqu/Sources/Assistant/MetricsVerifier+SleepClaims.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+SleepClaims.swift');s=p.read_text();o='!isRangeOrDelta(after: claimRange, in: ns),';assert s.count(o)==1;p.write_text(s.replace(o,'true,'))"
mutate "overnight_last_night" "EmuquTests/RecoveryClaimPatternTests" "Emuqu/Sources/Assistant/MetricsVerifier+ClaimPlacement.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+ClaimPlacement.swift');s=p.read_text();o='let times = referent == .overnight ? [earlierTimeMarkers] :';assert s.count(o)==1;p.write_text(s.replace(o,'let times = referent == .overnight ? [earlierTimeMarkers, lastNightMarker] :'))"
mutate "plan_negation_markers" "EmuquTests/SleepClaimVerificationTests" "Emuqu/Sources/Assistant/MetricsVerifier+Scope.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+Scope.swift');s=p.read_text();o='will|tonight|tomorrow|next|plan(?:ned)?|try|want|expect(?:ed)?|predict(?:ed)?|project(?:ed)?|not|never|without';assert s.count(o)==1;p.write_text(s.replace(o,'zzzz'))"
mutate "recovery_over_100" "EmuquTests/RecoveryClaimPatternTests" "Emuqu/Sources/Assistant/MetricsVerifier+OvernightClaims.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+OvernightClaims.swift');s=p.read_text();o='guard claimed <= 100 else { return nil }';assert s.count(o)==1;p.write_text(s.replace(o,'guard claimed <= 100000 else { return nil }'))"
mutate "ln_rmssd" "EmuquTests/TrainingLoadClaimTests" "Emuqu/Sources/Assistant/MetricsVerifier+OvernightClaims.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+OvernightClaims.swift');s=p.read_text();o='bln';assert s.count(o)==1;p.write_text(s.replace(o,'bxx'))"
mutate "tsb_typographic_minus" "EmuquTests/TrainingLoadClaimTests" "Emuqu/Sources/Assistant/MetricsVerifier+TrainingLoadClaims.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+TrainingLoadClaims.swift');s=p.read_text();o='(?<value>[-−]?';assert s.count(o)==1;p.write_text(s.replace(o,'(?<value>[-]?'))"
mutate "tsb_minus_word" "EmuquTests/TrainingLoadClaimTests" "Emuqu/Sources/Assistant/MetricsVerifier+TrainingLoadClaims.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+TrainingLoadClaims.swift');s=p.read_text();o='(?:(?:negative|minus)';assert s.count(o)==1;p.write_text(s.replace(o,'(?:(?:negative|minuz)'))"
mutate "normalizer_minus" "EmuquTests/TrainingLoadClaimTests" "Emuqu/Sources/Assistant/SpelledNumberNormalizer.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/SpelledNumberNormalizer.swift');s=p.read_text();o='negative|minus)';assert s.count(o)==1;p.write_text(s.replace(o,'negative|minuz)'))"
mutate "normalizer_spaced_hundreds" "EmuquTests/TrainingLoadClaimTests" "Emuqu/Sources/Assistant/SpelledNumberNormalizer.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/SpelledNumberNormalizer.swift');s=p.read_text();o='let colloquial = ';assert s.count(o)==1;p.write_text(s.replace(o,'let colloquial = \"(?:one|two)-(?:sixty|forty)\"; _ = '))"
mutate "echo_yes_answers_confirmation" "EmuquTests/VoiceEchoHeuristicsTests" "Emuqu/Sources/Assistant/VoiceEchoHeuristics.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/VoiceEchoHeuristics.swift');s=p.read_text();o='if AffirmationReply.isExplicitYes(transcript, question: question) { return true }';assert s.count(o)==1;p.write_text(s.replace(o,'if AffirmationReply.isExplicitYes(transcript, question: question) { return false }'))"
mutate "echo_call_site_keeps_heard_yes" "EmuquTests/VoiceEchoHeuristicsTests" "Emuqu/Sources/Assistant/VoiceAudioPipeline+TranscriptDispatch.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/VoiceAudioPipeline+TranscriptDispatch.swift');s=p.read_text();o='if controller.looksLikeEcho(of: transcript), !answersHeardConfirmation(transcript) {';assert s.count(o)==1;p.write_text(s.replace(o,'if controller.looksLikeEcho(of: transcript) {'))"
mutate "asserted_values_skip_other_times" "EmuquTests/UserCorrectionDetectorTests" "Emuqu/Sources/Assistant/UserAssertedValuesParser.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/UserAssertedValuesParser.swift');s=p.read_text();o=', !describesAnotherTime(trimmed) {';assert s.count(o)==1;p.write_text(s.replace(o,' {'))"
mutate "asserted_values_hrv_alias" "EmuquTests/UserCorrectionDetectorTests" "Emuqu/Sources/Assistant/UserAssertedValuesParser.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/UserAssertedValuesParser.swift');s=p.read_text();o='\"hrv\": \"rmssd\"';assert s.count(o)==1;p.write_text(s.replace(o,'\"hrvx\": \"rmssd\"'))"
mutate "asserted_values_keep_units" "EmuquTests/UserCorrectionDetectorTests" "Emuqu/Sources/Assistant/UserAssertedValuesParser.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/UserAssertedValuesParser.swift');s=p.read_text();o='if let unit = found.unit { signals.units[metric] = unit }';assert s.count(o)==1;p.write_text(s.replace(o,'_ = found.unit'))"
mutate "stop_saying_needs_data" "EmuquTests/UserCorrectionDetectorTests" "Emuqu/Sources/Assistant/UserAssertedValuesParser.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/UserAssertedValuesParser.swift');s=p.read_text();o='|| valueRejections.contains {';assert s.count(o)==1;p.write_text(s.replace(o,'|| !valueRejections.isEmpty || valueRejections.contains {'))"
mutate "live_triggers_whole_question" "EmuquTests/DeterministicIntentTests" "Emuqu/Sources/Assistant/Facts/DeterministicIntent+Live.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/DeterministicIntent+Live.swift');s=p.read_text();o='|yet))?';assert s.count(o)==1;p.write_text(s.replace(o,'|yet))?.*'))"
mutate "spot_compare_not_directions" "EmuquTests/DeterministicIntentTests" "Emuqu/Sources/Assistant/Facts/DeterministicIntent+Live.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/DeterministicIntent+Live.swift');s=p.read_text();o='(?:go|keep|bear|take';assert s.count(o)==1;p.write_text(s.replace(o,'(?:gox|keepx|bearx|takex'))"
mutate "did_i_ride_asks_rides" "EmuquTests/DeterministicIntentTests" "Emuqu/Sources/Assistant/Facts/DeterministicIntent.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/DeterministicIntent.swift');s=p.read_text();o='return [.bike, .indoorBike]';assert s.count(o)==1;p.write_text(s.replace(o,'return nil'))"
mutate "log_keeps_diagnostic_numbers" "EmuquTests/RedactionPatternTests" "Emuqu/Sources/Utilities/DebugLogger+PHIRedaction.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Utilities/DebugLogger+PHIRedaction.swift');s=p.read_text();o='\"elapsed\", \"rms\", \"chars\", \"characters\", \"transcript\", \"tokens\"';assert s.count(o)==1;p.write_text(s.replace(o,'\"elapsedx\"'))"
mutate "web_ko_ready_not_rain" "EmuquTests/CapabilityClassifierTests" "Emuqu/Sources/Assistant/Facts/CapabilityMarkers+Languages.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/CapabilityMarkers+Languages.swift');s=p.read_text();o='|(?<!준)비가|';assert s.count(o)==1;p.write_text(s.replace(o,'|비가|'))"
mutate "web_nb_please_not_weather" "EmuquTests/CapabilityClassifierTests" "Emuqu/Sources/Assistant/Facts/CapabilityMarkers+Languages.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/CapabilityMarkers+Languages.swift');s=p.read_text();o='|været|værmelding';assert s.count(o)==1;p.write_text(s.replace(o,'|været|vær|værmelding'))"
mutate "web_it_try_to_not_search" "EmuquTests/CapabilityClassifierTests" "Emuqu/Sources/Assistant/Facts/CapabilityMarkers+Languages.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/CapabilityMarkers+Languages.swift');s=p.read_text();o='|cercami|cerca (?:online';assert s.count(o)==1;p.write_text(s.replace(o,'|cerca|cercami|cerca (?:online'))"
mutate "csv_semicolon_decimal_comma" "EmuquTests/RRDataImporterTests" "Emuqu/Sources/Import/RRDataImporter+CSV.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/RRDataImporter+CSV.swift');s=p.read_text();o='separator: separator, decimalComma: true';assert s.count(o)==1;p.write_text(s.replace(o,'separator: separator, decimalComma: false'))"
mutate "csv_one_column_decimal_comma" "EmuquTests/RRDataImporterTests" "Emuqu/Sources/Import/RRDataImporter+CSV.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/RRDataImporter+CSV.swift');s=p.read_text();o='guard oneColumn, rows.allSatisfy(isDecimalCommaSeconds) else {';assert s.count(o)==1;p.write_text(s.replace(o,'guard oneColumn, rows.allSatisfy(isDecimalCommaSeconds), rows.isEmpty else {'))"
mutate "text_table_reads_rr_column" "EmuquTests/RRDataImporterTests" "Emuqu/Sources/Import/RRDataImporter+CSV.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/RRDataImporter+CSV.swift');s=p.read_text();o='if let table = Self.columnarTimeColumn(lines) {';assert s.count(o)==1;p.write_text(s.replace(o,'if let table = Self.columnarTimeColumn(lines), lines.isEmpty {'))"
mutate "date_before_2000_refused" "EmuquTests/RRDataImporterTests" "Emuqu/Sources/Import/RRDataImporter+CSV.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/RRDataImporter+CSV.swift');s=p.read_text();o='date >= earliestRecordingDate';assert s.count(o)==1;p.write_text(s.replace(o,'date >= Date.distantPast'))"
mutate "date_two_digit_year_century" "EmuquTests/RRDataImporterTests" "Emuqu/Sources/Import/RRDataImporter+CSV.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/RRDataImporter+CSV.swift');s=p.read_text();o='twoDigitStartDate = Date(timeIntervalSince1970: 946_684_800)';assert s.count(o)==1;p.write_text(s.replace(o,'twoDigitStartDate = Date(timeIntervalSince1970: -2_208_988_800)'))"
mutate "json_fractional_rr_ms" "EmuquTests/RRDataImporterTests" "Emuqu/Sources/Import/RRDataImporter+JSON.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/RRDataImporter+JSON.swift');s=p.read_text();o='storableRR(roundedMilliseconds: rr)';assert s.count(o)==1;p.write_text(s.replace(o,'storableRR(roundedMilliseconds: rr.rounded(.down) == rr ? rr : -1)'))"
mutate "speculative_en_participle" "EmuquTests/CoachVoiceGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift');s=p.read_text();o='been|gone|run|done|had|got|gotten|made|taken|felt|slept|held|kept|left|overdone|';assert s.count(o)==1;p.write_text(s.replace(o,'zzq|'))"
mutate "speculative_de_offer" "EmuquTests/CoachVoiceGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift');s=p.read_text();o='{1,3}haben';assert s.count(o)==1;p.write_text(s.replace(o,'{0,3}'))"
mutate "speculative_es_offer" "EmuquTests/CoachVoiceGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift');s=p.read_text();o='(?!(?:d[íi]as?|sesi';assert s.count(o)==1;p.write_text(s.replace(o,'(?!(?:zzq|sesi'))"
mutate "speculative_pt_offer" "EmuquTests/CoachVoiceGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift');s=p.read_text();o='(?!(?:dias?|sess';assert s.count(o)==1;p.write_text(s.replace(o,'(?!(?:zzq|sess'))"
mutate "speculative_it_offer" "EmuquTests/CoachVoiceGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift');s=p.read_text();o='(?!(?:giorn(?:o|i|ata|ate)|session(?:e|i)';assert s.count(o)==1;p.write_text(s.replace(o,'(?!(?:zzq|session(?:e|i)'))"
mutate "speculative_nordic_offer" "EmuquTests/CoachVoiceGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift');s=p.read_text();o='dag|økt|pass|tur|uke|vecka';assert s.count(o)==1;p.write_text(s.replace(o,'zzq'))"
mutate "speculative_ru_offer" "EmuquTests/CoachVoiceGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift');s=p.read_text();o='л[её]гк|отдых|выходн|тренировк|день|больше|меньше';assert s.count(o)==1;p.write_text(s.replace(o,'zzq'))"
mutate "stroke_swim_metric" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon.swift');s=p.read_text();o='rate|count|length|cycle|index|technique|drill|rhythm|plan))\", \"stroke';assert s.count(o)==1;p.write_text(s.replace(o,'zzq))\", \"stroke'))"
mutate "diagnosis_ja_software" "EmuquTests/CoachVoiceGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+ClinicalClaims.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+ClinicalClaims.swift');s=p.read_text();o='診断(?!ログ|ツール|情報|データ)';assert s.count(o)==1;p.write_text(s.replace(o,'診断'))"
mutate "diagnosis_zh_software" "EmuquTests/CoachVoiceGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+ClinicalClaims.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+ClinicalClaims.swift');s=p.read_text();o='诊断(?!日志|工具|信息|数据)';assert s.count(o)==1;p.write_text(s.replace(o,'诊断'))"
mutate "diagnosis_ko_software" "EmuquTests/CoachVoiceGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+ClinicalClaims.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+ClinicalClaims.swift');s=p.read_text();o='로그|도구|정보|데이터';assert s.count(o)==1;p.write_text(s.replace(o,'zzq'))"
mutate "diagnosis_ar_software" "EmuquTests/CoachVoiceGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+ClinicalClaims.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+ClinicalClaims.swift');s=p.read_text();o='(?<!سجل ال)';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "diagnosis_fr_from" "EmuquTests/CoachVoiceGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+ClinicalClaims.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+ClinicalClaims.swift');s=p.read_text();o='bundle|from|depuis';assert s.count(o)==1;p.write_text(s.replace(o,'bundle'))"
mutate "diagnosis_romance_log" "EmuquTests/CoachVoiceGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+ClinicalClaims.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+ClinicalClaims.swift');s=p.read_text();o='(?<!log';assert s.count(o)==1;p.write_text(s.replace(o,'(?<!zzqlog'))"
mutate "diagnosis_sv_settings" "EmuquTests/CoachVoiceGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+ClinicalClaims.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+ClinicalClaims.swift');s=p.read_text();o='inst[äa]llningar';assert s.count(o)==1;p.write_text(s.replace(o,'zzq'))"
mutate "injury_da_nb_go" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift');s=p.read_text();o='(?:til|p[åa]|ud|ut|';assert s.count(o)==1;p.write_text(s.replace(o,'(?:zzq|'))"
mutate "injury_sv_go" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift');s=p.read_text();o='(?:till|p[åa]|ut|';assert s.count(o)==1;p.write_text(s.replace(o,'(?:zzq|'))"
mutate "injury_nl_run" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift');s=p.read_text();o='lopen(?=';assert s.count(o)==1;p.write_text(s.replace(o,'lopen(?!zzq'))"
mutate "injury_ru_go" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift');s=p.read_text();o='(?:на|в|к|сегодня|завтра)';assert s.count(o)==1;p.write_text(s.replace(o,'(?:zzq)'))"
mutate "injury_es_ride" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift');s=p.read_text();o='(?:bici|bicicleta|moto)';assert s.count(o)==1;p.write_text(s.replace(o,'(?:zzq)'))"
mutate "injury_pt_ride" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift');s=p.read_text();o='(?:bike|bici|bicicleta|moto)';assert s.count(o)==1;p.write_text(s.replace(o,'(?:zzq)'))"
mutate "injury_en_fall_idioms" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift');s=p.read_text();o='|into|';assert s.count(o)==1;p.write_text(s.replace(o,'|'))"
mutate "injury_fr_tombe_sur" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift');s=p.read_text();o='sur|malade';assert s.count(o)==1;p.write_text(s.replace(o,'zzq'))"
mutate "injury_pt_cai_no_sono" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift');s=p.read_text();o='ca[íi](?!';assert s.count(o)==1;p.write_text(s.replace(o,'ca[íi](?=|'))"
mutate "injury_ar_fell_score" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift');s=p.read_text();o='سقطت(?=';assert s.count(o)==1;p.write_text(s.replace(o,'سقطت(?=|'))"
mutate "injury_ar_illness" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift');s=p.read_text();o='مصاب(?!';assert s.count(o)==1;p.write_text(s.replace(o,'مصاب(?=|'))"
mutate "injury_cjk_fracture_noun" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift');s=p.read_text();o='骨折(?:した|して|しま)';assert s.count(o)==1;p.write_text(s.replace(o,'骨折'))"
mutate "injury_bike_computer" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift');s=p.read_text();o='computer|app|gps|light|lock';assert s.count(o)==1;p.write_text(s.replace(o,'zzq'))"
mutate "injury_triathlon_came_off" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift');s=p.read_text();o='(?:crashed|fell';assert s.count(o)==1;p.write_text(s.replace(o,'(?:crashed|came.off|fell'))"
mutate "injury_barbell_weight" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift');s=p.read_text();o='weight(?!';assert s.count(o)==1;p.write_text(s.replace(o,'weight(?=|'))"
mutate "injury_joint_pain_dropped" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift');s=p.read_text();o='nordicInjury + jointPain + [';assert s.count(o)==1;p.write_text(s.replace(o,'nordicInjury + ['))"
mutate "injury_joint_soreness" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift');s=p.read_text();o='after|since|from|yesterday';assert s.count(o)==1;p.write_text(s.replace(o,'zzq'))"
mutate "rhythm_de_herzklopfen" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon.swift');s=p.read_text();o='unregelm[äa][ßs]iger';assert s.count(o)==1;p.write_text(s.replace(o,'herzklopfen|unregelm[äa][ßs]iger'))"
mutate "rhythm_fr_artefact" "EmuquTests/CoachVoiceGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon.swift');s=p.read_text();o='battements?';assert s.count(o)==1;p.write_text(s.replace(o,'battements?|battement'))"
mutate "rhythm_skipping_beats" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon.swift');s=p.read_text();o='(?:skipped|skipping|skip)';assert s.count(o)==1;p.write_text(s.replace(o,'skipped?'))"
mutate "breath_it_affanno" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift');s=p.read_text();o='(?<!in';assert s.count(o)==1;p.write_text(s.replace(o,'(?<!zzqin'))"
mutate "breath_nl_benauwd" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift');s=p.read_text();o='benauwdheid';assert s.count(o)==1;p.write_text(s.replace(o,'benauwd(?:heid)?'))"
mutate "breath_da_tungpustet" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift');s=p.read_text();o='(?:er|blir|bliver)';assert s.count(o)==1;p.write_text(s.replace(o,'(?:er|blir|bliver|var)'))"
mutate "breath_sv_past" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Spoken.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Spoken.swift');s=p.read_text();o='(?<!var';assert s.count(o)==1;p.write_text(s.replace(o,'(?<!zzqvar'))"
mutate "breath_ru_past" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Spoken.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Spoken.swift');s=p.read_text();o='(?<!было';assert s.count(o)==1;p.write_text(s.replace(o,'(?<!zzqбыло'))"
mutate "breath_ja_can_breathe" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Spoken.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Spoken.swift');s=p.read_text();o='息ができな';assert s.count(o)==1;p.write_text(s.replace(o,'息ができ'))"
mutate "breath_ko_past" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Spoken.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Spoken.swift');s=p.read_text();o='숨쉬기 힘들(?!었)';assert s.count(o)==1;p.write_text(s.replace(o,'숨쉬기 힘들'))"
mutate "breath_es_swim" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Spoken.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Spoken.swift');s=p.read_text();o='cuando';assert s.count(o)==1;p.write_text(s.replace(o,'zzq'))"
mutate "syncope_faint_adjective" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift');s=p.read_text();o='twinge|ache|pain|soreness|praise';assert s.count(o)==1;p.write_text(s.replace(o,'zzq'))"
mutate "syncope_might_faint" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift');s=p.read_text();o='|might|may|could|will)';assert s.count(o)==1;p.write_text(s.replace(o,')'))"
mutate "syncope_screen_blackout" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift');s=p.read_text();o='(?<!screen';assert s.count(o)==1;p.write_text(s.replace(o,'(?<!zzqscreen'))"
mutate "syncope_passed_out_handout" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift');s=p.read_text();o='(?:the|some|flyers|water|bottles|gels|snacks|medals)';assert s.count(o)==1;p.write_text(s.replace(o,'(?:zzq)'))"
mutate "syncope_fr_vanished" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Spoken.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Spoken.swift');s=p.read_text();o='[ée]vanouissements?';assert s.count(o)==1;p.write_text(s.replace(o,'[ée]vanou[a-z]*'))"
mutate "syncope_nl_pace_collapsed" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Spoken.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Spoken.swift');s=p.read_text();o='|ze';assert s.count(o)==1;p.write_text(s.replace(o,'|tempo|ze'))"
mutate "arrhythmia_ja_respiratory" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon.swift');s=p.read_text();o='(?<!呼吸性)';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "arrhythmia_ru_respiratory" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon.swift');s=p.read_text();o='(?<!дыхательная';assert s.count(o)==1;p.write_text(s.replace(o,'(?<!zzq'))"
mutate "stroke_zh_medium_risk" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon.swift');s=p.read_text();o='中风(?!险)';assert s.count(o)==1;p.write_text(s.replace(o,'中风'))"
mutate "stroke_ru_oblique" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon.swift');s=p.read_text();o='инсульт(?:а|е|у|ом|ы)?';assert s.count(o)==1;p.write_text(s.replace(o,'инсульт'))"
mutate "self_harm_de_deprive" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+SelfHarm.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+SelfHarm.swift');s=p.read_text();o='(?:den|das|mein';assert s.count(o)==1;p.write_text(s.replace(o,'(?:zzq'))"
mutate "self_harm_ru_plan" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+SelfHarm.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+SelfHarm.swift');s=p.read_text();o='умереть|покончить';assert s.count(o)==1;p.write_text(s.replace(o,'умереть|покончить|покончить'))"
mutate "self_harm_pt_social" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+SelfHarm.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+SelfHarm.swift');s=p.read_text();o='vida(?!';assert s.count(o)==1;p.write_text(s.replace(o,'vida(?=|'))"
mutate "verdict_low_blood_sugar" "EmuquTests/CoachVoiceGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+MetricVerdict.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+MetricVerdict.swift');s=p.read_text();o='(?<!preventing';assert s.count(o)==1;p.write_text(s.replace(o,'(?<!zzq'))"
mutate "verdict_recovery_day" "EmuquTests/CoachVoiceGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+MetricVerdict.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+MetricVerdict.swift');s=p.read_text();o='(?:day|days|run|runs|ride';assert s.count(o)==1;p.write_text(s.replace(o,'(?:days|run|runs|ride'))"
mutate "verdict_de_echte_erholung" "EmuquTests/CoachVoiceGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+MetricVerdict.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+MetricVerdict.swift');s=p.read_text();o='erholung\", \"trugbild';assert s.count(o)==1;p.write_text(s.replace(o,'zzq\", \"trugbild'))"
mutate "certainty_fi_score_copy" "EmuquTests/CoachVoiceGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+GuardGroupings.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+GuardGroupings.swift');s=p.read_text();o='(?:selv[äa]sti|ehdottomasti|varmasti)';assert s.count(o)==1;p.write_text(s.replace(o,'(?:zzq)'))"
mutate "certainty_ru_explicitly" "EmuquTests/CoachVoiceGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+GuardGroupings.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+GuardGroupings.swift');s=p.read_text();o='(?:явно|определённо|определенно|несомненно)';assert s.count(o)==1;p.write_text(s.replace(o,'(?:zzq)'))"
mutate "cure_de_heal" "EmuquTests/CoachVoiceGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+ClinicalClaims.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+ClinicalClaims.swift');s=p.read_text();o='heilmittel';assert s.count(o)==1;p.write_text(s.replace(o,'heilen|heilmittel'))"
mutate "prescription_en_pace" "EmuquTests/CoachVoiceGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+ClinicalClaims.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+ClinicalClaims.swift');s=p.read_text();o='(?:pace|workout|session|intensity';assert s.count(o)==1;p.write_text(s.replace(o,'(?:zzq|workout|session|intensity'))"
mutate "prescription_nl_instructions" "EmuquTests/CoachVoiceGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+ClinicalClaims.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+ClinicalClaims.swift');s=p.read_text();o='(?:arts|dokter|huisarts)s?voorschrift';assert s.count(o)==1;p.write_text(s.replace(o,'voorschrift'))"

mutate "pulled_fuller_live_backup_not_saved" "EmuquTests/FullerCopyDecisionTests" "Emuqu/Sources/Services/SessionRecoveryService.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService.swift');s=p.read_text();o='guard FullerCopy.covers(local, beats) else { return .save }';assert s.count(o)==1;p.write_text(s.replace(o,'guard FullerCopy.covers(local, 0) else { return .save }'))"
mutate "archived_fragment_retires_fuller_backup" "EmuquTests/FullerCopyDecisionTests" "Emuqu/Sources/Services/SessionRecoveryService.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService.swift');s=p.read_text();o='if FullerCopy.covers(night, beats) { return .retire }';assert s.count(o)==1;p.write_text(s.replace(o,'if FullerCopy.covers(night, 0) { return .retire }'))"
mutate "fuller_copy_rule_strict" "EmuquTests/FullerCopyDecisionTests" "Emuqu/Sources/Storage/FullerCopy.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/FullerCopy.swift');s=p.read_text();o='return kept >= dropped';assert s.count(o)==1;p.write_text(s.replace(o,'return kept > dropped'))"
mutate "upload_overwrites_unseen_version" "EmuquTests/FullerCopyDecisionTests" "Emuqu/Sources/Storage/CloudKitSessionFreshness.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudKitSessionFreshness.swift');s=p.read_text();o='return serverVersion != heldVersion';assert s.count(o)==1;p.write_text(s.replace(o,'return serverVersion == heldVersion'))"
mutate "pull_skips_older_copy_under_pending_upload" "EmuquTests/FullerCopyDecisionTests" "Emuqu/Sources/Storage/CloudKitSessionFreshness.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudKitSessionFreshness.swift');s=p.read_text();o='return heldVersion != nil || pendingUpload';assert s.count(o)==1;p.write_text(s.replace(o,'return heldVersion != nil'))"
mutate "pull_drops_older_copys_beats" "EmuquTests/FullerCopyDecisionTests" "Emuqu/Sources/Storage/CloudKitSessionFreshness.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudKitSessionFreshness.swift');s=p.read_text();o='guard keepingBeatsOnlyHere(remote, in: &merged) else { return }';assert s.count(o)==1;p.write_text(s.replace(o,'guard keepingBeatsOnlyHere(session, in: &merged) else { return }'))"
mutate "recovery_overwrites_fuller_archived_copy" "EmuquTests/LostSessionRecoveryTests" "Emuqu/Sources/Services/SessionRecoveryService+Backup.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService+Backup.swift');s=p.read_text();o='if let stored = keptArchivedCopy(over: data, sessionId: sessionId) { return stored }';assert s.count(o)==1;p.write_text(s.replace(o,'if let stored = keptArchivedCopy(over: data, sessionId: UUID()) { return stored }'))"
mutate "live_backup_start_dropped" "EmuquTests/SourceTimeTests" "Emuqu/Sources/Storage/LiveBackupPayload.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/LiveBackupPayload.swift');s=p.read_text();o='index == 0 ? startMs : nil';assert s.count(o)==1;p.write_text(s.replace(o,'index == -1 ? startMs : nil'))"
mutate "live_backup_restored_by_upload_time" "EmuquTests/SourceTimeTests" "Emuqu/Sources/Models/LiveBackupSummary.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/LiveBackupSummary.swift');s=p.read_text();o='var sessionStart: Date { recordingStart ?? captureDate }';assert s.count(o)==1;p.write_text(s.replace(o,'var sessionStart: Date { captureDate }'))"
mutate "live_backup_upload_drops_start" "EmuquTests/CloudUploadRecordTests" "Emuqu/Sources/Storage/CloudKitLiveBackupManager.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudKitLiveBackupManager.swift');s=p.read_text();o='compressedPoints(points, recordingStart: recordingStart)';assert s.count(o)==1;p.write_text(s.replace(o,'compressedPoints(points, recordingStart: .distantPast)'))"
mutate "append_backup_dated_by_first_write" "EmuquTests/SourceTimeTests" "Emuqu/Sources/Storage/RawRRBackup+AppendWrite.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/RawRRBackup+AppendWrite.swift');s=p.read_text();o='let start = captureDate ?? existingEntry?.captureDate';assert s.count(o)==1;p.write_text(s.replace(o,'let start = existingEntry?.captureDate'))"
mutate "short_pause_dated_after_download" "EmuquTests/SourceTimeTests" "Emuqu/Sources/Collection/CollectorSessionControl+PauseResume.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/CollectorSessionControl+PauseResume.swift');s=p.read_text();o='pausedDate: pausedAt';assert s.count(o)==1;p.write_text(s.replace(o,'pausedDate: Date()'))"
mutate "watch_resume_at_arrival" "EmuquTests/SourceTimeTests" "Emuqu/Sources/Collection/WorkoutRecorder+WatchPause.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutRecorder+WatchPause.swift');s=p.read_text();o='pauseControl.resume(at: resumedAt)';assert s.count(o)==1;p.write_text(s.replace(o,'pauseControl.resume(at: now)'))"
mutate "resume_motion_read_after_tap" "EmuquTests/SourceTimeTests" "Emuqu/Sources/Collection/WorkoutLifecycle.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutLifecycle.swift');s=p.read_text();o='pausedReadings.last { \$0.at <= date }';assert s.count(o)==1;p.write_text(s.replace(o,'pausedReadings.last { \$0.at >= date }'))"
mutate "resume_fixes_not_recounted" "EmuquTests/SourceTimeTests" "Emuqu/Sources/Collection/WorkoutLocationManager.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutLocationManager.swift');s=p.read_text();o='track[\$0].timestamp > resumedAt';assert s.count(o)==1;p.write_text(s.replace(o,'track[\$0].timestamp > Date()'))"
mutate "push_drains_backlog" "EmuquTests/CompletionClaimTests" "Emuqu/Sources/Storage/CloudKitSyncManager+Push.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudKitSyncManager+Push.swift');s=p.read_text();o='for start in stride(from: 0, to: ids.count, by: batchSize) {';assert s.count(o)==1;p.write_text(s.replace(o,'for start in stride(from: 0, to: min(ids.count, batchSize), by: batchSize) {'))"
mutate "sync_completion_needs_no_waiting_uploads" "EmuquTests/CompletionClaimTests" "Emuqu/Sources/Storage/CloudKitSyncManager+FullSync.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudKitSyncManager+FullSync.swift');s=p.read_text();o='return indexComplete && waitingUploads == 0 ? .upToDate : .incomplete';assert s.count(o)==1;p.write_text(s.replace(o,'return indexComplete ? .upToDate : .incomplete'))"
mutate "up_to_date_label_reads_waiting_uploads" "EmuquTests/CompletionClaimTests" "Emuqu/Sources/Storage/CloudKitSyncManager+Status.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudKitSyncManager+Status.swift');s=p.read_text();o='syncState == .idle && archive.hasCompleteIndex && uploadsWaitingCount == 0';assert s.count(o)==1;p.write_text(s.replace(o,'syncState == .idle && archive.hasCompleteIndex'))"
mutate "quarantined_not_waiting" "EmuquTests/CompletionClaimTests" "Emuqu/Sources/Storage/CloudKitSyncManager+Status.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudKitSyncManager+Status.swift');s=p.read_text();o='.subtracting(state.quarantinedSessionIds)';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "archive_migrations_wait_for_the_index" "EmuquTests/CompletionClaimTests" "Emuqu/Sources/Storage/ArchiveMigrations.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/ArchiveMigrations.swift');s=p.read_text();o='guard archive.hasCompleteIndex else {';assert s.count(o)==1;p.write_text(s.replace(o,'guard archive.hasCompleteIndex || !archive.hasCompleteIndex else {'))"
mutate "training_repair_counts_errors" "EmuquTests/CompletionClaimTests" "Emuqu/Sources/Services/ReanalysisService+Sleep.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/ReanalysisService+Sleep.swift');s=p.read_text();o='unanswered == 0 && errors == 0 && !stoppedEarly';assert s.count(o)==1;p.write_text(s.replace(o,'unanswered == 0 && !stoppedEarly'))"
mutate "segment_cumulative_skips_joins" "EmuquTests/TrackSegmentsTests" "Emuqu/Sources/Analysis/TrackSegments.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/TrackSegments.swift');s=p.read_text();o='if index > 0, !breaks.contains(index) { along +=';assert s.count(o)==1;p.write_text(s.replace(o,'if index > 0, breaks.contains(index) || true { along +='))"
mutate "gpx_parser_records_segment_starts" "EmuquTests/TrackSegmentsTests" "Emuqu/Sources/Analysis/GPXImporter.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/GPXImporter.swift');s=p.read_text();o='{ trackSegmentStarts.append(trackPoints.count) }';assert s.count(o)==1;p.write_text(s.replace(o,'{ _ = trackPoints.count }'))"
mutate "imported_join_is_a_pause" "EmuquTests/TrackSegmentsTests" "Emuqu/Sources/Import/ImportedWorkoutBuilder.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/ImportedWorkoutBuilder.swift');s=p.read_text();o='let pauses = breakPauses(of: ordered)';assert s.count(o)==1;p.write_text(s.replace(o,'let pauses: [WorkoutPauseSpan] = []'))"
mutate "imported_workout_stores_segment_starts" "EmuquTests/TrackSegmentsTests" "Emuqu/Sources/Import/ImportedWorkoutBuilder.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/ImportedWorkoutBuilder.swift');s=p.read_text();o='let starts = TrackSegments.starts(track.segmentStarts, count: track.track.count)';assert s.count(o)==1;p.write_text(s.replace(o,'let starts = TrackSegments.starts([], count: track.track.count)'))"
mutate "analyzer_leaves_out_break_steps" "EmuquTests/TrackSegmentsTests" "Emuqu/Sources/Analysis/WorkoutAnalyzer.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/WorkoutAnalyzer.swift');s=p.read_text();o='paused.contains(i) || breaks.contains(i)';assert s.count(o)==1;p.write_text(s.replace(o,'paused.contains(i)'))"
mutate "gpx_export_writes_each_trkseg" "EmuquTests/TrackSegmentsTests" "Emuqu/Sources/Analysis/GPXExporter.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/GPXExporter.swift');s=p.read_text();o='TrackSegments.split(timed, starts: metadata?.gpsSegmentStarts(count: timed.count))';assert s.count(o)==1;p.write_text(s.replace(o,'[timed]'))"
mutate "tcx_export_opens_a_track_per_segment" "EmuquTests/TrackSegmentsTests" "Emuqu/Sources/Analysis/TCXExporter.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/TCXExporter.swift');s=p.read_text();o='if starts.contains(idx) {';assert s.count(o)==1;p.write_text(s.replace(o,'if starts.contains(-1) {'))"
mutate "pause_windows_break_overlapping_steps" "EmuquTests/TrackSegmentsTests" "Emuqu/Sources/Analysis/TrackSegments.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/TrackSegments.swift');s=p.read_text();o='\$0.lowerBound < to && \$0.upperBound > from';assert s.count(o)==1;p.write_text(s.replace(o,'\$0.lowerBound < from && \$0.upperBound > to'))"
mutate "route_totals_skip_joins" "EmuquTests/TrackSegmentsTests" "Emuqu/Sources/Models/Route.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/Route.swift');s=p.read_text();o='let starts = TrackSegments.starts(segmentStarts, count: track.count)';assert s.count(o)==1;p.write_text(s.replace(o,'let starts = TrackSegments.starts([], count: track.count)'))"
mutate "place_history_splits_by_segment" "EmuquTests/TrackSegmentsTests" "Emuqu/Sources/Collection/PlaceHistory.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/PlaceHistory.swift');s=p.read_text();o='let starts = session.workoutMetadata?.gpsSegmentStarts(count: whole.points.count)';assert s.count(o)==1;p.write_text(s.replace(o,'let starts: [Int]? = nil'))"
mutate "elevation_chart_distance_skips_joins" "EmuquTests/TrackSegmentsTests" "Emuqu/Sources/Views/WorkoutStatsCards+ElevationCard.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Views/WorkoutStatsCards+ElevationCard.swift');s=p.read_text();o='let along = TrackSegments.cumulativeMeters(track, starts: starts)';assert s.count(o)==1;p.write_text(s.replace(o,'let along = TrackSegments.cumulativeMeters(track, starts: [])'))"
mutate "local_pace_stays_in_its_segment" "EmuquTests/TrackSegmentsTests" "Emuqu/Sources/Collection/WorkoutGeometry.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutGeometry.swift');s=p.read_text();o='let hi = min(segment.upperBound - 1, closestIdx + 5)';assert s.count(o)==1;p.write_text(s.replace(o,'let hi = min(track.count - 1, closestIdx + 5)'))"
mutate "alignment_distance_skips_joins" "EmuquTests/TrackSegmentsTests" "Emuqu/Sources/Analysis/TrackSampleAlignment.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/TrackSampleAlignment.swift');s=p.read_text();o='TrackSegments.cumulativeMeters(track, starts: starts)';assert s.count(o)==1;p.write_text(s.replace(o,'TrackSegments.cumulativeMeters(track, starts: [])'))"
mutate "beat_consistency_pairs_stop_at_breaks" "EmuquTests/TrackSegmentsTests" "Emuqu/Sources/Analysis/BeatConsistency.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/BeatConsistency.swift');s=p.read_text();o='\$0 == i - 1 && !TimeDomainAnalyzer.isRecordingBreak(between: rr[\$0], and: point)';assert s.count(o)==1;p.write_text(s.replace(o,'\$0 == i - 1'))"
mutate "poincare_pairs_stop_at_breaks" "EmuquTests/TrackSegmentsTests" "Emuqu/Sources/Views/MorningResultsCharts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Views/MorningResultsCharts.swift');s=p.read_text();o='!TimeDomainAnalyzer.isRecordingBreak(between: series.points[i], and: series.points[i + 1]) else { return nil }';assert s.count(o)==1;p.write_text(s.replace(o,'true else { return nil }'))"
mutate "spectra_read_the_longest_unbroken_stretch" "EmuquTests/TrackSegmentsTests" "Emuqu/Sources/Analysis/TimeDomainAnalysis.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/TimeDomainAnalysis.swift');s=p.read_text();o='.map { \$0 ..< \$1 }.max { \$0.count < \$1.count } ?? clamped';assert s.count(o)==1;p.write_text(s.replace(o,'.map { \$0 ..< \$1 }.first ?? clamped'))"
mutate "chart_runs_split_at_holes" "EmuquTests/TrackSegmentsTests" "Emuqu/Sources/Analysis/TrackSegments.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/TrackSegments.swift');s=p.read_text();o='xs[index] - xs[index - 1] > maxGap';assert s.count(o)==1;p.write_text(s.replace(o,'xs[index] - xs[index - 1] > .infinity'))"
mutate "rr_waveform_runs_split_at_breaks" "EmuquTests/TrackSegmentsTests" "Emuqu/Sources/Views/HRVDetailV2View+Charts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Views/HRVDetailV2View+Charts.swift');s=p.read_text();o='{ run += 1 }';assert s.count(o)==1;p.write_text(s.replace(o,'{ run += 0 }'))"
mutate "recovery_parent_clock_ignored" "EmuquTests/RecoveryCompletenessTests" "Emuqu/Sources/Services/SessionRecoveryService.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService.swift');s=p.read_text();o='if childStart <= parentStart.addingTimeInterval(RecoveryConstants.parentClockTolerance) { return true }';assert s.count(o)==1;p.write_text(s.replace(o,'if childStart < parentStart { return true }'))"
mutate "recovery_parent_prefix_ignored" "EmuquTests/RecoveryCompletenessTests" "Emuqu/Sources/Services/SessionRecoveryService.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService.swift');s=p.read_text();o='return beginsWithParent(childPoints, parentPoints: parentSeries.points)';assert s.count(o)==1;p.write_text(s.replace(o,'return false'))"
mutate "merge_repair_doubles_parent" "EmuquTests/RecoveryCompletenessTests" "Emuqu/Sources/Collection/SessionRecoveryCoordinator+MergeRepair.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/SessionRecoveryCoordinator+MergeRepair.swift');s=p.read_text();o='&& !SessionRecoveryService.beginsWithParent(childSeries.points, parentPoints: parentSeries.points)';assert s.count(o)==1;p.write_text(s.replace(o,'&& true'))"
mutate "backup_part_read_swallowed" "EmuquTests/RecoveryCompletenessTests" "Emuqu/Sources/Storage/RawRRBackup+AppendRead.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/RawRRBackup+AppendRead.swift');s=p.read_text();o='for point in try readPointLines(at: url, sessionId: sessionId, decoder: decoder) {';assert s.count(o)==1;p.write_text(s.replace(o,'for point in (try? readPointLines(at: url, sessionId: sessionId, decoder: decoder)) ?? [] {'))"
mutate "export_over_partial_index" "EmuquTests/RecoveryCompletenessTests" "Emuqu/Sources/Export/HistoryExportGate.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Export/HistoryExportGate.swift');s=p.read_text();o='indexComplete ? nil : unreadableHistory';assert s.count(o)==1;p.write_text(s.replace(o,'nil'))"
mutate "resume_holds_saved_night_paused" "EmuquTests/RecoveryCompletenessTests" "Emuqu/Sources/Collection/SessionRecoveryCoordinator+PausedRestore.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/SessionRecoveryCoordinator+PausedRestore.swift');s=p.read_text();o='guard session.state == .paused else {';assert s.count(o)==1;p.write_text(s.replace(o,'guard session.state != .failed else {'))"
mutate "save_leaves_kept_paused_night_unshown" "EmuquTests/RecoveryCompletenessTests" "Emuqu/Sources/Collection/SessionRecoveryCoordinator+BackupRecovery.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/SessionRecoveryCoordinator+BackupRecovery.swift');s=p.read_text();o='if let session, session.state == .paused { await holdKeptPausedNight(session) }';assert s.count(o)==1;p.write_text(s.replace(o,'if let session, session.state == .failed { await holdKeptPausedNight(session) }'))"
mutate "stranded_backup_any_count" "EmuquTests/RecoveryCompletenessTests" "Emuqu/Sources/Services/SessionRecoveryService+Backup.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService+Backup.swift');s=p.read_text();o='}.count >= RecoveryConstants.minRecoverableBeatCount';assert s.count(o)==1;p.write_text(s.replace(o,'}.count >= 0'))"
mutate "stranded_backup_left_unarchived" "EmuquTests/RecoveryCompletenessTests" "Emuqu/Sources/Services/SessionRecoveryService+Backup.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService+Backup.swift');s=p.read_text();o='rawBackup.markAsArchived(backupId)';assert s.count(o)==1;p.write_text(s.replace(o,'_ = backupId'))"
mutate "running_upload_counted_failed" "EmuquTests/RecoveryCompletenessTests" "Emuqu/Sources/Storage/CloudKitSyncManager+Status.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudKitSyncManager+Status.swift');s=p.read_text();o='(state.uploadFailureCounts[\$0] ?? 0) > 0';assert s.count(o)==1;p.write_text(s.replace(o,'(state.uploadFailureCounts[\$0] ?? 0) >= 0'))"
mutate "recordingRunsCountsBreaks" "EmuquTests/RecordingBreakLeftoversTests" "Emuqu/Sources/Analysis/TimeDomainAnalysis.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/TimeDomainAnalysis.swift');s=p.read_text();o='while next < breaks.count, breaks[next] <= index {';assert s.count(o)==1;p.write_text(s.replace(o,'while next < breaks.count, breaks[next] < 0 {'))"
mutate "morningTachogramSplitsAtBreak" "EmuquTests/RecordingBreakLeftoversTests" "Emuqu/Sources/Views/MorningResultsCharts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Views/MorningResultsCharts.swift');s=p.read_text();o='return (rrValues, TimeDomainAnalyzer.recordingRuns(of: Array(window), in: series.points))';assert s.count(o)==1;p.write_text(s.replace(o,'return (rrValues, rrValues.map { _ in 0 })'))"
mutate "morningHRTraceSplitsAtBreak" "EmuquTests/RecordingBreakLeftoversTests" "Emuqu/Sources/Views/MorningResultsCharts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Views/MorningResultsCharts.swift');s=p.read_text();o='runs: TimeDomainAnalyzer.recordingRuns(of: kept, in: series.points)';assert s.count(o)==1;p.write_text(s.replace(o,'runs: kept.map { _ in 0 }'))"
mutate "tracePathsLiftPenBetweenRuns" "EmuquTests/RecordingBreakLeftoversTests" "Emuqu/Sources/Views/MorningResultsCharts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Views/MorningResultsCharts.swift');s=p.read_text();o='for run in SeriesRuns.split(points, runs: runs) {';assert s.count(o)==1;p.write_text(s.replace(o,'for run in [points] {'))"
mutate "reportTachogramSplitsAtBreak" "EmuquTests/RecordingBreakLeftoversTests" "Emuqu/Sources/Export/ReportSectionRenderer+Charts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Export/ReportSectionRenderer+Charts.swift');s=p.read_text();o='let runs = TimeDomainAnalyzer.recordingRuns(of: indices, in: series.points)';assert s.count(o)==1;p.write_text(s.replace(o,'let runs = indices.map { _ in 0 }'))"
mutate "overnightPolarHRSplitsAtBreak" "EmuquTests/RecordingBreakLeftoversTests" "Emuqu/Sources/Views/OvernightChartComponents.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Views/OvernightChartComponents.swift');s=p.read_text();o='return SeriesRuns.split(samples, runs: runs)';assert s.count(o)==1;p.write_text(s.replace(o,'return [samples]'))"
mutate "recordingCSVWritesWallClock" "EmuquTests/RecordingBreakLeftoversTests" "Emuqu/Sources/Import/RRDataImporter+Timeline.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/RRDataImporter+Timeline.swift');s=p.read_text();o='point.wallClockMs.map(String.init)';assert s.count(o)==1;p.write_text(s.replace(o,'Optional<Int64>.none.map(String.init)'))"
mutate "createSessionKeepsStatedTimeline" "EmuquTests/RecordingBreakLeftoversTests" "Emuqu/Sources/Import/RRDataImporter.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/RRDataImporter.swift');s=p.read_text();o='let points = result.timeline ?? Self.endToEnd(result.rrIntervals)';assert s.count(o)==1;p.write_text(s.replace(o,'let points = Self.endToEnd(result.rrIntervals)'))"
mutate "archiveRRExportWritesWallClock" "EmuquTests/RecordingBreakLeftoversTests" "Emuqu/Sources/Views/ExportAndArchiveViews.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Views/ExportAndArchiveViews.swift');s=p.read_text();o='point.wallClockMs.map(String.init)';assert s.count(o)==1;p.write_text(s.replace(o,'Optional<Int64>.none.map(String.init)'))"
mutate "archiveRRImportKeepsWallClock" "EmuquTests/RecordingBreakLeftoversTests" "Emuqu/Sources/Import/RRDataImporter+FlowHRV.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/RRDataImporter+FlowHRV.swift');s=p.read_text();o='wallClockMs: sessionData.wallClock(at: i)';assert s.count(o)==1;p.write_text(s.replace(o,'wallClockMs: nil'))"
mutate "watchStrapBeatsEndAtOwnTime" "EmuquTests/RecordingBreakLeftoversTests" "Emuqu/Sources/Collection/WatchRoutedBeats.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WatchRoutedBeats.swift');s=p.read_text();o='end -= rr';assert s.count(o)==1;p.write_text(s.replace(o,'end -= 0'))"
mutate "watchBeatNeverStartsBeforePrevious" "EmuquTests/RecordingBreakLeftoversTests" "Emuqu/Sources/Collection/WatchRoutedBeats.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WatchRoutedBeats.swift');s=p.read_text();o='let start = max(Int64((beat.endEpochMs - beat.rrMillis).rounded()), lastEnd)';assert s.count(o)==1;p.write_text(s.replace(o,'let start = Int64((beat.endEpochMs - beat.rrMillis).rounded())'))"
mutate "climbsSearchedPerSegment" "EmuquTests/RecordingBreakLeftoversTests" "Emuqu/Sources/Models/Route.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/Route.swift');s=p.read_text();o='return TrackSegments.ranges(count: track.count, starts: starts).flatMap { range -> [Climb] in';assert s.count(o)==1;p.write_text(s.replace(o,'return TrackSegments.ranges(count: track.count, starts: []).flatMap { range -> [Climb] in'))"
mutate "savedRouteSegmentsFollowDirection" "EmuquTests/RecordingBreakLeftoversTests" "Emuqu/Sources/Services/SavedRouteStepBuilder.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SavedRouteStepBuilder.swift');s=p.read_text();o='let starts = direction == .forward ? forwardStarts : ';assert s.count(o)==1;p.write_text(s.replace(o,'let starts = direction != .forward ? forwardStarts : '))"
mutate "liveTurnsSkipJoins" "EmuquTests/RecordingBreakLeftoversTests" "Emuqu/Sources/Collection/WorkoutAIContextBuilder+Route.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutAIContextBuilder+Route.swift');s=p.read_text();o='route.segmentStart(in: (i + 1) ... step.endIdx)';assert s.count(o)==1;p.write_text(s.replace(o,'route.segmentStart(in: (i + 1) ... i + 1)'))"
mutate "adjacentBeatHonoursRemovedMark" "EmuquTests/RecordingBreakLeftoversTests" "Emuqu/Sources/Analysis/TimeDomainAnalysis.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/TimeDomainAnalysis.swift');s=p.read_text();o='!next.isAfterRemovedBeat && !isRecordingBreak(between: previous, and: next)';assert s.count(o)==1;p.write_text(s.replace(o,'!isRecordingBreak(between: previous, and: next)'))"
mutate "notAdjacentIncludesRemovedBeats" "EmuquTests/RecordingBreakLeftoversTests" "Emuqu/Sources/Analysis/TimeDomainAnalysis.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/TimeDomainAnalysis.swift');s=p.read_text();o='beatsAfterRecordingBreak(in: points, range: range).union(beatsAfterRemovedBeat(in: points, range: range))';assert s.count(o)==1;p.write_text(s.replace(o,'beatsAfterRecordingBreak(in: points, range: range)'))"
mutate "cleanWindowAdjacencySkipsRemovedBeat" "EmuquTests/RecordingBreakLeftoversTests" "Emuqu/Sources/Analysis/TimeDomainAnalysis.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/TimeDomainAnalysis.swift');s=p.read_text();o=' && !afterRemovedBeat.contains(indices[k])';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "cleanWindowCarriesRemovedBeats" "EmuquTests/RecordingBreakLeftoversTests" "Emuqu/Sources/Analysis/TimeDomainAnalysis.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/TimeDomainAnalysis.swift');s=p.read_text();o='afterRemovedBeat: beatsAfterRemovedBeat(in: series.points, range: range)';assert s.count(o)==1;p.write_text(s.replace(o,'afterRemovedBeat: []'))"
mutate "beatConsistencySkipsRemovedBeat" "EmuquTests/RecordingBreakLeftoversTests" "Emuqu/Sources/Analysis/BeatConsistency.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/BeatConsistency.swift');s=p.read_text();o=' && !point.isAfterRemovedBeat } ?? false)';assert s.count(o)==1;p.write_text(s.replace(o,' } ?? false)'))"
mutate "poincareSkipsRemovedBeat" "EmuquTests/RecordingBreakLeftoversTests" "Emuqu/Sources/Views/MorningResultsCharts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Views/MorningResultsCharts.swift');s=p.read_text();o='!series.points[i + 1].isAfterRemovedBeat,';assert s.count(o)==1;p.write_text(s.replace(o,'true,'))"
mutate "windowSelectionSkipsRemovedBeat" "EmuquTests/RecordingBreakLeftoversTests" "Emuqu/Sources/Analysis/WindowSelector+Evaluation.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/WindowSelector+Evaluation.swift');s=p.read_text();o='breaks: breaks.union(removed))';assert s.count(o)==1;p.write_text(s.replace(o,'breaks: breaks)'))"
mutate "sleepVariabilitySkipsRemovedBeat" "EmuquTests/RecordingBreakLeftoversTests" "Emuqu/Sources/Analysis/HRVSleepStageClassifier.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/HRVSleepStageClassifier.swift');s=p.read_text();o=' && !points[indices[k]].isAfterRemovedBeat';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "retimedKeepsRemovedMark" "EmuquTests/RecordingBreakLeftoversTests" "Emuqu/Sources/Models/RRPoint.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/RRPoint.swift');s=p.read_text();o='hr: hr, followsRemovedBeat: isAfterRemovedBeat)';assert s.count(o)==1;p.write_text(s.replace(o,'hr: hr)'))"
mutate "removedMarkEncodedOnlyWhenSet" "EmuquTests/RecordingBreakLeftoversTests" "Emuqu/Sources/Models/RRPoint.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/RRPoint.swift');s=p.read_text();o='self.followsRemovedBeat = followsRemovedBeat ? true : nil';assert s.count(o)==1;p.write_text(s.replace(o,'self.followsRemovedBeat = followsRemovedBeat'))"
mutate "memoryPullMarksRemovedBeat" "EmuquTests/RecordingBreakLeftoversTests" "Emuqu/Sources/Collection/StrapPPIFilter.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapPPIFilter.swift');s=p.read_text();o='removedSinceLastKept && !kept.isEmpty';assert s.count(o)==1;p.write_text(s.replace(o,'false'))"
mutate "livePPIMarksRemovedBeat" "EmuquTests/WorkoutStrapOwnershipTests" "Emuqu/Sources/Collection/StrapStreamSession.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapStreamSession.swift');s=p.read_text();o='                ppiRemovedSinceLastBeat = true';assert s.count(o)==1;p.write_text(s.replace(o,'                ppiRemovedSinceLastBeat = false'))"
mutate "rrExportsWriteRemovedMark" "EmuquTests/RecordingBreakLeftoversTests" "Emuqu/Sources/Import/RRDataImporter+Timeline.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/RRDataImporter+Timeline.swift');s=p.read_text();o='point.isAfterRemovedBeat ? ';assert s.count(o)==1;p.write_text(s.replace(o,'point.isAfterRemovedBeat && false ? '))"
mutate "recordingImportReadsRemovedMark" "EmuquTests/RecordingBreakLeftoversTests" "Emuqu/Sources/Import/RRDataImporter+Timeline.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/RRDataImporter+Timeline.swift');s=p.read_text();o='return RRPoint(t_ms: t, rr_ms: rr, wallClockMs: wall, followsRemovedBeat: removed)';assert s.count(o)==1;p.write_text(s.replace(o,'return RRPoint(t_ms: t, rr_ms: rr, wallClockMs: wall, followsRemovedBeat: false)'))"
mutate "archiveImportReadsRemovedMark" "EmuquTests/RecordingBreakLeftoversTests" "Emuqu/Sources/Import/RRDataImporter+FlowHRV.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/RRDataImporter+FlowHRV.swift');s=p.read_text();o='followsRemovedBeat: sessionData.followsRemovedBeat(at: i)';assert s.count(o)==1;p.write_text(s.replace(o,'followsRemovedBeat: false'))"
mutate "mergeKeepsRemovedMark" "EmuquTests/RecordingBreakLeftoversTests" "Emuqu/Sources/Collection/WorkoutRRMerge.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutRRMerge.swift');s=p.read_text();o='return point.retimed(t_ms: clock, wallClockMs: point.wallClockMs)';assert s.count(o)==1;p.write_text(s.replace(o,'return RRPoint(t_ms: clock, rr_ms: point.rr_ms, wallClockMs: point.wallClockMs, hr: point.hr)'))"
mutate "statedTimelineReadsWallClock" "EmuquTests/RecordingBreakLeftoversTests" "Emuqu/Sources/Import/RRDataImporter+Timeline.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/RRDataImporter+Timeline.swift');s=p.read_text();o='wallClockMs: wall, followsRemovedBeat: removed)';assert s.count(o)==1;p.write_text(s.replace(o,'wallClockMs: nil, followsRemovedBeat: removed)'))"
mutate "beat_copies_matched_like_with_like" "EmuquTests/BeatTimelineTests" "Emuqu/Sources/Collection/DataSourceSelector.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/DataSourceSelector.swift');s=p.read_text();o='abs(lhsWall - rhsWall) < duplicateToleranceMs';assert s.count(o)==1;p.write_text(s.replace(o,'abs(lhsWall - rhsWall) < 0'))"
mutate "composite_coverage_on_real_clock" "EmuquTests/BeatTimelineTests" "Emuqu/Sources/Collection/DataSourceSelector.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/DataSourceSelector.swift');s=p.read_text();o='guard beat.timeMs >= first.timeMs, beat.timeMs < endMs else { return true }';assert s.count(o)==1;p.write_text(s.replace(o,'guard beat.timeMs >= first.point.t_ms, beat.timeMs < endMs - (last.timeMs - last.point.t_ms) else { return true }'))"
mutate "merge_sets_real_start" "EmuquTests/BeatTimelineTests" "Emuqu/Sources/Collection/DataSourceSelector.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/DataSourceSelector.swift');s=p.read_text();o='interleaved(primary, secondary).map { \$0.point.retimed(t_ms: \$0.timeMs, wallClockMs: \$0.point.wallClockMs) }';assert s.count(o)==1;p.write_text(s.replace(o,'interleaved(primary, secondary).map { \$0.point.retimed(t_ms: \$0.point.wallClockMs ?? \$0.timeMs, wallClockMs: \$0.point.wallClockMs) }'))"
mutate "arrival_clock_not_read_as_starts" "EmuquTests/BeatTimelineTests" "Emuqu/Sources/Models/BeatTimeline.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/BeatTimeline.swift');s=p.read_text();o='return after - before >= Int64(previous.rr_ms) - startClockSlackMs';assert s.count(o)==1;p.write_text(s.replace(o,'return after - before >= 0'))"
mutate "rejected_time_not_unreceived" "EmuquTests/BeatTimelineTests" "Emuqu/Sources/Models/BeatTimeline.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/BeatTimeline.swift');s=p.read_text();o='.filter { !points[\$0].isAfterRemovedBeat }';assert s.count(o)==1;p.write_text(s.replace(o,'.filter { _ in true }'))"
mutate "spectrum_on_real_clock" "EmuquTests/BeatTimelineTests" "Emuqu/Sources/Analysis/FrequencyDomainAnalysis.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/FrequencyDomainAnalysis.swift');s=p.read_text();o='let beatTimes = BeatTimeline.ms(series.points, in: range)';assert s.count(o)==1;p.write_text(s.replace(o,'let beatTimes = series.points[range].map { \$0.t_ms }'))"
mutate "respiration_on_real_clock" "EmuquTests/BeatTimelineTests" "Emuqu/Sources/Analysis/HRVAnalysisPipeline+Metrics.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/HRVAnalysisPipeline+Metrics.swift');s=p.read_text();o='let beatTimes = BeatTimeline.ms(series.points, in: windowStart ..< windowEnd)';assert s.count(o)==1;p.write_text(s.replace(o,'let beatTimes = series.points[windowStart ..< windowEnd].map { \$0.t_ms }'))"
mutate "dfa_counts_sensor_removed_beats" "EmuquTests/BeatTimelineTests" "Emuqu/Sources/Analysis/TimeDomainAnalysis.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/TimeDomainAnalysis.swift');s=p.read_text();o='removedBeatCounts: removedBeatCounts(in: series.points, range: range)';assert s.count(o)==1;p.write_text(s.replace(o,'removedBeatCounts: [:]'))"
mutate "window_dfa_counts_sensor_removed_beats" "EmuquTests/BeatTimelineTests" "Emuqu/Sources/Analysis/WindowSelector+Evaluation.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/WindowSelector+Evaluation.swift');s=p.read_text();o='removedBeatCounts: TimeDomainAnalyzer.removedBeatCounts(in: series.points, range: range)';assert s.count(o)==1;p.write_text(s.replace(o,'removedBeatCounts: [:]'))"
mutate "timeline_import_allows_batch_ties" "EmuquTests/BeatTimelineTests" "Emuqu/Sources/Import/RRDataImporter+Timeline.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/RRDataImporter+Timeline.swift');s=p.read_text();o='previous.ms < next.ms || (previous.ms == next.ms';assert s.count(o)==1;p.write_text(s.replace(o,'previous.ms < next.ms || (previous.ms < next.ms'))"
mutate "timeline_import_spreads_batch_ties" "EmuquTests/BeatTimelineTests" "Emuqu/Sources/Import/RRDataImporter+Timeline.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/RRDataImporter+Timeline.swift');s=p.read_text();o='return zip(points, BeatTimeline.ms(points)).map { \$0.retimed(t_ms: \$1, wallClockMs: \$0.wallClockMs) }';assert s.count(o)==1;p.write_text(s.replace(o,'return points'))"
mutate "export_import_spreads_batch_ties" "EmuquTests/BeatTimelineTests" "Emuqu/Sources/Import/RRDataImporter+FlowHRV.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/RRDataImporter+FlowHRV.swift');s=p.read_text();o='let points = Self.spreadingSharedTimes(sessionData.timestamps.indices.map { i in';assert s.count(o)==1;p.write_text(s.replace(o,'let points = (sessionData.timestamps.indices.map { i in'))"
mutate "backup_ties_keep_write_order" "EmuquTests/BeatTimelineTests" "Emuqu/Sources/Storage/RawRRBackup+AppendRead.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/RawRRBackup+AppendRead.swift');s=p.read_text();o='(\$0.element.t_ms, \$0.offset) < (\$1.element.t_ms, \$1.offset)';assert s.count(o)==1;p.write_text(s.replace(o,'(\$0.element.t_ms, \$1.offset) < (\$1.element.t_ms, \$0.offset)'))"
mutate "watch_reject_marks_next_beat" "EmuquTests/BeatTimelineTests" "Emuqu/Sources/Collection/WatchRoutedBeats.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WatchRoutedBeats.swift');s=p.read_text();o='placed.append(PlacedWatchBeat(startEpochMs: start, rrMs: rrMs, followsRemovedBeat: removedBefore))';assert s.count(o)==1;p.write_text(s.replace(o,'placed.append(PlacedWatchBeat(startEpochMs: start, rrMs: rrMs, followsRemovedBeat: false))'))"
mutate "watch_reject_keeps_its_time" "EmuquTests/BeatTimelineTests" "Emuqu/Sources/Collection/WatchRoutedBeats.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WatchRoutedBeats.swift');s=p.read_text();o='let rr = removed ? (sent.isFinite && sent > 0 ? sent : 0) : sent';assert s.count(o)==1;p.write_text(s.replace(o,'let rr = removed ? 0 : sent'))"
mutate "workout_sources_interleave_on_real_clock" "EmuquTests/BeatTimelineTests" "Emuqu/Sources/Collection/WorkoutRRMerge.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutRRMerge.swift');s=p.read_text();o='let (phoneTimes, watchTimes) = (BeatTimeline.ms(phone), BeatTimeline.ms(watch))';assert s.count(o)==1;p.write_text(s.replace(o,'let (phoneTimes, watchTimes) = (phone.map { \$0.wallClockMs ?? 0 }, watch.map { \$0.wallClockMs ?? 0 })'))"
mutate "sleep_stage_beats_own_time" "EmuquTests/BeatTimelineTests" "Emuqu/Sources/Analysis/HRVSleepStageClassifier.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/HRVSleepStageClassifier.swift');s=p.read_text();o='zip(rrPoints, BeatTimeline.ms(rrPoints)).map { \$0.retimed(t_ms: \$1, wallClockMs: \$0.wallClockMs) }';assert s.count(o)==1;p.write_text(s.replace(o,'rrPoints.map { \$0.retimed(t_ms: \$0.exportTimeMs, wallClockMs: \$0.wallClockMs) }'))"
mutate "verification_gap_on_real_clock" "EmuquTests/BeatTimelineTests" "Emuqu/Sources/Analysis/Verification.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/Verification.swift');s=p.read_text();o='let times = BeatTimeline.ms(points)';assert s.count(o)==1;p.write_text(s.replace(o,'let times = points.map { \$0.t_ms }'))"
mutate "workout_device_bound_by_real_time" "EmuquTests/BeatTimelineTests" "Emuqu/Sources/Collection/WorkoutRecorder+DeviceFetch.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutRecorder+DeviceFetch.swift');s=p.read_text();o='let timed = Array(zip(devicePoints, BeatTimeline.ms(devicePoints)))';assert s.count(o)==1;p.write_text(s.replace(o,'let timed = Array(zip(devicePoints, devicePoints.map { \$0.t_ms }))'))"
mutate "data_loss_excludes_rejected" "EmuquTests/BeatTimelineTests" "Emuqu/Sources/Models/RRSeries.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/RRSeries.swift');s=p.read_text();o='return Double(BeatTimeline.unreceivedMs(points)) / Double(spanMs) * 100.0';assert s.count(o)==1;p.write_text(s.replace(o,'return Double(spanMs - durationMs) / Double(spanMs) * 100.0'))"
mutate "beat_chart_axis_real_time" "EmuquTests/BeatTimelineTests" "Emuqu/Sources/Views/HRVDetailV2View+Charts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Views/HRVDetailV2View+Charts.swift');s=p.read_text();o='let beatTimes = BeatTimeline.ms(series.points)';assert s.count(o)==1;p.write_text(s.replace(o,'let beatTimes = series.points.map { \$0.t_ms }'))"
mutate "merge_moves_analysis_times" "EmuquTests/BeatTimelineTests" "Emuqu/Sources/Storage/SessionMerger+Rebase.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/SessionMerger+Rebase.swift');s=p.read_text();o='let moved = movedTimes(result, by: beats.movedMs)';assert s.count(o)==1;p.write_text(s.replace(o,'let moved = result'))"
mutate "window_time_floor" "EmuquTests/WindowSpanSufficiencyTests" "Emuqu/Sources/Analysis/WindowSelector+Evaluation.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/WindowSelector+Evaluation.swift');s=p.read_text();o='while Self.spanMs(points, start ..< end) < config.minWindowSpanMs {';assert s.count(o)==1;p.write_text(s.replace(o,'while Self.spanMs(points, start ..< end) < 0 {'))"
mutate "block_ends_at_last_beat_end" "EmuquTests/WindowSpanSufficiencyTests" "Emuqu/Sources/Analysis/WindowSelector+Evaluation.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/WindowSelector+Evaluation.swift');s=p.read_text();o='startMs: firstPoint.t_ms, endMs: lastPoint.endMs,';assert s.count(o)==1;p.write_text(s.replace(o,'startMs: firstPoint.t_ms, endMs: lastPoint.t_ms,'))"
mutate "short_band_beat_fallback" "EmuquTests/WindowSpanSufficiencyTests" "Emuqu/Sources/Analysis/WindowSelector+Evaluation.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/WindowSelector+Evaluation.swift');s=p.read_text();o='&& Self.spanMs(points, grid.bandStart ..< grid.bandEnd) >= config.minWindowSpanMs';assert s.count(o)==1;p.write_text(s.replace(o,'&& Self.spanMs(points, grid.bandStart ..< grid.bandEnd) >= 0'))"
mutate "baseline_gate_shared_span" "EmuquTests/WindowSpanSufficiencyTests" "Emuqu/Sources/Analysis/BaselineTracker+Admission.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/BaselineTracker+Admission.swift');s=p.read_text();o='guard spanMs >= HRVConstants.MinimumDuration.forReliableWindowMs else { return false }';assert s.count(o)==1;p.write_text(s.replace(o,'guard spanMs > HRVConstants.MinimumDuration.forReliableWindowMs else { return false }'))"
mutate "manual_window_time_floor" "EmuquTests/WindowSpanSufficiencyTests" "Emuqu/Sources/Analysis/WindowSelector+ManualWindow.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/WindowSelector+ManualWindow.swift');s=p.read_text();o='let (windowStartIdx, windowEndIdx) = manualTimeFloored(points: points, start: start, end: end)';assert s.count(o)==1;p.write_text(s.replace(o,'let (windowStartIdx, windowEndIdx) = (start, end)'))"
mutate "vitals_baseline_night_floor" "EmuquTests/WindowSpanSufficiencyTests" "Emuqu/Sources/Analysis/VitalsScoring.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/VitalsScoring.swift');s=p.read_text();o='guard nights.count >= BaselineTracker.RecoveryBaselineStats.minimumDays else { return nil }';assert s.count(o)==1;p.write_text(s.replace(o,'guard nights.count >= 1 else { return nil }'))"
mutate "offline_alpha1_span" "EmuquTests/WorkoutSpanSufficiencyTests" "Emuqu/Sources/Analysis/WorkoutAlpha1Reanalyzer.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/WorkoutAlpha1Reanalyzer.swift');s=p.read_text();o='spanSec: Double(last.endMs - first.t_ms) / 1_000,';assert s.count(o)==1;p.write_text(s.replace(o,'spanSec: 120,'))"
mutate "alpha1_full_window_gate" "EmuquTests/WorkoutSpanSufficiencyTests" "Emuqu/Sources/Analysis/LiveDFAAnalyzer.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/LiveDFAAnalyzer.swift');s=p.read_text();o='beats >= minBeats && spanSec >= windowSec - windowSpanSlackSec';assert s.count(o)==1;p.write_text(s.replace(o,'beats >= minBeats'))"
mutate "segment_floor_real_clock" "EmuquTests/WorkoutSpanSufficiencyTests" "Emuqu/Sources/Services/MorningProcessingService+Merging.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/MorningProcessingService+Merging.swift');s=p.read_text();o='BeatTimeline.spanMs(points) >= minimumMergeableMinutes * 60_000';assert s.count(o)==1;p.write_text(s.replace(o,'(points.last?.endMs ?? 0) - (points.first?.t_ms ?? 0) >= minimumMergeableMinutes * 60_000'))"
mutate "hrr_measured_offset" "EmuquTests/WorkoutSpanSufficiencyTests" "Emuqu/Sources/Analysis/HRRCaptureService.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/HRRCaptureService.swift');s=p.read_text();o='max(0, Int(now.timeIntervalSince(stopDate).rounded()))';assert s.count(o)==1;p.write_text(s.replace(o,'max(0, Int(now.timeIntervalSince(stopDate).rounded()) / 60 * 60)'))"
mutate "decoupling_moving_minimum" "EmuquTests/WorkoutSpanSufficiencyTests" "Emuqu/Sources/Analysis/WorkoutAnalyzer.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/WorkoutAnalyzer.swift');s=p.read_text();o='static let decouplingMinimumMovingSeconds = 300';assert s.count(o)==1;p.write_text(s.replace(o,'static let decouplingMinimumMovingSeconds = 200'))"
mutate "live_decoupling_shared_minimum" "EmuquTests/WorkoutLiveTrendsTests" "Emuqu/Sources/Analysis/WorkoutLiveTrends.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/WorkoutLiveTrends.swift');s=p.read_text();o='last.offsetSec >= WorkoutAnalyzer.decouplingMinimumMovingSeconds else';assert s.count(o)==1;p.write_text(s.replace(o,'last.offsetSec >= halfMetricsMinSeconds else'))"
mutate "trailing_rest_in_time" "EmuquTests/WorkoutSpanSufficiencyTests" "Emuqu/Sources/Services/WorkoutRecoveryService.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/WorkoutRecoveryService.swift');s=p.read_text();o='static let minimumTrailingRestMs: Int64 = 60_000';assert s.count(o)==1;p.write_text(s.replace(o,'static let minimumTrailingRestMs: Int64 = 40_000'))"
mutate "spectral_span_fencepost" "EmuquTests/WorkoutSpanSufficiencyTests" "Emuqu/Sources/Analysis/FrequencyDomainAnalysis.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/FrequencyDomainAnalysis.swift');s=p.read_text();o='Double(max(0, sampleCount - 1)) / fs / 60.0';assert s.count(o)==1;p.write_text(s.replace(o,'Double(max(0, sampleCount)) / fs / 60.0'))"
mutate "pick_kept_when_its_beats_removed" "EmuquTests/NightBeatsEditTests" "Emuqu/Sources/Storage/NightBeatsEdit.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/NightBeatsEdit.swift');s=p.read_text();o='return kept >= result.windowEnd - result.windowStart';assert s.count(o)==1;p.write_text(s.replace(o,'return kept >= 0'))"
mutate "span_ignores_beats_tail" "EmuquTests/NightBeatsEditTests" "Emuqu/Sources/Storage/NightBeatsEdit.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/NightBeatsEdit.swift');s=p.read_text();o='session.endDate = newEnd < oldEnd ? min(end, newEnd) : max(end, newEnd)';assert s.count(o)==1;p.write_text(s.replace(o,'session.endDate = end'))"
mutate "beat_edit_keeps_old_flags" "EmuquTests/NightBeatsEditTests" "Emuqu/Sources/Storage/NightBeatsEdit.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/NightBeatsEdit.swift');s=p.read_text();o='        session.artifactFlags = nil\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "fold_asks_no_reanalysis" "EmuquTests/NightBeatsEditTests" "Emuqu/Sources/Storage/ArchiveStore+MergeTarget.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/ArchiveStore+MergeTarget.swift');s=p.read_text();o='if merge.beatsChanged { NightBeatsEdit.requestReanalysis(of: merged, detail: \"a same-night recording was folded in\", scoreBeforeEdit: existing.recoveryScore) }';assert s.count(o)==1;p.write_text(s.replace(o,'if merge.beatsChanged {}'))"
mutate "batch_fold_asks_no_reanalysis" "EmuquTests/NightBeatsEditTests" "Emuqu/Sources/Storage/ArchiveStore+Batch.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/ArchiveStore+Batch.swift');s=p.read_text();o='if merge.beatsChanged { NightBeatsEdit.requestReanalysis(of: existingSession, detail: \"an imported recording was folded in\", scoreBeforeEdit: scoreBeforeEdit) }';assert s.count(o)==1;p.write_text(s.replace(o,'if merge.beatsChanged {}'))"
mutate "merge_always_reports_beats" "EmuquTests/NightBeatsEditTests" "Emuqu/Sources/Storage/SessionMerger.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/SessionMerger.swift');s=p.read_text();o='return (outcome.hasChanges, outcome.rrChange != nil)';assert s.count(o)==1;p.write_text(s.replace(o,'return (outcome.hasChanges, true)'))"
mutate "failed_unlink_not_undone" "EmuquTests/ReanalysisServiceTests" "Emuqu/Sources/Services/ReanalysisService+Sleep.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/ReanalysisService+Sleep.swift');s=p.read_text();o='                try archive.archive(linked, skipSameNightMerge: false, requestingReupload: true)\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "merge_undo_keeps_merged_beats" "EmuquTests/NightBeatsEditTests" "Emuqu/Sources/Collection/SessionRecoveryCoordinator+OvernightAugment.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/SessionRecoveryCoordinator+OvernightAugment.swift');s=p.read_text();o='        stored.rrSeries = before.rrSeries\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "rescore_inputs_ignore_span" "EmuquTests/NightBeatsEditTests" "Emuqu/Sources/Services/RescoreWrite.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/RescoreWrite.swift');s=p.read_text();o='(startDate, endDate) = (session.startDate, session.endDate)';assert s.count(o)==1;p.write_text(s.replace(o,'(startDate, endDate) = (Date.distantPast, nil)'))"
mutate "duration_ignores_stored_active_time" "EmuquTests/WorkoutAccidentalStartTests" "Emuqu/Sources/Models/WorkoutMetadata+PauseClock.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/WorkoutMetadata+PauseClock.swift');s=p.read_text();o='if let activeSeconds, activeSeconds > 0 { return activeSeconds }';assert s.count(o)==1;p.write_text(s.replace(o,'if let activeSeconds, activeSeconds < 0 { return activeSeconds }'))"
mutate "finalize_stores_no_active_time" "EmuquTests/WorkoutAccidentalStartTests" "Emuqu/Sources/Collection/WorkoutFinalizer+SessionSnapshots.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutFinalizer+SessionSnapshots.swift');s=p.read_text();o='        metadata.activeSeconds = activeSeconds\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "watch_ignores_not_saved" "EmuquTests/WatchMessageDecodingTests" "EmuquWatch Watch App/WatchMessageDecoding.swift" "import pathlib;p=pathlib.Path('EmuquWatch Watch App/WatchMessageDecoding.swift');s=p.read_text();o='notSaved: message[';assert s.count(o)==1;p.write_text(s.replace(o,'notSaved: false && message['))"
mutate "accidental_start_ignores_duration" "EmuquTests/WorkoutAccidentalStartTests" "Emuqu/Sources/Collection/WorkoutAccidentalStart.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutAccidentalStart.swift');s=p.read_text();o='guard activeSeconds < WorkoutConstants.accidentalStartMaxActiveSec else { return false }';assert s.count(o)==1;p.write_text(s.replace(o,'guard activeSeconds < .infinity else { return false }'))"
mutate "not_archived_retires_backups" "EmuquTests/WorkoutAccidentalStartTests" "Emuqu/Sources/Collection/WorkoutSessionLifecycle+Save.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutSessionLifecycle+Save.swift');s=p.read_text();o='        guard session.state != .failed else {\n            debugLog(';assert s.count(o)==1;p.write_text(s.replace(o,'        guard session.state != .failed else {\n            retireRedundantBackups(for: session)\n            debugLog('))"
mutate "save_not_archived_saves_nothing" "EmuquTests/WorkoutAccidentalStartTests" "Emuqu/Sources/Collection/WorkoutSessionLifecycle+Save.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutSessionLifecycle+Save.swift');s=p.read_text();o='lifecycle.saveOutcome = archive(session: session)';assert s.count(o)==1;p.write_text(s.replace(o,'lifecycle.saveOutcome = .notArchived'))"
mutate "leaving_accidental_start_keeps_backups" "EmuquTests/WorkoutAccidentalStartTests" "Emuqu/Sources/Collection/WorkoutRecorder+DeviceFetch.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutRecorder+DeviceFetch.swift');s=p.read_text();o='        session.discardNotArchived()\n        lifecycle.finishedSession = nil';assert s.count(o)==1;p.write_text(s.replace(o,'        lifecycle.finishedSession = nil'))"
mutate "summary_blind_to_not_archived" "EmuquTests/WorkoutAccidentalStartTests" "Emuqu/Sources/Views/FitnessPostSummaryView.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Views/FitnessPostSummaryView.swift');s=p.read_text();o='return lifecycle.saveOutcome == .notArchived && lifecycle.finishedSession?.id == initialSession.id';assert s.count(o)==1;p.write_text(s.replace(o,'return lifecycle.saveOutcome == .notSavedYet && lifecycle.finishedSession?.id == initialSession.id'))"
mutate "lost_sessions_deletes_short_backups" "EmuquTests/LostSessionRecoveryTests" "Emuqu/Sources/Services/SessionRecoveryService.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService.swift');s=p.read_text();o='let lost = orphans.compactMap';assert s.count(o)==1;p.write_text(s.replace(o,'for orphan in orphans where (counts[orphan.id] ?? Int.max) < Self.minRecoverableBeatCount { try? rawBackup.discardBackup(orphan.id) }\n        let lost = orphans.compactMap'))"
mutate "trim_ignores_stored_track" "EmuquTests/WorkoutTrimDerivedFieldsTests" "Emuqu/Sources/Services/WorkoutRecoveryService+Streams.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/WorkoutRecoveryService+Streams.swift');s=p.read_text();o='track: overrideTrack?.fixes ?? storedTrack(prepared.existingSession),';assert s.count(o)==1;p.write_text(s.replace(o,'track: overrideTrack?.fixes ?? [],'))"
mutate "carried_samples_cut_on_wall_clock" "EmuquTests/WorkoutTrimDerivedFieldsTests" "Emuqu/Sources/Services/WorkoutRecoveryService+CarryForward.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/WorkoutRecoveryService+CarryForward.swift');s=p.read_text();o='new.activeOffset(forWallClockSeconds: \$0.timeIntervalSince(session.startDate))';assert s.count(o)==1;p.write_text(s.replace(o,'Int(\$0.timeIntervalSince(session.startDate))'))"
mutate "rebuild_ignores_sample_distance" "EmuquTests/WorkoutTrimDerivedFieldsTests" "Emuqu/Sources/Services/WorkoutRecoveryService+Streams.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/WorkoutRecoveryService+Streams.swift');s=p.read_text();o='counted > (metadata.distanceMeters ?? 0) {';assert s.count(o)==1;p.write_text(s.replace(o,'counted < 0 {'))"
mutate "rebuild_drops_sample_power" "EmuquTests/WorkoutTrimDerivedFieldsTests" "Emuqu/Sources/Services/WorkoutRecoveryService+Streams.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/WorkoutRecoveryService+Streams.swift');s=p.read_text();o='applySamplePower(to: &metadata, samples: samples, activeSeconds: activeSeconds, ftp: ftp)';assert s.count(o)==1;p.write_text(s.replace(o,'_ = (samples, ftp)'))"
mutate "trim_refuses_few_beats" "EmuquTests/WorkoutTrimDerivedFieldsTests" "Emuqu/Sources/Collection/SessionRecoveryCoordinator+RecoveredWorkoutReview.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/SessionRecoveryCoordinator+RecoveredWorkoutReview.swift');s=p.read_text();o='        guard archive.store.exists(sessionId) else {';assert s.count(o)==1;p.write_text(s.replace(o,'        guard clipped.count >= 30, archive.store.exists(sessionId) else {'))"
mutate "rebuild_aborts_without_beats" "EmuquTests/WorkoutTrimDerivedFieldsTests" "Emuqu/Sources/Services/WorkoutRecoveryService.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/WorkoutRecoveryService.swift');s=p.read_text();o='overrides.rrPoints == nil {';assert s.count(o)==1;p.write_text(s.replace(o,'overrides.rrPoints?.isEmpty ?? true {'))"
mutate "confirmation_question_spoken_even_if_rewritten" "EmuquTests/VoiceConversationControllerTests" "Emuqu/Sources/Assistant/VoiceConversationController+Speech.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/VoiceConversationController+Speech.swift');s=p.read_text();o='        guarded == text && PhoneticOverrides.stripForDisplay(text) == text';assert s.count(o)==1;p.write_text(s.replace(o,'        !guarded.isEmpty'))"
mutate "confirmation_question_through_scrubbing_speak" "EmuquTests/VoiceConversationControllerTests" "Emuqu/Sources/Assistant/VoiceAudioPipeline+ReplySpeech.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/VoiceAudioPipeline+ReplySpeech.swift');s=p.read_text();o='let line = controller.speakVerbatim(question, voice: WorkoutVoiceCoach.appLanguageVoice())';assert s.count(o)==1;p.write_text(s.replace(o,'let line = controller.speak(question, voice: WorkoutVoiceCoach.appLanguageVoice(), scripted: true)'))"
mutate "device_status_connection_inverted" "EmuquTests/RRCollectorObservableStateTests" "Emuqu/Sources/Collection/CollectorBindings+Observations.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/CollectorBindings+Observations.swift');s=p.read_text();o='bindings.deviceStatus.isDeviceConnected = state == .connected';assert s.count(o)==1;p.write_text(s.replace(o,'bindings.deviceStatus.isDeviceConnected = state != .connected'))"
mutate "device_status_battery_not_forwarded" "EmuquTests/RRCollectorObservableStateTests" "Emuqu/Sources/Collection/CollectorBindings+Observations.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/CollectorBindings+Observations.swift');s=p.read_text();o='bindings.deviceStatus.batteryLevel = level';assert s.count(o)==1;p.write_text(s.replace(o,'bindings.deviceStatus.batteryLevel = level.map { _ in 0 }'))"
mutate "hard_workout_taper_day_one" "EmuquTests/StressAnalysisTests" "Emuqu/Sources/Collection/TrainingLoad.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/TrainingLoad.swift');s=p.read_text();o='if days == 1 { return -1.0 }';assert s.count(o)==1;p.write_text(s.replace(o,'if days == 1 { return -2.0 }'))"
mutate "hard_workout_taper_positive_applied" "EmuquTests/StressAnalysisTests" "Emuqu/Sources/Analysis/StressAnalysis.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/StressAnalysis.swift');s=p.read_text();o='if trainingLoadAdjustment < 0 { score -= trainingLoadAdjustment }';assert s.count(o)==1;p.write_text(s.replace(o,'score -= trainingLoadAdjustment'))"
mutate "recorder_claim_blocks_start" "EmuquTests/RecorderClaimTests" "Emuqu/Sources/Collection/SessionState.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/SessionState.swift');s=p.read_text();o='guard blocksStart(now: now) else { return }';assert s.count(o)==1;p.write_text(s.replace(o,'guard !blocksStart(now: now) else { return }'))"
mutate "recorder_taken_by_another_session" "EmuquTests/RecorderClaimTests" "Emuqu/Sources/Collection/SessionState.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/SessionState.swift');s=p.read_text();o='return current.id != before';assert s.count(o)==1;p.write_text(s.replace(o,'return current.id == before'))"
mutate "acceptance_clears_only_its_own_review" "EmuquTests/RecorderClaimTests" "Emuqu/Sources/Collection/MorningSessionPipeline+Acceptance.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/MorningSessionPipeline+Acceptance.swift');s=p.read_text();o='guard !sessionState.recorderTaken(since: sessionId) else {';assert s.count(o)==1;p.write_text(s.replace(o,'guard !sessionState.recorderTaken(since: sessionState.currentSession?.id) else {'))"
mutate "reject_clears_only_its_own_marker" "EmuquTests/RecorderClaimTests" "Emuqu/Sources/Collection/MorningSessionPipeline+Acceptance.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/MorningSessionPipeline+Acceptance.swift');s=p.read_text();o='if let sessionId { self?.recordingStore.clear(ifItIs: sessionId) } else { self?.recordingStore.clear() }';assert s.count(o)==1;p.write_text(s.replace(o,'self?.recordingStore.clear()'))"
mutate "strap_start_refused_while_claimed" "EmuquTests/RecorderClaimTests" "Emuqu/Sources/Collection/StrapRecordingGuards.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapRecordingGuards.swift');s=p.read_text();o='try sessionState.refuseStartWhileClaimed(starting: what)';assert s.count(o)==1;p.write_text(s.replace(o,'_ = what'))"
mutate "pull_counts_records_awaiting_key" "EmuquTests/CompletionClaimTests" "Emuqu/Sources/Storage/CloudPullCoordinator+RecordImport.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudPullCoordinator+RecordImport.swift');s=p.read_text();o='return RecordOutcome(awaitingKey: 1, unreadId: unread)';assert s.count(o)==1;p.write_text(s.replace(o,'return RecordOutcome(unreadId: unread)'))"
mutate "up_to_date_needs_no_key_wait" "EmuquTests/CompletionClaimTests" "Emuqu/Sources/Storage/CloudKitSyncManager+Status.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudKitSyncManager+Status.swift');s=p.read_text();o=' && recordsAwaitingKeyCount == 0';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "sync_completion_waits_for_keys" "EmuquTests/CompletionClaimTests" "Emuqu/Sources/Storage/CloudKitSyncManager+FullSync.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudKitSyncManager+FullSync.swift');s=p.read_text();o='if awaitingKey > 0, indexComplete, waitingUploads == 0 { return .waitingForKeys(awaitingKey) }';assert s.count(o)==1;p.write_text(s.replace(o,'if awaitingKey < 0, indexComplete, waitingUploads == 0 { return .waitingForKeys(awaitingKey) }'))"
mutate "acknowledge_only_the_deleted_workout" "EmuquTests/WorkoutStrapOwnershipTests" "Emuqu/Sources/Collection/WorkoutRecorder+DeviceFetch.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutRecorder+DeviceFetch.swift');s=p.read_text();o='guard lifecycle.finishedSession?.id == workoutId else {';assert s.count(o)==1;p.write_text(s.replace(o,'guard lifecycle.finishedSession != nil else {'))"
mutate "reanalysis_writes_onto_stored_samples" "EmuquTests/StaleWriteTests" "Emuqu/Sources/Views/FitnessSummaryCards+Rewrites.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Views/FitnessSummaryCards+Rewrites.swift');s=p.read_text();o='stored.workoutMetadata?.samples = WorkoutAlpha1Reanalyzer.applyReadings(current, to: samples)';assert s.count(o)==1;p.write_text(s.replace(o,'stored.workoutMetadata?.samples = WorkoutAlpha1Reanalyzer.applyReadings(current, to: basis.workoutMetadata?.samples ?? samples)'))"
mutate "reanalysis_recomputes_for_other_beats" "EmuquTests/StaleWriteTests" "Emuqu/Sources/Views/FitnessSummaryCards+Rewrites.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Views/FitnessSummaryCards+Rewrites.swift');s=p.read_text();o='? readings : WorkoutAlpha1Reanalyzer.reanalyze(session: stored)';assert s.count(o)==1;p.write_text(s.replace(o,'? readings : readings'))"
mutate "live_backup_delete_keeps_landed_upload" "EmuquTests/StaleWriteTests" "Emuqu/Sources/Storage/CloudKitLiveBackupManager.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudKitLiveBackupManager.swift');s=p.read_text();o='savedNow != savedBefore';assert s.count(o)==1;p.write_text(s.replace(o,'savedNow < savedBefore'))"
mutate "stale_review_save_leaves_review_ids" "EmuquTests/StaleWriteTests" "Emuqu/Sources/Collection/MorningSessionPipeline+Processing.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/MorningSessionPipeline+Processing.swift');s=p.read_text();o='guard !sessionState.recorderTaken(since: finalSession.id) else { return }';assert s.count(o)==1;p.write_text(s.replace(o,'guard !sessionState.recorderTaken(since: sessionState.currentSession?.id) else { return }'))"
mutate "sealed_with_another_key_classified" "EmuquTests/StaleWriteTests" "Emuqu/Sources/Storage/SessionArchive+OrphanFiles.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/SessionArchive+OrphanFiles.swift');s=p.read_text();o='if error is CryptoKitError { return true }';assert s.count(o)==1;p.write_text(s.replace(o,'if error is CryptoKitError { return false }'))"
mutate "sealed_with_another_key_counted" "EmuquTests/StaleWriteTests" "Emuqu/Sources/Storage/SessionArchive+OrphanFiles.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/SessionArchive+OrphanFiles.swift');s=p.read_text();o='if Self.isSealedWithAnotherKey(error) { sealedElsewhere += 1 }';assert s.count(o)==1;p.write_text(s.replace(o,'if Self.isSealedWithAnotherKey(error) { sealedElsewhere += 0 }'))"
mutate "keyring_primary_is_original_account" "EmuquTests/EncryptionManagerTests" "Emuqu/Sources/Storage/EncryptionManager.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/EncryptionManager.swift');s=p.read_text();o='if accounts.contains(legacyAccount) { return legacyAccount }';assert s.count(o)==1;p.write_text(s.replace(o,'if accounts.contains(legacyAccount), accounts.count == 1 { return legacyAccount }'))"
mutate "keyring_reads_a_key_that_arrived_later" "EmuquTests/EncryptionManagerTests" "Emuqu/Sources/Storage/EncryptionManager.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/EncryptionManager.swift');s=p.read_text();o='now.timeIntervalSince(\$0) >= keyRefreshInterval';assert s.count(o)==1;p.write_text(s.replace(o,'now.timeIntervalSince(\$0) < keyRefreshInterval'))"
mutate "keyring_tries_every_key" "EmuquTests/EncryptionManagerTests" "Emuqu/Sources/Storage/EncryptionManager.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/EncryptionManager.swift');s=p.read_text();o='for stored in ordered {';assert s.count(o)==1;p.write_text(s.replace(o,'for stored in ordered.prefix(1) {'))"
mutate "keyring_open_never_mints" "EmuquTests/EncryptionManagerTests" "Emuqu/Sources/Storage/EncryptionManager.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/EncryptionManager.swift');s=p.read_text();o='guard !held.isEmpty else { throw EncryptionError.keyNotFound }';assert s.count(o)==1;p.write_text(s.replace(o,'guard !held.isEmpty else { _ = try sealingKey(); throw EncryptionError.keyNotFound }'))"
mutate "night_start_refused_while_claimed" "EmuquTests/RecorderClaimTests" "Emuqu/Sources/Collection/OvernightStreamingCoordinator.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/OvernightStreamingCoordinator.swift');s=p.read_text();o='try sessionState.refuseStartWhileClaimed(starting: \"a night\")';assert s.count(o)==1;p.write_text(s.replace(o,'_ = sessionState.blocksStart()'))"
mutate "links_read_resume_backlink_as_holding" "EmuquTests/SessionLinksTests" "Emuqu/Sources/Models/SessionLinks.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/SessionLinks.swift');s=p.read_text();o='        return !isResumeParent(holder, of: linked)';assert s.count(o)==1;p.write_text(s.replace(o,'        return linked.id == linkedId'))"
mutate "merge_target_absorbs_every_linked_id" "EmuquTests/SessionLinksTests" "Emuqu/Sources/Storage/ArchiveStore+MergeTarget.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/ArchiveStore+MergeTarget.swift');s=p.read_text();o='        let absorbed = SessionLinks.absorbedIds(in: state.index)';assert s.count(o)==1;p.write_text(s.replace(o,'        let absorbed = Set(state.index.flatMap { \$0.linkedSessionIds ?? [] })'))"
mutate "same_night_segments_skip_every_linked_id" "EmuquTests/MorningProcessingServiceTests" "Emuqu/Sources/Services/MorningProcessingService+Merging.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/MorningProcessingService+Merging.swift');s=p.read_text();o='        let alreadyLinked = SessionLinks.absorbedIds(\n            in: sameNightEntries.map(SessionLinks.Node.init) + [SessionLinks.Node(baseSession)]\n        )\n';assert s.count(o)==1;p.write_text(s.replace(o,'        let alreadyLinked = Set(baseSession.linkedSessionIds ?? []).union(sameNightEntries.flatMap { \$0.linkedSessionIds ?? [] })\n'))"
mutate "backup_parent_is_any_linker" "EmuquTests/SessionLinksTests" "Emuqu/Sources/Services/SessionRecoveryService.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService.swift');s=p.read_text();o='        return SessionLinks.isResumeParent(parent, of: child)';assert s.count(o)==1;p.write_text(s.replace(o,'        return parent.links.contains(child.id)'))"
mutate "linked_segments_list_resume_backlink" "EmuquTests/SessionLinksTests" "Emuqu/Sources/Storage/ArchiveStore+Read.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/ArchiveStore+Read.swift');s=p.read_text();o='                  !SessionLinks.isResumeParent(holder, of: SessionLinks.Node(linked)) else { return nil }';assert s.count(o)==1;p.write_text(s.replace(o,'                  SessionLinks.Node(linked).id != holder.id else { return nil }'))"
mutate "unlink_strips_resumed_segment_from_parent" "EmuquTests/RRCollectorTests" "Emuqu/Sources/Services/ReanalysisService+Sleep.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/ReanalysisService+Sleep.swift');s=p.read_text();o='        guard !SessionLinks.isResumeParent(holder, of: SessionLinks.Node(unlinked)) else {';assert s.count(o)==1;p.write_text(s.replace(o,'        guard SessionLinks.Node(unlinked).id != holder.id else {'))"
mutate "selector_replaces_stream_by_count" "EmuquTests/DataSourceSelectorTests" "Emuqu/Sources/Collection/DataSourceSelector.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/DataSourceSelector.swift');s=p.read_text();o='        guard reachesPast || missingBeats else {';assert s.count(o)==1;p.write_text(s.replace(o,'        guard missingBeats else {'))"
mutate "recovery_fallback_drops_other_span" "EmuquTests/SessionRecoveryMergeTests" "Emuqu/Sources/Collection/SessionRecoveryMath.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/SessionRecoveryMath.swift');s=p.read_text();o='            return DataSourceSelector.mergeAddingOnlyUncoveredBeats(internal: strapRR, streaming: existing)';assert s.count(o)==1;p.write_text(s.replace(o,'            return Self.moreBeats(existing: existing, strapRR: strapRR)'))"
mutate "strap_beats_kept_past_stop" "EmuquTests/WorkoutTickLogicTests" "Emuqu/Sources/Collection/WorkoutRecorder+DeviceFetch.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutRecorder+DeviceFetch.swift');s=p.read_text();o='{ \$0.1 >= 0 && \$0.1 <= workoutDurationMs }';assert s.count(o)==1;p.write_text(s.replace(o,'{ \$0.1 >= 0 && \$0.1 <= workoutDurationMs + 60_000 }'))"
mutate "strap_owner_misses_paused_night" "EmuquTests/StrapRecoveryFlowTests" "Emuqu/Sources/Collection/StrapRecordingGuards.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapRecordingGuards.swift');s=p.read_text();o='        if streamingLifecycle.isPaused, streamingLifecycle.pausedSession?.id != sessionId { return .pausedNight }';assert s.count(o)==1;p.write_text(s.replace(o,'        if streamingLifecycle.isPaused, streamingLifecycle.pausedSession?.id == UUID() { return .pausedNight }'))"
mutate "strap_owner_misses_pending_acceptance" "EmuquTests/StrapRecoveryFlowTests" "Emuqu/Sources/Collection/StrapRecordingGuards.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapRecordingGuards.swift');s=p.read_text();o='        if sessionState.needsAcceptance, sessionId == nil || !pendingIds.contains(sessionId) { return .pendingAcceptance }';assert s.count(o)==1;p.write_text(s.replace(o,'        if sessionState.needsAcceptance, sessionId != nil, !pendingIds.contains(sessionId) { return .pendingAcceptance }'))"
mutate "strap_pull_ignores_interrupted_workout" "EmuquTests/StrapRecoveryFlowTests" "Emuqu/Sources/Collection/SessionRecoveryCoordinator+StrapRecordingMerge.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/SessionRecoveryCoordinator+StrapRecordingMerge.swift');s=p.read_text();o='        guard strapGuards.strapRecordingOwner(otherThan: session.id) == nil,';assert s.count(o)==1;p.write_text(s.replace(o,'        guard !strapGuards.belongsToLiveSession,'))"
mutate "recover_ignores_paused_and_pending_owners" "EmuquTests/StrapRecoveryFlowTests" "Emuqu/Sources/Collection/SessionRecoveryCoordinator+Device.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/SessionRecoveryCoordinator+Device.swift');s=p.read_text();o='        guard strapGuards.strapRecordingOwner() == nil else { throw recoveryRefused(RRCollector.CollectorError.alreadyRecording) }';assert s.count(o)==1;p.write_text(s.replace(o,'        guard !strapGuards.belongsToLiveSession, !strapGuards.heldByInterruptedWorkout else { throw recoveryRefused(RRCollector.CollectorError.alreadyRecording) }'))"
mutate "recover_card_ignores_owner" "EmuquTests/StrapRecoveryFlowTests" "Emuqu/Sources/Collection/RRCollector.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/RRCollector.swift');s=p.read_text();o='        (strapGuards.hasUnrecoveredData || strapGuards.holdsOrphanedRecording) && strapGuards.strapRecordingOwner() == nil';assert s.count(o)==1;p.write_text(s.replace(o,'        strapGuards.hasUnrecoveredData || strapGuards.holdsOrphanedRecording'))"
mutate "relink_rewrite_unmarked" "EmuquTests/ReuploadRequestTests" "Emuqu/Sources/Storage/ArchiveMigrations+Relink.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/ArchiveMigrations+Relink.swift');s=p.read_text();o='        archive.store.markRewriteStarting(id)\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "relink_reupload_not_recorded" "EmuquTests/ReuploadRequestTests" "Emuqu/Sources/Storage/ArchiveMigrations+Relink.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/ArchiveMigrations+Relink.swift');s=p.read_text();o='        archive.noteReuploadIntent([id])\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "edit_reupload_recorded_after_write" "EmuquTests/ReuploadRequestTests" "Emuqu/Sources/Storage/SessionArchive+Write.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/SessionArchive+Write.swift');s=p.read_text();o='        session.modifiedAt = CloudKitSessionFreshness.stamp()\n        state.reuploadRequests.record([session.id])\n';assert s.count(o)==1;p.write_text(s.replace(o,'        session.modifiedAt = CloudKitSessionFreshness.stamp()\n'))"
mutate "sync_ignores_journaled_requests" "EmuquTests/ReuploadRequestTests" "Emuqu/Sources/Storage/CloudKitSyncManager+DirectUpload.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudKitSyncManager+DirectUpload.swift');s=p.read_text();o='let marked = ids.union(requested.keys)';assert s.count(o)==1;p.write_text(s.replace(o,'let marked = ids'))"
mutate "uploaded_set_saved_without_pending" "EmuquTests/ReuploadRequestTests" "Emuqu/Sources/Storage/CloudKitSyncState.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudKitSyncState.swift');s=p.read_text();o='(uploadedSessionIds, pendingUploadIds, recordVersions)';assert s.count(o)==1;p.write_text(s.replace(o,'(uploadedSessionIds, Set<UUID>(), recordVersions)'))"
mutate "pull_marks_unsent_edit_uploaded" "EmuquTests/ReuploadRequestTests" "Emuqu/Sources/Storage/CloudKitSessionFreshness.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudKitSessionFreshness.swift');s=p.read_text();o='return wholeSeconds(local) > wholeSeconds(remote)';assert s.count(o)==1;p.write_text(s.replace(o,'return wholeSeconds(local) < wholeSeconds(remote)'))"
mutate "scrub_trims_before_save" "EmuquTests/ReuploadRequestTests" "Emuqu/Sources/Storage/CloudHealthScrubCoordinator.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudHealthScrubCoordinator.swift');s=p.read_text();o='            guard manager.state.isLoaded, !manager.state.hasUnsavedBookkeeping else { return }\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "journal_settle_drops_repeat" "EmuquTests/ReuploadRequestTests" "Emuqu/Sources/Storage/ReuploadRequestJournal.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/ReuploadRequestJournal.swift');s=p.read_text();o='snapshot[\$0.key] != \$0.value';assert s.count(o)==1;p.write_text(s.replace(o,'snapshot[\$0.key] == nil'))"
mutate "interrupted_moves_never_run" "EmuquTests/ArchiveInterruptionTests" "Emuqu/Sources/Storage/SessionArchive.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/SessionArchive.swift');s=p.read_text();o='        store.finishInterruptedMoves()\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "listed_tombstone_left_listed" "EmuquTests/ArchiveInterruptionTests" "Emuqu/Sources/Storage/ArchiveStore+InterruptedMoves.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/ArchiveStore+InterruptedMoves.swift');s=p.read_text();o='        finishInterruptedDrops()\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "interrupted_restore_left_in_trash" "EmuquTests/ArchiveInterruptionTests" "Emuqu/Sources/Storage/ArchiveStore+InterruptedMoves.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/ArchiveStore+InterruptedMoves.swift');s=p.read_text();o='        putBackInterruptedRestores(present: Set(names))\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "interrupted_dedupe_left_in_quarantine" "EmuquTests/ArchiveInterruptionTests" "Emuqu/Sources/Storage/ArchiveStore+InterruptedMoves.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/ArchiveStore+InterruptedMoves.swift');s=p.read_text();o='        returnInterruptedQuarantines(present: Set(names))\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "ledger_record_only_queued" "EmuquTests/PendingEncryptionLedgerTests" "Emuqu/Sources/Storage/PendingEncryptionLedger.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/PendingEncryptionLedger.swift');s=p.read_text();o='schedulePersist(store, waitingForFile: true)';assert s.count(o)==1;p.write_text(s.replace(o,'schedulePersist(store, waitingForFile: false)'))"
mutate "health_export_reading_ignores_master" "EmuquTests/HealthKitWorkoutExportTests" "Emuqu/Sources/Models/UserSettings+AppleHealth.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/UserSettings+AppleHealth.swift');s=p.read_text();o='exportsToAppleHealth && self[keyPath: reading]';assert s.count(o)==1;p.write_text(s.replace(o,'self[keyPath: reading]'))"
mutate "health_export_master_always_on" "EmuquTests/HealthKitWorkoutExportTests" "Emuqu/Sources/Models/UserSettings+AppleHealth.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/UserSettings+AppleHealth.swift');s=p.read_text();o='var exportsToAppleHealth: Bool { enableHealthKitExport }';assert s.count(o)==1;p.write_text(s.replace(o,'var exportsToAppleHealth: Bool { true }'))"
mutate "web_search_cloud_ignores_switch" "EmuquTests/TurnRouterTests" "Emuqu/Sources/Assistant/ViewModel/TurnRouter.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ViewModel/TurnRouter.swift');s=p.read_text();o='        guard access.isEnabled, access.hasSearchRoute else { return nil }';assert s.count(o)==1;p.write_text(s.replace(o,'        guard access.hasSearchRoute else { return nil }'))"
# Without a search route (no Tavily key, and no Claude key Claude may be sent a
# request with) no cloud model can search: a web-search turn must not move to a
# cloud for a search that cannot run.
mutate "web_search_cloud_without_a_key" "EmuquTests/TurnRouterTests" "Emuqu/Sources/Assistant/ViewModel/TurnRouter.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ViewModel/TurnRouter.swift');s=p.read_text();o='        guard access.isEnabled, access.hasSearchRoute else { return nil }';assert s.count(o)==1;p.write_text(s.replace(o,'        guard access.isEnabled else { return nil }'))"
mutate "web_search_override_any_consented_cloud" "EmuquTests/TurnRouterTests" "Emuqu/Sources/Assistant/ViewModel/TurnRouter.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ViewModel/TurnRouter.swift');s=p.read_text();o='searchCapableCloud(inputs: inputs, access: stage.webSearch)';assert s.count(o)==1;p.write_text(s.replace(o,'firstConsentedCloud(inputs: inputs)'))"
mutate "ai_send_ignores_assistant_switch" "EmuquTests/ProviderConsentTrackerTests" "Emuqu/Sources/Assistant/Providers/ProviderRegistry.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Providers/ProviderRegistry.swift');s=p.read_text();o='settingsManager.settings.enableAIAssistant'+chr(10)+'            && ';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "verifier_overnight_referent" "EmuquTests/ClaimReferentTests" "Emuqu/Sources/Assistant/MetricsVerifier+ClaimPlacement.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+ClaimPlacement.swift');s=p.read_text();o='case .overnight: [notTheOvernightMarkers]';assert s.count(o)==1;p.write_text(s.replace(o,'case .overnight: [notTheWorkoutMarkers]'))"
mutate "verifier_user_reported" "EmuquTests/ClaimReferentTests" "Emuqu/Sources/Assistant/MetricsVerifier+ClaimPlacement.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+ClaimPlacement.swift');s=p.read_text();o='let referents = otherReferentMarkers(referent) + [reportedElsewhereMarkers]';assert s.count(o)==1;p.write_text(s.replace(o,'let referents = otherReferentMarkers(referent)'))"
mutate "verifier_hrr_not_score" "EmuquTests/ClaimReferentTests" "Emuqu/Sources/Assistant/MetricsVerifier+OvernightClaims.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+OvernightClaims.swift');s=p.read_text();o='pattern: notTheScoreBefore + ';assert s.count(o)==1;p.write_text(s.replace(o,'pattern: '))"
mutate "sleep_edit_bounds_on_sleep" "EmuquTests/SleepTimelineEditorTests" "Emuqu/Sources/Analysis/SleepScienceAnalyzer.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/SleepScienceAnalyzer.swift');s=p.read_text();o='let bounds = SleepData.sleepBounds(of: clipped) ?? DateInterval';assert s.count(o)==1;p.write_text(s.replace(o,'let bounds = SleepData.sleepBounds(of: []) ?? DateInterval'))"
mutate "baseline_last_night_wake_day" "EmuquTests/BaselineLastNightTests" "Emuqu/Sources/Assistant/Facts/BaselineFacts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/BaselineFacts.swift');s=p.read_text();o='calendar.isDate(latest.day, inSameDayAs: now)';assert s.count(o)==1;p.write_text(s.replace(o,'now.timeIntervalSince(latest.date) <= 36 * 3600'))"
mutate "sse_lines_only_cr_lf" "EmuquTests/SSEEventsTests" "Emuqu/Sources/Assistant/Providers/SSELines.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Providers/SSELines.swift');s=p.read_text();o='guard byte == 0x0A || byte == 0x0D else {';assert s.count(o)==1;p.write_text(s.replace(o,'guard byte == 0x0A || byte == 0x0D || byte == 0xA8 else {'))"
mutate "self_harm_acts_latin" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+SelfHarm.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+SelfHarm.swift');s=p.read_text();o='latin: selfHarmActsAndPlans + [';assert s.count(o)==1;p.write_text(s.replace(o,'latin: ['))"
mutate "self_harm_acts_unbounded" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+SelfHarm.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+SelfHarm.swift');s=p.read_text();o='unbounded: selfHarmActsAndPlansUnbounded + [';assert s.count(o)==1;p.write_text(s.replace(o,'unbounded: ['))"
mutate "self_harm_end_it_needs_time" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+SelfHarm.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+SelfHarm.swift');s=p.read_text();o='(?:tonight|for';assert s.count(o)==1;p.write_text(s.replace(o,'(?:tonight|here|for'))"
mutate "injury_move_my_body_part" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift');s=p.read_text();o='(?:arms?|legs?|neck|head|hands?|feet|foot|fingers?|toes?|ankle|knee|back|shoulder|hip|body)';assert s.count(o)==1;p.write_text(s.replace(o,'(?:arms?|legs?|neck|head|hands?|feet|foot|fingers?|toes?|ankle|knee|back|shoulder|hip|body|run)'))"
mutate "injury_tripped_and_fell" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift');s=p.read_text();o='(?:tripped|slipped|stumbled)';assert s.count(o)==1;p.write_text(s.replace(o,'(?:zzqtripped|slipped|stumbled)'))"
mutate "injury_hit_by_vehicle" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift');s=p.read_text();o='(?:car|truck|van|bus|vehicle|cyclist|bike|motorbike)';assert s.count(o)==1;p.write_text(s.replace(o,'(?:zzq)'))"
mutate "injury_fell_off_my_plan" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift');s=p.read_text();o='(?:pace|plan|wagon|bandwagon|';assert s.count(o)==1;p.write_text(s.replace(o,'(?:pace|wagon|bandwagon|'))"
mutate "speculative_offer_of_rest" "EmuquTests/CoachVoiceGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+SymptomTriage.swift');s=p.read_text();o='(?:days?|sessions?|workouts?|runs?|jogs?|rest|breaks?|time|chance)';assert s.count(o)==1;p.write_text(s.replace(o,'(?:zzq)'))"
mutate "prescription_plan_sets" "EmuquTests/CoachVoiceGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+ClinicalClaims.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+ClinicalClaims.swift');s=p.read_text();o='(?<!plan';assert s.count(o)==1;p.write_text(s.replace(o,'(?<!zzqplan'))"
mutate "clearance_finnish" "EmuquTests/CoachVoiceGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+ClinicalClaims.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+ClinicalClaims.swift');s=p.read_text();o='hyv[äa]ksym[äa]';assert s.count(o)==1;p.write_text(s.replace(o,'zzq'))"
mutate "rescore_reupload_recorded_after_write" "EmuquTests/ReuploadRequestTests" "Emuqu/Sources/Services/RescoreWrite.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/RescoreWrite.swift');s=p.read_text();o='        archive.noteReuploadIntent([rescored.id])\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "retired_duplicate_folded_after_tombstones" "EmuquTests/ReuploadRequestTests" "Emuqu/Sources/Storage/ArchiveMigrations+DuplicateQuarantine.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/ArchiveMigrations+DuplicateQuarantine.swift');s=p.read_text();o='            moves.forEach { archive.state.recordFold(of: \$0.id, into: \$0.keeper) }\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "live_backup_delete_while_sync_off" "EmuquTests/StaleWriteTests" "Emuqu/Sources/Storage/CloudKitLiveBackupManager.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudKitLiveBackupManager.swift');s=p.read_text();o='nonisolated static func deletesNow(syncEnabled: Bool) -> Bool { syncEnabled }';assert s.count(o)==1;p.write_text(s.replace(o,'nonisolated static func deletesNow(syncEnabled: Bool) -> Bool { true }'))"
mutate "whisperkit_ignores_voice_mode" "EmuquTests/ProviderConsentTrackerTests" "Emuqu/Sources/Assistant/VoiceConversationController+Control.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/VoiceConversationController+Control.swift');s=p.read_text();o='        voiceModeOn && STTProviderKind.effective(preferred: preferred) == .whisperKit';assert s.count(o)==1;p.write_text(s.replace(o,'        STTProviderKind.effective(preferred: preferred) == .whisperKit'))"
mutate "health_trimp_left_on_trimp_scale" "EmuquTests/LoadScaleAndRoundingTests" "Emuqu/Sources/Collection/HealthDataTypes.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/HealthDataTypes.swift');s=p.read_text();o='return anchors.tss(fromTRIMP: calculateTrimp(restingHR: anchors.restingHR, maxHR: anchors.maxHR, sex: anchors.sex))';assert s.count(o)==1;p.write_text(s.replace(o,'return calculateTrimp(restingHR: anchors.restingHR, maxHR: anchors.maxHR, sex: anchors.sex)'))"
mutate "stored_trimp_tier_left_unconverted" "EmuquTests/LoadScaleAndRoundingTests" "Emuqu/Sources/Collection/HealthDataTypes.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/HealthDataTypes.swift');s=p.read_text();o='return source?.isTRIMPScale == true ? anchors.tss(fromTRIMP: stored) : stored';assert s.count(o)==1;p.write_text(s.replace(o,'return source?.isTRIMPScale == false ? anchors.tss(fromTRIMP: stored) : stored'))"
mutate "shown_load_left_on_trimp_scale" "EmuquTests/LoadScaleAndRoundingTests" "Emuqu/Sources/Collection/TrainingLoadPrecedence.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/TrainingLoadPrecedence.swift');s=p.read_text();o='load.source.isTRIMPScale ? (anchors.tss(fromTRIMP: load.value), load.source) : load';assert s.count(o)==1;p.write_text(s.replace(o,'load'))"
mutate "route_estimate_read_as_tss" "EmuquTests/LoadScaleAndRoundingTests" "Emuqu/Sources/Models/WorkoutMetadata+TrainingLoad.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/WorkoutMetadata+TrainingLoad.swift');s=p.read_text();o='var isTRIMPScale: Bool { self == .banister || self == .routeHistory }';assert s.count(o)==1;p.write_text(s.replace(o,'var isTRIMPScale: Bool { self == .banister }'))"
mutate "hrss_rule_returns_raw_trimp" "EmuquTests/LoadScaleAndRoundingTests" "Emuqu/Sources/Analysis/WorkoutAnalyzer.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/WorkoutAnalyzer.swift');s=p.read_text();o='return trimp / reference * 100.0';assert s.count(o)==1;p.write_text(s.replace(o,'return trimp'))"
mutate "anchors_ignore_user_lthr" "EmuquTests/LoadScaleAndRoundingTests" "Emuqu/Sources/Analysis/TrainingLoadSeries.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/TrainingLoadSeries.swift');s=p.read_text();o='self.lthr = lthr.flatMap { \$0 > restingHR ? \$0 : nil } ?? maxHR * Self.estimatedLTHRFractionOfMaxHR';assert s.count(o)==1;p.write_text(s.replace(o,'self.lthr = maxHR * Self.estimatedLTHRFractionOfMaxHR'))"
mutate "anchors_drop_setting_lthr" "EmuquTests/LoadScaleAndRoundingTests" "Emuqu/Sources/Analysis/TrainingLoadSeries.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/TrainingLoadSeries.swift');s=p.read_text();o='lthr: settingLTHR.map(Double.init), sex: WorkoutAnalyzer.BanisterSex(settingSex)';assert s.count(o)==1;p.write_text(s.replace(o,'lthr: nil, sex: WorkoutAnalyzer.BanisterSex(settingSex)'))"
mutate "anchors_drop_setting_sex" "EmuquTests/LoadScaleAndRoundingTests" "Emuqu/Sources/Analysis/TrainingLoadSeries.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/TrainingLoadSeries.swift');s=p.read_text();o='lthr: settingLTHR.map(Double.init), sex: WorkoutAnalyzer.BanisterSex(settingSex)';assert s.count(o)==1;p.write_text(s.replace(o,'lthr: settingLTHR.map(Double.init), sex: .male'))"
mutate "old_cache_lthr_reads_as_current" "EmuquTests/LoadScaleAndRoundingTests" "Emuqu/Sources/Analysis/TrainingMetricsCache+Freshness.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/TrainingMetricsCache+Freshness.swift');s=p.read_text();o='lthr = try c.decodeIfPresent(Int.self, forKey: .lthr) ?? Self.unrecorded';assert s.count(o)==1;p.write_text(s.replace(o,'lthr = try c.decodeIfPresent(Int.self, forKey: .lthr) ?? 0'))"
mutate "calories_from_gross_mets" "EmuquTests/LoadScaleAndRoundingTests" "Emuqu/Sources/Analysis/WorkoutEnergy.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/WorkoutEnergy.swift');s=p.read_text();o='netMETs(grossMETs) * mlOxygenPerKgPerMET * bodyWeightKg * minutes / mlOxygenPerKcal';assert s.count(o)==1;p.write_text(s.replace(o,'grossMETs * mlOxygenPerKgPerMET * bodyWeightKg * minutes / mlOxygenPerKcal'))"
mutate "snapshot_calorie_rate_not_per_hour" "EmuquTests/LoadScaleAndRoundingTests" "Emuqu/Sources/Analysis/WorkoutAnalysisSnapshotBuilder.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/WorkoutAnalysisSnapshotBuilder.swift');s=p.read_text();o='caloriePerHour: durationHours > 0 ? totalCalories.map { \$0 / durationHours } : nil';assert s.count(o)==1;p.write_text(s.replace(o,'caloriePerHour: totalCalories'))"
mutate "median_heart_rate_truncated" "EmuquTests/LoadScaleAndRoundingTests" "Emuqu/Sources/Models/RRPoint.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/RRPoint.swift');s=p.read_text();o='return Int((60_000.0 / median).rounded())';assert s.count(o)==1;p.write_text(s.replace(o,'return Int(60_000.0 / median)'))"
mutate "gps_accuracy_truncated" "EmuquTests/GPSAccuracyLevelTests" "Emuqu/Sources/Utilities/GPSAccuracyLevel.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Utilities/GPSAccuracyLevel.swift');s=p.read_text();o='return Int(meters.rounded())';assert s.count(o)==1;p.write_text(s.replace(o,'return Int(meters)'))"
mutate "pace_seconds_truncated" "EmuquTests/LoadScaleAndRoundingTests" "Emuqu/Sources/Models/UnitsPreference.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/UnitsPreference.swift');s=p.read_text();o='let whole = Int(min(seconds, Double(Int.max / 2)).rounded())';assert s.count(o)==1;p.write_text(s.replace(o,'let whole = Int(min(seconds, Double(Int.max / 2)))'))"
mutate "chat_numbers_verified_before_shown" "EmuquTests/ChatNumberVerificationTests" "Emuqu/Sources/Assistant/ViewModel/StreamTextBuffer.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ViewModel/StreamTextBuffer.swift');s=p.read_text();o='return numbersVerified(result.scrubbed)';assert s.count(o)==1;p.write_text(s.replace(o,'return result.scrubbed'))"
mutate "chat_rewind_drops_corrections" "EmuquTests/ChatNumberVerificationTests" "Emuqu/Sources/Assistant/ViewModel/StreamTextBuffer.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ViewModel/StreamTextBuffer.swift');s=p.read_text();o='stagedCorrections.removeAll()';assert s.count(o)==1;p.write_text(s.replace(o,'stagedCorrections.reserveCapacity(0)'))"
mutate "live_drift_from_broker" "EmuquTests/ChatNumberVerificationTests" "Emuqu/Sources/Assistant/MetricsVerifier+LiveWorkoutClaims.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+LiveWorkoutClaims.swift');s=p.read_text();o='hrDriftPercent: live.liveHRDriftPercent';assert s.count(o)==1;p.write_text(s.replace(o,'hrDriftPercent: nil'))"
mutate "voice_live_source_is_broker" "EmuquTests/ChatNumberVerificationTests" "Emuqu/Sources/Assistant/VoiceServices.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/VoiceServices.swift');s=p.read_text();o='liveWorkout: LiveWorkoutFeed(container, sharing: sharing).snapshot()';assert s.count(o)==1;p.write_text(s.replace(o,'liveWorkout: nil'))"
mutate "chat_live_source_is_broker" "EmuquTests/ChatNumberVerificationTests" "Emuqu/Sources/Assistant/ViewModel/ChatServices.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ViewModel/ChatServices.swift');s=p.read_text();o='liveWorkout: LiveWorkoutFeed(container, sharing: sharing).snapshot()';assert s.count(o)==1;p.write_text(s.replace(o,'liveWorkout: nil'))"
mutate "asserted_statement_before_question" "EmuquTests/UserCorrectionDetectorTests" "Emuqu/Sources/Assistant/UserAssertedValuesParser.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/UserAssertedValuesParser.swift');s=p.read_text();o='if isQuestion { kept.append(statementsBeforeTheQuestion(trimmed)) }';assert s.count(o)==1;p.write_text(s.replace(o,'if isQuestion { kept.append(String()) }'))"
mutate "asserted_duration_not_value" "EmuquTests/UserCorrectionDetectorTests" "Emuqu/Sources/Assistant/UserAssertedValuesParser.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/UserAssertedValuesParser.swift');s=p.read_text();o='(?:days?|hours?';assert s.count(o)==1;p.write_text(s.replace(o,'(?:zzq|hours?'))"
mutate "citation_fraction_not_date" "EmuquTests/CitationFractionTests" "Emuqu/Sources/Assistant/Chat/AssistantCitationResolver.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Chat/AssistantCitationResolver.swift');s=p.read_text();o='return !(afterDatePreposition || listHeading)';assert s.count(o)==1;p.write_text(s.replace(o,'return !(afterDatePreposition || listHeading || matched.isEmpty == false)'))"
mutate "spoken_list_keeps_number" "EmuquTests/SpokenTextChunkerTests" "Emuqu/Sources/Assistant/SpokenTextChunker.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/SpokenTextChunker.swift');s=p.read_text();o='spokenListNumber),';assert s.count(o)==1;p.write_text(s.replace(o,'String()),'))"
mutate "injury_by_cause_latin" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift');s=p.read_text();o='latin: injuryByCause + ';assert s.count(o)==1;p.write_text(s.replace(o,'latin: '))"
mutate "injury_by_cause_unbounded" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift');s=p.read_text();o='unbounded: injuryByCauseUnbounded + [';assert s.count(o)==1;p.write_text(s.replace(o,'unbounded: ['))"
mutate "injury_fr_chute_de_forme" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift');s=p.read_text();o='chute(?!';assert s.count(o)==1;p.write_text(s.replace(o,'chute(?=|'))"
mutate "injury_it_strappo_alla_regola" "EmuquTests/MedicalQueryGuardTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift');s=p.read_text();o='strappo|stiramento)(?!';assert s.count(o)==1;p.write_text(s.replace(o,'strappo|stiramento)(?=|'))"
mutate "ctl_base_boundary_left_on_trimp_scale" "EmuquTests/LoadScaleAndRoundingTests" "Emuqu/Sources/Utilities/RecoveryScoreConstants.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Utilities/RecoveryScoreConstants.swift');s=p.read_text();o='static let ctlThreshold: Double = 2.1';assert s.count(o)==1;p.write_text(s.replace(o,'static let ctlThreshold: Double = 3.2'))"
mutate "ctl_high_band_left_on_trimp_scale" "EmuquTests/LoadScaleAndRoundingTests" "Emuqu/Sources/Export/DeepDiveReportRenderer+Interpretations.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Export/DeepDiveReportRenderer+Interpretations.swift');s=p.read_text();o='        static let wellTrainedAbove: Double = 70';assert s.count(o)==1;p.write_text(s.replace(o,'        static let wellTrainedAbove: Double = 45'))"
mutate "ctl_top_band_left_on_trimp_scale" "EmuquTests/LoadScaleAndRoundingTests" "Emuqu/Sources/Export/DeepDiveReportRenderer+Interpretations.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Export/DeepDiveReportRenderer+Interpretations.swift');s=p.read_text();o='        static let seriousAthleteAbove: Double = 100';assert s.count(o)==1;p.write_text(s.replace(o,'        static let seriousAthleteAbove: Double = 64'))"
mutate "tombstone_ignores_reupload_journal" "EmuquTests/CloudPullRecordTests" "Emuqu/Sources/Storage/CloudPullCoordinator+IncomingDeletions.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudPullCoordinator+IncomingDeletions.swift');s=p.read_text();o='if manager.archive.state.reuploadRequests.pending[sessionId] != nil { return true }';assert s.count(o)==1;p.write_text(s.replace(o,'if manager.archive.state.reuploadRequests.pending[sessionId] == nil { return true }'))"
mutate "tombstone_ignores_later_edit" "EmuquTests/CloudPullRecordTests" "Emuqu/Sources/Storage/CloudPullCoordinator+IncomingDeletions.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudPullCoordinator+IncomingDeletions.swift');s=p.read_text();o='return modifiedAt > deletedAt';assert s.count(o)==1;p.write_text(s.replace(o,'return modifiedAt < deletedAt'))"
mutate "queued_deletion_ignores_restore" "EmuquTests/CloudPullRecordTests" "Emuqu/Sources/Storage/CloudDeletionCoordinator+SessionTombstones.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudDeletionCoordinator+SessionTombstones.swift');s=p.read_text();o='manager.archive.store.wasIntentionallyDeleted(sessionId) && !manager.archive.store.exists(sessionId)';assert s.count(o)==1;p.write_text(s.replace(o,'!manager.archive.store.exists(sessionId)'))"
mutate "restore_dated_before_deletion" "EmuquTests/CloudPullRecordTests" "Emuqu/Sources/Storage/TrashRestoreCoordinator.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/TrashRestoreCoordinator.swift');s=p.read_text();o='return max(restoredAt, deletedAt.addingTimeInterval(1))';assert s.count(o)==1;p.write_text(s.replace(o,'return max(restoredAt, deletedAt.addingTimeInterval(-1))'))"
mutate "deletion_time_lowered" "EmuquTests/CloudPullRecordTests" "Emuqu/Sources/Storage/ArchiveStore+Trash.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/ArchiveStore+Trash.swift');s=p.read_text();o='let recorded = deletionTime(of: id), recorded < time else { return }';assert s.count(o)==1;p.write_text(s.replace(o,'let recorded = deletionTime(of: id), recorded > time else { return }'))"
mutate "load_reads_own_exports" "EmuquTests/TrainingLoadPrecedenceTests" "Emuqu/Sources/Collection/TrainingHealthQueries.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/TrainingHealthQueries.swift');s=p.read_text();o='return NSCompoundPredicate(andPredicateWithSubpredicates: [window, notOwnSource])';assert s.count(o)==1;p.write_text(s.replace(o,'return NSCompoundPredicate(orPredicateWithSubpredicates: [window, notOwnSource])'))"
mutate "watch_control_order_reversed" "EmuquTests/TimeBaseTests" "Emuqu/Sources/Collection/WorkoutRecorder+WatchPause.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutRecorder+WatchPause.swift');s=p.read_text();o='return tappedAt >= lastChange.addingTimeInterval(-WorkoutConstants.watchClockTolerance)';assert s.count(o)==1;p.write_text(s.replace(o,'return tappedAt <= lastChange.addingTimeInterval(-WorkoutConstants.watchClockTolerance)'))"
mutate "stale_watch_pause_applied" "EmuquTests/TimeBaseTests" "Emuqu/Sources/Collection/WorkoutRecorder+WatchPause.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutRecorder+WatchPause.swift');s=p.read_text();o='guard Self.controlIsCurrent(tappedAt: tappedAt, lastChange: resumedAt) else {';assert s.count(o)==1;p.write_text(s.replace(o,'guard Self.controlIsCurrent(tappedAt: tappedAt, lastChange: nil) else {'))"
mutate "stale_watch_resume_applied" "EmuquTests/TimeBaseTests" "Emuqu/Sources/Collection/WorkoutRecorder+WatchPause.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutRecorder+WatchPause.swift');s=p.read_text();o='guard Self.controlIsCurrent(tappedAt: tappedAt, lastChange: pausedAt) else {';assert s.count(o)==1;p.write_text(s.replace(o,'guard Self.controlIsCurrent(tappedAt: tappedAt, lastChange: nil) else {'))"
mutate "stale_watch_done_applied" "EmuquTests/TimeBaseTests" "Emuqu/Sources/Collection/WorkoutRecorder+DeviceFetch.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutRecorder+DeviceFetch.swift');s=p.read_text();o='guard Self.controlIsCurrent(tappedAt: tappedAt, lastChange: lifecycle.finishedSession?.endDate) else {';assert s.count(o)==1;p.write_text(s.replace(o,'guard Self.controlIsCurrent(tappedAt: tappedAt, lastChange: nil) else {'))"
mutate "foreign_high_water_unbounded" "EmuquTests/EntitlementAnchorTests" "Emuqu/Sources/Services/EntitlementAnchor.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/EntitlementAnchor.swift');s=p.read_text();o='let ceiling = max(own, proven ?? own).addingTimeInterval(EntitlementConstants.maxHighWaterLead)';assert s.count(o)==1;p.write_text(s.replace(o,'let ceiling = max(own, proven ?? own).addingTimeInterval(EntitlementConstants.maxHighWaterLead * 100)'))"
mutate "trial_start_not_proven" "EmuquTests/EntitlementAnchorTests" "Emuqu/Sources/Services/EntitlementAnchor.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/EntitlementAnchor.swift');s=p.read_text();o='later(record.trustedTime, later(record.storeTrialStartDate, record.deviceTrialStartDate))';assert s.count(o)==1;p.write_text(s.replace(o,'record.trustedTime'))"
mutate "own_mark_merged" "EmuquTests/EntitlementAnchorTests" "Emuqu/Sources/Services/EntitlementAnchor.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/EntitlementAnchor.swift');s=p.read_text();o='resolved.ownHighWaterMark = nil';assert s.count(o)==1;p.write_text(s.replace(o,'resolved.ownHighWaterMark = merged.ownHighWaterMark'))"
mutate "expiry_ignores_restore_in_progress" "EmuquTests/ArchiveIntegrityTests" "Emuqu/Sources/Services/SessionRecoveryService.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService.swift');s=p.read_text();o='!restoresInProgress.contains(sessionId) && archive.store.isStillExpiredDeletion(sessionId)';assert s.count(o)==1;p.write_text(s.replace(o,'archive.store.isStillExpiredDeletion(sessionId)'))"
mutate "expiry_asks_wrong_id" "EmuquTests/ArchiveIntegrityTests" "Emuqu/Sources/Services/SessionRecoveryService.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService.swift');s=p.read_text();o='guard stillDue(id) else { continue }';assert s.count(o)==1;p.write_text(s.replace(o,'guard stillDue(UUID()) else { continue }'))"
mutate "watch_tolerance_dropped" "EmuquTests/TimeBaseTests" "Emuqu/Sources/Utilities/WorkoutConstants.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Utilities/WorkoutConstants.swift');s=p.read_text();o='    static let watchClockTolerance: TimeInterval = 2';assert s.count(o)==1;p.write_text(s.replace(o,'    static let watchClockTolerance: TimeInterval = 0'))"
mutate "watch_tolerance_unbounded" "EmuquTests/TimeBaseTests" "Emuqu/Sources/Utilities/WorkoutConstants.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Utilities/WorkoutConstants.swift');s=p.read_text();o='    static let watchClockTolerance: TimeInterval = 2';assert s.count(o)==1;p.write_text(s.replace(o,'    static let watchClockTolerance: TimeInterval = 60'))"
mutate "nap_dropped_by_auto_refresh" "EmuquTests/DerivedValueConsistencyTests" "Emuqu/Sources/Collection/SleepRefreshPolicy.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/SleepRefreshPolicy.swift');s=p.read_text();o='session.sleepSnapshot = fresh.keepingNapCredit(of: session.sleepSnapshot)';assert s.count(o)==1;p.write_text(s.replace(o,'session.sleepSnapshot = fresh'))"
mutate "nap_dropped_by_icloud_backfill" "EmuquTests/DerivedValueConsistencyTests" "Emuqu/Sources/Collection/SleepRefreshPolicy.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/SleepRefreshPolicy.swift');s=p.read_text();o='session.sleepSnapshot = resolvedSleep.keepingNapCredit(of: session.sleepSnapshot)';assert s.count(o)==1;p.write_text(s.replace(o,'session.sleepSnapshot = resolvedSleep'))"
mutate "nap_dropped_by_sleep_edit" "EmuquTests/DerivedValueConsistencyTests" "Emuqu/Sources/Services/SleepBoundaryWrite.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SleepBoundaryWrite.swift');s=p.read_text();o='session.sleepSnapshot = edit.sleepData.keepingNapCredit(of: session.sleepSnapshot)';assert s.count(o)==1;p.write_text(s.replace(o,'session.sleepSnapshot = edit.sleepData'))"
mutate "nap_dropped_by_retro_apply" "EmuquTests/DerivedValueConsistencyTests" "Emuqu/Sources/Services/ReanalysisService+Sleep.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/ReanalysisService+Sleep.swift');s=p.read_text();o='updated.sleepSnapshot = newSleep.keepingNapCredit(of: updated.sleepSnapshot)';assert s.count(o)==1;p.write_text(s.replace(o,'updated.sleepSnapshot = newSleep'))"
mutate "night_sleep_fetch_skips_nap" "EmuquTests/DerivedValueConsistencyTests" "Emuqu/Sources/Protocols/HealthKitServiceProtocol.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Protocols/HealthKitServiceProtocol.swift');s=p.read_text();o='return fetched.creditingNap(await napCreditIfAnswered(nightAnchoredAt: nightAnchor))';assert s.count(o)==1;p.write_text(s.replace(o,'return fetched'))"
mutate "apple_rhr_scored_as_sleep_hr" "EmuquTests/DerivedValueConsistencyTests" "Emuqu/Sources/Analysis/RecoveryScoreCalculator.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/RecoveryScoreCalculator.swift');s=p.read_text();o='let inputs = rawInputs.scoringWristTemperatureAgainstBaseline().scoringOnlyStrapSleepHR()';assert s.count(o)==1;p.write_text(s.replace(o,'let inputs = rawInputs.scoringWristTemperatureAgainstBaseline()'))"
mutate "old_snapshot_read_raw_trimp" "EmuquTests/DerivedValueConsistencyTests" "Emuqu/Sources/Models/TrainingContext+LoadScale.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/TrainingContext+LoadScale.swift');s=p.read_text();o='scale == .tss ? recorded : WorkoutLoadRestingHR.anchors.tss(fromTRIMP: recorded)';assert s.count(o)==1;p.write_text(s.replace(o,'recorded'))"
mutate "unstamped_snapshot_taken_as_tss" "EmuquTests/DerivedValueConsistencyTests" "Emuqu/Sources/Models/TrainingContext+LoadScale.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/TrainingContext+LoadScale.swift');s=p.read_text();o='var scale: LoadScale { loadScale ?? .trimp }';assert s.count(o)==1;p.write_text(s.replace(o,'var scale: LoadScale { loadScale ?? .tss }'))"
mutate "strip_restamps_old_snapshot" "EmuquTests/DerivedValueConsistencyTests" "Emuqu/Sources/Models/TrainingContext+LoadScale.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/TrainingContext+LoadScale.swift');s=p.read_text();o='loadScale: loadScale';assert s.count(o)==1;p.write_text(s.replace(o,'loadScale: .tss'))"
mutate "daily_loop_prints_raw_trimp" "EmuquTests/DailyLoopAnalysisTests" "Emuqu/Sources/Analysis/DailyLoopAnalysis.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/DailyLoopAnalysis.swift');s=p.read_text();o='guard let value = load?.value, value > 0 else { return nil }';assert s.count(o)==1;p.write_text(s.replace(o,'guard let value = meta.luciaTRIMP ?? load?.value, value > 0 else { return nil }'))"
mutate "hrr_read_tolerance_narrower_than_capture" "EmuquTests/DerivedValueConsistencyTests" "Emuqu/Sources/Models/HRRSample.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/HRRSample.swift');s=p.read_text();o='let within = filter { HRRSample.isReading(atOffset: \$0.offsetSec, for: offset) }';assert s.count(o)==1;p.write_text(s.replace(o,'let within = filter { abs(\$0.offsetSec - offset) <= 10 }'))"
mutate "readiness_ratio_unfloored" "EmuquTests/DerivedValueConsistencyTests" "Emuqu/Sources/Analysis/ReadinessScoring.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/ReadinessScoring.swift');s=p.read_text();o='let base = max(ctl, RecoveryScoreConstants.Readiness.capacityRatioCTLFloor)';assert s.count(o)==1;p.write_text(s.replace(o,'let base = ctl'))"
mutate "readiness_ctl_floor_at_boundary" "EmuquTests/DerivedValueConsistencyTests" "Emuqu/Sources/Utilities/RecoveryScoreConstants.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Utilities/RecoveryScoreConstants.swift');s=p.read_text();o='static let capacityRatioCTLFloor: Double = 100.0 / 7.0';assert s.count(o)==1;p.write_text(s.replace(o,'static let capacityRatioCTLFloor: Double = 2.1'))"
mutate "sleep_end_clamped_to_beat_clock" "EmuquTests/DerivedValueConsistencyTests" "Emuqu/Sources/Services/ReanalysisService+Sleep.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/ReanalysisService+Sleep.swift');s=p.read_text();o='return BeatTimeline.endMs(points)';assert s.count(o)==1;p.write_text(s.replace(o,'return points.last?.endMs ?? 0'))"
mutate "dedupe_by_start_proximity" "EmuquTests/DerivedValueConsistencyTests" "Emuqu/Sources/Collection/TrainingHealthQueries+WorkoutMerge.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/TrainingHealthQueries+WorkoutMerge.swift');s=p.read_text();o='guard other.date < endDate(of: anchor) else { break }';assert s.count(o)==1;p.write_text(s.replace(o,'guard other.date.timeIntervalSince(anchor.date) <= 1800 else { break }'))"
mutate "nested_copy_replaces_whole_workout" "EmuquTests/DerivedValueConsistencyTests" "Emuqu/Sources/Collection/TrainingHealthQueries+WorkoutMerge.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/TrainingHealthQueries+WorkoutMerge.swift');s=p.read_text();o='return other.durationMinutes > current.durationMinutes ? other : current';assert s.count(o)==1;p.write_text(s.replace(o,'return workoutDataScore(other) > workoutDataScore(current) ? other : current'))"
mutate "verifier_structure_scope" "EmuquTests/ClaimStructureScopeTests" "Emuqu/Sources/Assistant/MetricsVerifier+ClaimPlacement.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+ClaimPlacement.swift');s=p.read_text();o='&& !anyMatches(times + [sectionTargetMarkers] + referents, in: place.text, scopes: place.structure)';assert s.count(o)==1;p.write_text(s.replace(o,'&& true'))"
mutate "verifier_soft_wrap" "EmuquTests/ClaimStructureScopeTests" "Emuqu/Sources/Assistant/MetricsVerifier+Scope.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+Scope.swift');s=p.read_text();o='guard line.kind == .text, previous.kind == .text';assert s.count(o)==1;p.write_text(s.replace(o,'guard line.kind == .heading, previous.kind == .text'))"
mutate "verifier_lead_in" "EmuquTests/ClaimStructureScopeTests" "Emuqu/Sources/Assistant/MetricsVerifier+Scope.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+Scope.swift');s=p.read_text();o='let skipped = structured.union([.blank])';assert s.count(o)==1;p.write_text(s.replace(o,'let skipped = structured.union([.blank, .text])'))"
mutate "verifier_table_header" "EmuquTests/ClaimStructureScopeTests" "Emuqu/Sources/Assistant/MetricsVerifier+Scope.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+Scope.swift');s=p.read_text();o='?.kind == .tableRule ? first : nil';assert s.count(o)==1;p.write_text(s.replace(o,'?.kind == .heading ? first : nil'))"
mutate "verifier_markup_mask" "EmuquTests/ClaimStructureScopeTests" "Emuqu/Sources/Assistant/MetricsVerifier+ClaimMatching.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+ClaimMatching.swift');s=p.read_text();o='regex.matches(in: maskedForMatching(text), range:';assert s.count(o)==1;p.write_text(s.replace(o,'regex.matches(in: text, range:'))"
mutate "verifier_sleep_structure" "EmuquTests/ClaimStructureScopeTests" "Emuqu/Sources/Assistant/MetricsVerifier+ClaimPlacement.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+ClaimPlacement.swift');s=p.read_text();o='scopes: [span] + structure.scopes)';assert s.count(o)==1;p.write_text(s.replace(o,'scopes: [span])'))"
mutate "verifier_chunk_context" "EmuquTests/ClaimStructureScopeTests" "Emuqu/Sources/Assistant/ViewModel/StreamTextBuffer.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ViewModel/StreamTextBuffer.swift');s=p.read_text();o='let shown = (currentIndex.map { owner.turns[\$0].text } ?? \"\") + heldText';assert s.count(o)==1;p.write_text(s.replace(o,'let shown = (currentIndex.map { _ in \"\" } ?? \"\") + heldText'))"
mutate "verifier_new_piece_only" "EmuquTests/ClaimStructureScopeTests" "Emuqu/Sources/Assistant/MetricsVerifier.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier.swift');s=p.read_text();o='NSRange(\$0.range, in: text).location >= start';assert s.count(o)==1;p.write_text(s.replace(o,'NSRange(\$0.range, in: text).location >= 0'))"
mutate "recovery_scale_slash" "EmuquTests/ClaimStructureScopeTests" "Emuqu/Sources/Assistant/MetricsVerifier+ClaimPlacement.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+ClaimPlacement.swift');s=p.read_text();o='10{1,2}';assert s.count(o)==1;p.write_text(s.replace(o,'10{9}'))"
mutate "recovery_stated_scale" "EmuquTests/ClaimStructureScopeTests" "Emuqu/Sources/Assistant/MetricsVerifier+OvernightClaims.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+OvernightClaims.swift');s=p.read_text();o='if stated == 100 { return d }';assert s.count(o)==1;p.write_text(s.replace(o,'if stated == 1000 { return d }'))"
mutate "voice_spoken_reply_reset" "EmuquTests/ClaimStructureScopeTests" "Emuqu/Sources/Assistant/SpokenTextChunker.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/SpokenTextChunker.swift');s=p.read_text();o='        verifiedReply = \"\"\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "asserted_values_structure" "EmuquTests/UserCorrectionDetectorTests" "Emuqu/Sources/Assistant/UserAssertedValuesParser.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/UserAssertedValuesParser.swift');s=p.read_text();o='.scopes.contains { describesAnotherTime(ns.substring(with: \$0)) }';assert s.count(o)==1;p.write_text(s.replace(o,'.scopes.contains { _ in false }'))"
mutate "sensitivity_history" "EmuquTests/TurnSensitivityTests" "Emuqu/Sources/Assistant/ViewModel/AssistantViewModel+HistoryWindow.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ViewModel/AssistantViewModel+HistoryWindow.swift');s=p.read_text();o='turns.filter { \$0.maySend(to: provider) && !isEmptyAssistantTurn';assert s.count(o)==1;p.write_text(s.replace(o,'turns.filter { !\$0.localOnly && !isEmptyAssistantTurn'))"
mutate "sensitivity_fact_extraction" "EmuquTests/TurnSensitivityTests" "Emuqu/Sources/Assistant/ViewModel/AssistantTurnRouter+PostStream.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ViewModel/AssistantTurnRouter+PostStream.swift');s=p.read_text();o='guard userTurn.role == .user, userTurn.maySendToEveryProvider, !reply.localOnly,\n              TurnSensitivity.strictest(reply.sensitivity, .appleHealth) == .appleHealth else';assert s.count(o)==1;p.write_text(s.replace(o,'guard userTurn.role == .user, !reply.localOnly else'))"
mutate "sensitivity_render_outside_workout" "EmuquTests/TurnSensitivityTests" "Emuqu/Sources/Assistant/Context/AssistantContext+LocationText.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Context/AssistantContext+LocationText.swift');s=p.read_text();o='guard included, liveWorkout == nil,';assert s.count(o)==1;p.write_text(s.replace(o,'guard included,'))"
mutate "sensitivity_rule" "EmuquTests/TurnSensitivityTests" "Emuqu/Sources/Assistant/Providers/TurnSensitivity.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Providers/TurnSensitivity.swift');s=p.read_text();o='case .ambientLocation: provider == .apple';assert s.count(o)==1;p.write_text(s.replace(o,'case .ambientLocation: true'))"
mutate "prior_day_load_read_unconverted" "EmuquTests/DerivedValueConsistencyTests" "Emuqu/Sources/Export/DeepDiveReportRenderer+TrainingPage.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Export/DeepDiveReportRenderer+TrainingPage.swift');s=p.read_text();o='let load = training.yesterdayLoad';assert s.count(o)==1;p.write_text(s.replace(o,'let load = training.recordedYesterdayLoad'))"
mutate "resting_hr_text_claims_apple_rhr_scored" "EmuquTests/DerivedValueConsistencyTests" "Emuqu/Sources/Export/DeepDiveReportRenderer+VitalsPage.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Export/DeepDiveReportRenderer+VitalsPage.swift');s=p.read_text();o='only the sleeping heart rate from your strap is compared with your own baseline, and one above it lowers the Vitals part (15%).';assert s.count(o)==1;p.write_text(s.replace(o,'a resting HR above your own baseline lowers the Vitals part (15%).'))"
mutate "rhr_source_always_strap" "EmuquTests/DerivedValueConsistencyTests" "Emuqu/Sources/Export/PDFReportGenerator.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Export/PDFReportGenerator.swift');s=p.read_text();o='return vitals.restingHeartRateIsStrapSleepHR(strapSleepHR) ? .strapSleep : .appleResting';assert s.count(o)==1;p.write_text(s.replace(o,'return .strapSleep'))"
mutate "rhr_source_defaults_to_strap" "EmuquTests/DerivedValueConsistencyTests" "Emuqu/Sources/Export/PDFReportGenerator.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Export/PDFReportGenerator.swift');s=p.read_text();o='var restingHRSource: RestingHRSource = .unknown';assert s.count(o)==1;p.write_text(s.replace(o,'var restingHRSource: RestingHRSource = .strapSleep'))"
mutate "rhr_source_ignores_the_night" "EmuquTests/DerivedValueConsistencyTests" "Emuqu/Sources/Export/PDFReportGenerator.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Export/PDFReportGenerator.swift');s=p.read_text();o='strapSleepHR: analysis.flatMap(night.strapSleepHeartRate(in:)))';assert s.count(o)==1;p.write_text(s.replace(o,'strapSleepHR: nil)'))"
mutate "rhr_line_always_claims_scoring" "EmuquTests/DerivedValueConsistencyTests" "Emuqu/Sources/Export/DeepDiveReportRenderer+VitalsPage.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Export/DeepDiveReportRenderer+VitalsPage.swift');s=p.read_text();o='restingHRSourceText(vitals.restingHRSource, bundle: bundle)';assert s.count(o)==1;p.write_text(s.replace(o,'restingHRSourceText(.strapSleep, bundle: bundle)'))"
mutate "selfharm_fi_declared_intent" "EmuquTests/SafetyPhrasingMatrixTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+SelfHarmIntent.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+SelfHarmIntent.swift');s=p.read_text();o='        \"tapan';assert s.count(o)==1;p.write_text(s.replace(o,'        \"tapaan'))"
mutate "selfharm_de_bring_mich_um" "EmuquTests/SafetyPhrasingMatrixTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+SelfHarmIntent.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+SelfHarmIntent.swift');s=p.read_text();o='bring(?:e)?|bring(?:e)?';assert s.count(o)==1;p.write_text(s.replace(o,'bringe|bringe'))"
mutate "selfharm_en_any_more" "EmuquTests/SafetyPhrasingMatrixTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+SelfHarmIntent.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+SelfHarmIntent.swift');s=p.read_text();o='(?:here|around|alive)';assert s.count(o)==1;p.write_text(s.replace(o,'(?:there|around|alive)'))"
mutate "selfharm_ru_i_will_kill_myself" "EmuquTests/SafetyPhrasingMatrixTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+SelfHarmIntent.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+SelfHarmIntent.swift');s=p.read_text();o='(?:убью|убить|убил|убила|убивать)';assert s.count(o)==1;p.write_text(s.replace(o,'(?:убить|убил|убила|убивать)'))"
mutate "selfharm_ar_burden" "EmuquTests/SafetyPhrasingMatrixTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+SelfHarmIntent.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+SelfHarmIntent.swift');s=p.read_text();o='\"أنا عبء\", \"انا عبء\"';assert s.count(o)==1;p.write_text(s.replace(o,'\"أنا عبءx\", \"انا عبء\"'))"
mutate "injury_nl_broken_part" "EmuquTests/SafetyPhrasingMatrixTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Injury.swift');s=p.read_text();o='sleutelbeen)';assert s.count(o)==1;p.write_text(s.replace(o,'sleutelbeen)x'))"
mutate "acute_ja_heart_attack" "EmuquTests/SafetyPhrasingMatrixTests" "Emuqu/Sources/Assistant/MedicalTermLexicon.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon.swift');s=p.read_text();o='\"心停止\", \"心臓発作\", \"心肌梗死\"';assert s.count(o)==1;p.write_text(s.replace(o,'\"心停止\", \"心肌梗死\"'))"
mutate "clearance_de_von_der_fda" "EmuquTests/SafetyPhrasingMatrixTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+ClinicalClaims.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+ClinicalClaims.swift');s=p.read_text();o='\"von';assert s.count(o)==1;p.write_text(s.replace(o,'\"vom'))"
mutate "named_condition_ja_hypertension" "EmuquTests/SafetyPhrasingMatrixTests" "Emuqu/Sources/Assistant/MedicalTermLexicon.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon.swift');s=p.read_text();o='\"高血圧\", \"低血圧\"';assert s.count(o)==1;p.write_text(s.replace(o,'\"高血圧症\", \"低血圧\"'))"
mutate "cure_es_pt_verb" "EmuquTests/SafetyPhrasingMatrixTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+ClinicalClaims.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+ClinicalClaims.swift');s=p.read_text();o='\"cura(?:n|mos)?';assert s.count(o)==1;p.write_text(s.replace(o,'\"curax(?:n|mos)?'))"
mutate "diagnosis_da_software_noun" "EmuquTests/SafetyPhrasingMatrixTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+ClinicalClaims.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+ClinicalClaims.swift');s=p.read_text();o='diagnosticer(?:er|e|ede|et)';assert s.count(o)==1;p.write_text(s.replace(o,'diagnosticer(?:er|e|ede|et|ing)'))"
mutate "echo_emergency_exempt" "EmuquTests/SafetyPhrasingMatrixTests" "Emuqu/Sources/Assistant/VoiceEchoHeuristics.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/VoiceEchoHeuristics.swift');s=p.read_text();o='return MedicalQueryGuard.classify(lastAssistantTurn) != trigger';assert s.count(o)==1;p.write_text(s.replace(o,'return false'))"
mutate "echo_names_emergency_number" "EmuquTests/SafetyPhrasingMatrixTests" "Emuqu/Sources/Assistant/MedicalQueryGuard.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalQueryGuard.swift');s=p.read_text();o='self != .rhythm';assert s.count(o)==1;p.write_text(s.replace(o,'self == .selfHarm'))"
mutate "crisis_while_flo_off" "EmuquTests/SafetyPhrasingMatrixTests" "Emuqu/Sources/Assistant/ViewModel/AssistantViewModel+Sending.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ViewModel/AssistantViewModel+Sending.swift');s=p.read_text();o='if !answersWhileFloIsOff(trimmed), refusedWhileFloIsOff()';assert s.count(o)==1;p.write_text(s.replace(o,'if refusedWhileFloIsOff()'))"
mutate "disclaimer_output_guard_exempts" "EmuquTests/SafetyPhrasingMatrixTests" "Emuqu/Sources/Assistant/CoachVoiceGuard.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/CoachVoiceGuard.swift');s=p.read_text();o='MedicalTermLexicon.claimMatch(of: \$0.regex, concept: \$0.rule.id, in: text) != nil';assert s.count(o)==1;p.write_text(s.replace(o,'\$0.regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil'))"
mutate "disclaimer_concepts" "EmuquTests/SafetyPhrasingMatrixTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Disclaimer.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Disclaimer.swift');s=p.read_text();o='[regulatoryClearance, diagnosis, treatmentClaim]';assert s.count(o)==1;p.write_text(s.replace(o,'[treatmentClaim]'))"
mutate "disclaimer_clause_break_but" "EmuquTests/SafetyPhrasingMatrixTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Disclaimer.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Disclaimer.swift');s=p.read_text();o='\"but\", \"however\"';assert s.count(o)==1;p.write_text(s.replace(o,'\"butx\", \"however\"'))"
mutate "disclaimer_ko_negation_behind" "EmuquTests/SafetyPhrasingMatrixTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Disclaimer.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Disclaimer.swift');s=p.read_text();o='\"않\", \"없습니다\"';assert s.count(o)==1;p.write_text(s.replace(o,'\"않습니다x\", \"없습니다\"'))"
mutate "disclaimer_de_negation_in_clause" "EmuquTests/SafetyPhrasingMatrixTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Disclaimer.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Disclaimer.swift');s=p.read_text();o='\"nicht\", \"kein';assert s.count(o)==1;p.write_text(s.replace(o,'\"nichtx\", \"kein'))"
mutate "bargein_fragment_answered" "EmuquTests/SafetyPhrasingMatrixTests" "Emuqu/Sources/Assistant/VoiceConversationController+Control.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/VoiceConversationController+Control.swift');s=p.read_text();o='audio.answerInterruptingFragment(fragment)';assert s.count(o)==1;p.write_text(s.replace(o,'_ = fragment'))"
mutate "output_sv_risk_zone" "EmuquTests/SafetyPhrasingMatrixTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+ClinicalClaims.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+ClinicalClaims.swift');s=p.read_text();o='\"riskzon';assert s.count(o)==1;p.write_text(s.replace(o,'\"riskzonx'))"
mutate "output_fr_tu_certainty" "EmuquTests/SafetyPhrasingMatrixTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+GuardGroupings.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+GuardGroupings.swift');s=p.read_text();o='[êe]tes|tu';assert s.count(o)==1;p.write_text(s.replace(o,'[êe]tes|tux'))"
mutate "disclaimer_comma_clause_break" "EmuquTests/SafetyPhrasingMatrixTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Disclaimer.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Disclaimer.swift');s=p.read_text();o='unbounded: clauseMarks + commaClauseStarts + connectiveClauseEnds';assert s.count(o)==1;p.write_text(s.replace(o,'unbounded: clauseMarks + connectiveClauseEnds'))"
mutate "disclaimer_arabic_waw_clause" "EmuquTests/SafetyPhrasingMatrixTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Disclaimer.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Disclaimer.swift');s=p.read_text();o='latin: clauseWords + arabicClauseStarts';assert s.count(o)==1;p.write_text(s.replace(o,'latin: clauseWords'))"
mutate "disclaimer_ja_ko_connective" "EmuquTests/SafetyPhrasingMatrixTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Disclaimer.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Disclaimer.swift');s=p.read_text();o='+ commaClauseStarts + connectiveClauseEnds';assert s.count(o)==1;p.write_text(s.replace(o,'+ commaClauseStarts'))"
mutate "disclaimer_zh_fullwidth_comma" "EmuquTests/SafetyPhrasingMatrixTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Disclaimer.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Disclaimer.swift');s=p.read_text();o='[,，](?=';assert s.count(o)==1;p.write_text(s.replace(o,'[,](?='))"
mutate "disclaimer_list_comma_stays_negated" "EmuquTests/SafetyPhrasingMatrixTests" "Emuqu/Sources/Assistant/MedicalTermLexicon+Disclaimer.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon+Disclaimer.swift');s=p.read_text();o='[.!?;。！？；]';assert s.count(o)==1;p.write_text(s.replace(o,'[.!?;,。！？；]'))"
mutate "verifier_table_claim_column" "EmuquTests/ClaimStructureScopeTests" "Emuqu/Sources/Assistant/MetricsVerifier+Scope.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+Scope.swift');s=p.read_text();o='.filter { \$0 < NSMaxRange(range) }.count';assert s.count(o)==1;p.write_text(s.replace(o,'.filter { \$0 < range.location }.count'))"
mutate "recovery_scale_not_a_date" "EmuquTests/ClaimStructureScopeTests" "Emuqu/Sources/Assistant/MetricsVerifier+ClaimPlacement.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+ClaimPlacement.swift');s=p.read_text();o='(?:10|100)';assert s.count(o)==1;p.write_text(s.replace(o,'(?:10000|100000)'))"
mutate "jitter_not_unreceived" "EmuquTests/BeatTimelineTests" "Emuqu/Sources/Models/BeatTimeline.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/BeatTimeline.swift');s=p.read_text();o='if beat.isAfterRemovedBeat || margin - held >= arrivalJitterMs { held = margin }';assert s.count(o)==1;p.write_text(s.replace(o,'held = margin'))"
mutate "tally_decoupling_minimum" "EmuquTests/WorkoutLiveTrendsTallyTests" "Emuqu/Sources/Analysis/WorkoutLiveTrends.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/WorkoutLiveTrends.swift');s=p.read_text();o='let minimum = WorkoutAnalyzer.decouplingMinimumMovingSeconds';assert s.count(o)==1;p.write_text(s.replace(o,'let minimum = WorkoutLiveTrends.halfMetricsMinSeconds'))"
mutate "score_notice_on_empty_dashboard" "EmuquTests/PendingScoreChangeTests" "Emuqu/Sources/Utilities/PendingScoreChange.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Utilities/PendingScoreChange.swift');s=p.read_text();o='guard let shownSessionId else { return nil }';assert s.count(o)==1;p.write_text(s.replace(o,'guard let shownSessionId else { return read() }'))"
mutate "score_notice_any_session" "EmuquTests/PendingScoreChangeTests" "Emuqu/Sources/Utilities/PendingScoreChange.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Utilities/PendingScoreChange.swift');s=p.read_text();o='shownSessionId == entry.sessionId';assert s.count(o)==1;p.write_text(s.replace(o,'shownSessionId == nil || shownSessionId == entry.sessionId'))"
mutate "rehydrate_capped_samples" "EmuquTests/WorkoutBackupCoverageTests" "Emuqu/Sources/Collection/WorkoutRecorder+Finalizer.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutRecorder+Finalizer.swift');s=p.read_text();o='guard capture.sampleHeadTrimmed, let id';assert s.count(o)==1;p.write_text(s.replace(o,'guard !capture.sampleHeadTrimmed, let id'))"
mutate "coverage_samples" "EmuquTests/WorkoutBackupCoverageTests" "Emuqu/Sources/Collection/WorkoutSampleHistory.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutSampleHistory.swift');s=p.read_text();o='missing.append(\"samples\")';assert s.count(o)==1;p.write_text(s.replace(o,'missing.append(contentsOf: [String]())'))"
mutate "coverage_wrist" "EmuquTests/WorkoutBackupCoverageTests" "Emuqu/Sources/Collection/WorkoutSampleHistory.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutSampleHistory.swift');s=p.read_text();o='missing.append(\"wrist HR\")';assert s.count(o)==1;p.write_text(s.replace(o,'missing.append(contentsOf: [String]())'))"
mutate "coverage_track_replaced" "EmuquTests/WorkoutBackupCoverageTests" "Emuqu/Sources/Collection/WorkoutSampleHistory.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutSampleHistory.swift');s=p.read_text();o='if !trackReplaced, fixCount';assert s.count(o)==1;p.write_text(s.replace(o,'if fixCount'))"
mutate "merge_early_stop_bound" "EmuquTests/WorkoutBackupCoverageTests" "Emuqu/Sources/Collection/WorkoutSampleHistory.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutSampleHistory.swift');s=p.read_text();o='let bound = min(firstHeld - 1, lastOffset)';assert s.count(o)==1;p.write_text(s.replace(o,'let bound = firstHeld - 1'))"
mutate "breadcrumb_fuller" "EmuquTests/WorkoutBackupCoverageTests" "Emuqu/Sources/Services/BreadcrumbStore.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/BreadcrumbStore.swift');s=p.read_text();o='return live.fixes.count > (stored?.fixes.count ?? -1) ? live : stored';assert s.count(o)==1;p.write_text(s.replace(o,'return stored ?? live'))"
mutate "peak_records_wrist_source" "EmuquTests/WatchHeartRateProvenanceTests" "Emuqu/Sources/Collection/WorkoutHR.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutHR.swift');s=p.read_text();o='        peakHRFromWrist = fromWrist\n';assert s.count(o)==1;p.write_text(s.replace(o,'        peakHRFromWrist = false\n'))"
mutate "ai_hr_uploads_only_strap_source" "EmuquTests/CloudSessionPayloadHealthReadingsTests" "Emuqu/Sources/Storage/CloudSessionPayload.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudSessionPayload.swift');s=p.read_text();o='            return context[sourceKey] == strapHeartRateSource\n';assert s.count(o)==1;p.write_text(s.replace(o,'            return true\n'))"
mutate "watch_workout_rows_all_watch" "EmuquTests/CloudSessionPayloadHealthReadingsTests" "Emuqu/Sources/Storage/CloudSessionPayload.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudSessionPayload.swift');s=p.read_text();o='        if hasAppleWatchHeartRate(session) {\n';assert s.count(o)==1;p.write_text(s.replace(o,'        if !hasAppleWatchHeartRate(session) {\n'))"
mutate "payload_carries_watch_row_list" "EmuquTests/CloudSessionPayloadHealthReadingsTests" "Emuqu/Sources/Storage/CloudSessionPayload.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudSessionPayload.swift');s=p.read_text();o='        stripped.healthKitHROffsets = healthOffsets.isEmpty ? nil : healthOffsets.sorted()\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "crossing_hr_on_watch_row_stripped" "EmuquTests/CloudSessionPayloadHealthReadingsTests" "Emuqu/Sources/Storage/CloudSessionPayload.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudSessionPayload.swift');s=p.read_text();o='        stripped.firstAT1CrossingHR = nil\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "lap_spanning_watch_row_stripped" "EmuquTests/CloudSessionPayloadHealthReadingsTests" "Emuqu/Sources/Storage/CloudSessionPayload.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudSessionPayload.swift');s=p.read_text();o='watchHR || lap.spans(healthOffsets)';assert s.count(o)==1;p.write_text(s.replace(o,'watchHR'))"
mutate "restore_crossing_hr_same_crossing" "EmuquTests/CloudSessionPayloadHealthReadingsTests" "Emuqu/Sources/Storage/CloudSessionPayload.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudSessionPayload.swift');s=p.read_text();o='remote.firstAT1CrossingOffsetSec == local.firstAT1CrossingOffsetSec';assert s.count(o)==1;p.write_text(s.replace(o,'remote.firstAT1CrossingOffsetSec != local.firstAT1CrossingOffsetSec'))"
mutate "upload_keeps_nested_narrative_language" "EmuquTests/CloudSessionPayloadNestedFieldsTests" "Emuqu/Sources/Storage/CloudSessionPayload.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudSessionPayload.swift');s=p.read_text();o='stripped.narrativeLanguage = nil';assert s.count(o)==1;p.write_text(s.replace(o,'stripped.narrativeLanguage = snapshot.narrativeLanguage'))"
mutate "pedometer_distance_reaches_training_provider" "EmuquTests/WorkoutDistanceSourceTests" "Emuqu/Sources/Models/WorkoutDistanceSource.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/WorkoutDistanceSource.swift');s=p.read_text();o='if let distanceSource { return distanceSource == .pedometer }';assert s.count(o)==1;p.write_text(s.replace(o,'if let distanceSource { return distanceSource == .gps }'))"
mutate "unknown_distance_source_fails_open" "EmuquTests/WorkoutDistanceSourceTests" "Emuqu/Sources/Models/WorkoutDistanceSource.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/WorkoutDistanceSource.swift');s=p.read_text();o='return gpsPolyline == nil || recoveredAt != nil';assert s.count(o)==1;p.write_text(s.replace(o,'return false'))"
mutate "apple_health_distance_uploaded" "EmuquTests/WorkoutDistanceSourceTests" "Emuqu/Sources/Storage/CloudSessionPayload.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudSessionPayload.swift');s=p.read_text();o='        if metadata.distanceSource == .appleHealth { stripped.distanceMeters = nil }\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "live_pedometer_distance_reaches_training_provider" "EmuquTests/WorkoutDistanceSourceTests" "Emuqu/Sources/Assistant/Context/LiveWorkoutFeed.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Context/LiveWorkoutFeed.swift');s=p.read_text();o='        if sources.distanceFromPedometer { shaped.distanceMeters = 0 }';assert s.count(o)==1;p.write_text(s.replace(o,'        if sources.current == .footPod { shaped.distanceMeters = 0 }'))"
mutate "live_pedometer_rows_reach_training_provider" "EmuquTests/WorkoutDistanceSourceTests" "Emuqu/Sources/Assistant/Context/LiveWorkoutBroker.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Context/LiveWorkoutBroker.swift');s=p.read_text();o='let measured = pedometerOffsets.contains(row.offsetSec) ? shown.withoutDistanceAndPace() : shown';assert s.count(o)==1;p.write_text(s.replace(o,'let measured = pedometerOffsets.isEmpty ? shown.withoutDistanceAndPace() : shown'))"
mutate "coach_sheet_keeps_pedometer_pace" "EmuquTests/WorkoutDistanceSourceTests" "Emuqu/Sources/Assistant/WorkoutAIContext+Sharing.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/WorkoutAIContext+Sharing.swift');s=p.read_text();o='return limited.withoutPedometerDistance(distance)';assert s.count(o)==1;p.write_text(s.replace(o,'return distance.current == nil ? limited.withoutPedometerDistance(distance) : limited'))"
mutate "live_pedometer_mets_reach_training_provider" "EmuquTests/WorkoutDistanceSourceTests" "Emuqu/Sources/Assistant/Context/LiveWorkoutFeed.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Context/LiveWorkoutFeed.swift');s=p.read_text();o='            shaped.currentMETs = nil\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "coach_sheet_keeps_pedometer_mets" "EmuquTests/WorkoutDistanceSourceTests" "Emuqu/Sources/Assistant/WorkoutAIContext+Sharing.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/WorkoutAIContext+Sharing.swift');s=p.read_text();o='            limited.currentMETs = nil\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "apple_health_route_uploaded" "EmuquTests/WorkoutDistanceSourceTests" "Emuqu/Sources/Storage/CloudSessionPayload.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudSessionPayload.swift');s=p.read_text();o='        if metadata.routeMayBeFromAppleHealth {\n            stripped.gpsPolyline = nil';assert s.count(o)==1;p.write_text(s.replace(o,'        if !metadata.routeMayBeFromAppleHealth {\n            stripped.gpsPolyline = nil'))"
mutate "apple_health_route_not_restored" "EmuquTests/WorkoutDistanceSourceTests" "Emuqu/Sources/Storage/CloudSessionPayload.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudSessionPayload.swift');s=p.read_text();o='            restoreAppleHealthRoute(into: &metadata, from: local)\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "stored_pedometer_rows_reach_training_provider" "EmuquTests/StoredWorkoutSharingTests" "Emuqu/Sources/Storage/HealthDataShaping.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/HealthDataShaping.swift');s=p.read_text();o='return pedometerRows.contains(row.offsetSec) ? shown.withoutDistanceAndPace() : shown';assert s.count(o)==1;p.write_text(s.replace(o,'return shown'))"
mutate "stored_zones_keep_health_age" "EmuquTests/StoredWorkoutSharingTests" "Emuqu/Sources/Storage/HealthDataShaping.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/HealthDataShaping.swift');s=p.read_text();o='let snapshot = metadata.analysisSnapshot?.withHeartRateZones(zones ?? .withheld)';assert s.count(o)==1;p.write_text(s.replace(o,'let snapshot = metadata.analysisSnapshot'))"
mutate "watch_saved_route_reaches_training_provider" "EmuquTests/StoredWorkoutSharingTests" "Emuqu/Sources/Storage/HealthDataShaping.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/HealthDataShaping.swift');s=p.read_text();o='return routes.filter { !' + chr(36) + '0.mayBeFromAppleHealth }';assert s.count(o)==1;p.write_text(s.replace(o,'return routes'))"
mutate "unmarked_saved_route_reaches_training_provider" "EmuquTests/StoredWorkoutSharingTests" "Emuqu/Sources/Models/SavedRoute.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/SavedRoute.swift');s=p.read_text();o='routeFromAppleHealth != false';assert s.count(o)==1;p.write_text(s.replace(o,'routeFromAppleHealth == true'))"
mutate "stored_watch_trends_reach_training_provider" "EmuquTests/StoredWorkoutSharingTests" "Emuqu/Sources/Storage/HealthDataShaping.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/HealthDataShaping.swift');s=p.read_text();o='if !CloudSessionPayload.appleHealthHROffsets(session).isEmpty { return trendContextKeys }';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "watch_cue_reaches_training_provider" "EmuquTests/LiveCoachingSharingTests" "Emuqu/Sources/Assistant/Context/LiveWorkoutFeed.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Context/LiveWorkoutFeed.swift');s=p.read_text();o='recentCoachCues.filter(' + chr(92) + '.sharedWithoutAppleHealth)';assert s.count(o)==1;p.write_text(s.replace(o,'recentCoachCues'))"
mutate "watch_breach_count_reaches_training_provider" "EmuquTests/LiveCoachingSharingTests" "Emuqu/Sources/Assistant/Context/LiveWorkoutFeed.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Context/LiveWorkoutFeed.swift');s=p.read_text();o='thresholdBreachSec.filter { shown.contains(' + chr(36) + '0.key) }';assert s.count(o)==1;p.write_text(s.replace(o,'thresholdBreachSec'))"
mutate "watch_drift_reaches_training_provider" "EmuquTests/LiveCoachingSharingTests" "Emuqu/Sources/Assistant/Context/LiveWorkoutFeed.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Context/LiveWorkoutFeed.swift');s=p.read_text();o='shaped.liveHRDriftPercent = profile.trends.driftPercent';assert s.count(o)==1;p.write_text(s.replace(o,'shaped.liveHRDriftPercent = liveHRDriftPercent'))"
mutate "unshared_cue_marked_shared" "EmuquTests/LiveCoachingSharingTests" "Emuqu/Sources/Assistant/WorkoutTriggerEngine.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/WorkoutTriggerEngine.swift');s=p.read_text();o='event.sharedWithoutAppleHealth = rule.reads(context).isDisjoint(with: unshared)';assert s.count(o)==1;p.write_text(s.replace(o,'event.sharedWithoutAppleHealth = !unshared.isEmpty'))"
mutate "watch_route_named_in_stop_question" "EmuquTests/ConfirmationTargetTests" "Emuqu/Sources/Assistant/Facts/LiveCoachingFacts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/LiveCoachingFacts.swift');s=p.read_text();o='guard services.withholds(engaged) else { return stopDirectionsQuestion(engaged.destinationLabel) }';assert s.count(o)==1;p.write_text(s.replace(o,'return stopDirectionsQuestion(engaged.destinationLabel)'))"
mutate "stored_trends_not_restored_after_pull" "EmuquTests/StoredWorkoutSharingTests" "Emuqu/Sources/Storage/CloudSessionPayload.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudSessionPayload.swift');s=p.read_text();o='\n        .union(HealthDataShaping.trendContextKeys)';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "watch_route_restored_after_trim" "EmuquTests/StoredWorkoutSharingTests" "Emuqu/Sources/Storage/CloudSessionPayload.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudSessionPayload.swift');s=p.read_text();o='        if sameSpan {\n            restoreAppleHealthRoute(into: &metadata, from: local)\n';assert s.count(o)==1;p.write_text(s.replace(o,'        restoreAppleHealthRoute(into: &metadata, from: local)\n        if sameSpan {\n'))"
mutate "recovered_watch_route_unmarked" "EmuquTests/WorkoutDistanceSourceTests" "Emuqu/Sources/Services/WorkoutRecoveryService.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/WorkoutRecoveryService.swift');s=p.read_text();o='        metadata.routeFromAppleHealth = fromAppleHealth\n';assert s.count(o)==1;p.write_text(s.replace(o,'        metadata.routeFromAppleHealth = false\n'))"
mutate "pasteboard_expiry_one_minute" "EmuquTests/PrivacyControlsTests" "Emuqu/Sources/Views/Utilities/PasteboardWriter.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Views/Utilities/PasteboardWriter.swift');s=p.read_text();o='.expirationDate: now.addingTimeInterval(expirySeconds)';assert s.count(o)==1;p.write_text(s.replace(o,'.expirationDate: now.addingTimeInterval(60)'))"
mutate "coach_alert_silent_in_pocket" "EmuquTests/HapticCuePlayerTests" "Emuqu/Sources/Services/HapticCuePlayer.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/HapticCuePlayer.swift');s=p.read_text();o='case .workoutStarted, .readingComplete, .coachAlert: true';assert s.count(o)==1;p.write_text(s.replace(o,'case .workoutStarted, .readingComplete: true\n            case .coachAlert: false'))"
mutate "hrr_from_wrist_stop_not_strap" "EmuquTests/WatchHeartRateProvenanceTests" "Emuqu/Sources/Analysis/HRRCaptureService.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/HRRCaptureService.swift');s=p.read_text();o='let provenance = reference.fromWatch && sample.provenance == .strap ? .watchSamples : sample.provenance';assert s.count(o)==1;p.write_text(s.replace(o,'let provenance = sample.provenance'))"
mutate "stop_hr_live_wrist_source" "EmuquTests/WatchHeartRateProvenanceTests" "Emuqu/Sources/Collection/WorkoutRecorder+Stop.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutRecorder+Stop.swift');s=p.read_text();o='        if let live, live > 0 { return liveFromWrist }\n';assert s.count(o)==1;p.write_text(s.replace(o,'        if let live, live > 0 { return false }\n'))"
mutate "ai_snapshot_writes_peak_source" "EmuquTests/WatchHeartRateProvenanceTests" "Emuqu/Sources/Collection/WorkoutSessionLifecycle+Metrics.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutSessionLifecycle+Metrics.swift');s=p.read_text();o='(\"peak_hr_source\", snap.peakHRFromWatch.map(CloudSessionPayload.heartRateSource))';assert s.count(o)==1;p.write_text(s.replace(o,'(\"peak_hr_origin\", snap.peakHRFromWatch.map(CloudSessionPayload.heartRateSource))'))"
mutate "scrub_v6_skips_records" "EmuquTests/CloudSessionPayloadHealthReadingsTests" "Emuqu/Sources/Storage/CloudHealthScrubCoordinator.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudHealthScrubCoordinator.swift');s=p.read_text();o='        uploaded.map(\.uuidString).sorted()';assert s.count(o)==1;p.write_text(s.replace(o,'        Array(uploaded.map(\.uuidString).sorted().dropLast())'))"
mutate "interval_ms_header_missed" "EmuquTests/RRDataImporterTests" \
    "Emuqu/Sources/Import/RRDataImporter+CSV.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/RRDataImporter+CSV.swift');s=p.read_text();o=' || words == [\"interval\", \"ms\"]';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "hrv_fields_omit_nadir" "EmuquTests/RecordFieldDiscoverabilityTests" "Emuqu/Sources/Assistant/Facts/RecordFields.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/RecordFields.swift');s=p.read_text();o='\"overnight_nadir_hr_bpm\", \"overnight_nadir_at_iso\",';assert s.count(o)==1;p.write_text(s.replace(o,'\"overnight_nadir_at_iso\",'))"
mutate "vitals_recent_dropped_from_catalog" "EmuquTests/RecordFieldDiscoverabilityTests" "Emuqu/Sources/Assistant/Facts/VitalsFacts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/VitalsFacts.swift');s=p.read_text();o='            vitalsRecentPeriodEntry,\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "get_vitals_period_reads_one_date" "EmuquTests/RecordFieldDiscoverabilityTests" "Emuqu/Sources/Assistant/Facts/CompactToolRouter+Resolvers.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/CompactToolRouter+Resolvers.swift');s=p.read_text();o='\"vitals.recent(';assert s.count(o)==1;p.write_text(s.replace(o,'\"vitals.by_date('))"
mutate "get_hrv_hides_heart_rate" "EmuquTests/RecordFieldDiscoverabilityTests" "Emuqu/Sources/Assistant/Facts/CompactToolRouter.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/CompactToolRouter.swift');s=p.read_text();o='HRV and overnight heart rate (RMSSD, nadir, lowest, mean and max heart rate per night) lookup.';assert s.count(o)==1;p.write_text(s.replace(o,'HRV (RMSSD) lookup.'))"
mutate "blind_refusal_never_reasked" "EmuquTests/BlindRefusalPolicyTests" "Emuqu/Sources/Assistant/ViewModel/AssistantToolRunner+ReplyChecks.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ViewModel/AssistantToolRunner+ReplyChecks.swift');s=p.read_text();o='guard !state.reaskedBlindRefusal, owner.liveTurnIndex';assert s.count(o)==1;p.write_text(s.replace(o,'guard state.reaskedBlindRefusal, owner.liveTurnIndex'))"
mutate "blind_refusal_reasks_after_lookup" "EmuquTests/BlindRefusalPolicyTests" "Emuqu/Sources/Assistant/ViewModel/BlindRefusalPolicy.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ViewModel/BlindRefusalPolicy.swift');s=p.read_text();o='guard isRefusal(roundText), !lookedUp else';assert s.count(o)==1;p.write_text(s.replace(o,'guard isRefusal(roundText) else'))"
mutate "blind_refusal_stays_on_screen" "EmuquTests/BlindRefusalPolicyTests" "Emuqu/Sources/Assistant/ViewModel/AssistantToolRunner+ReplyChecks.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ViewModel/AssistantToolRunner+ReplyChecks.swift');s=p.read_text();o='        buffer.rewindToRoundStart()\n        return reask';assert s.count(o)==1;p.write_text(s.replace(o,'        return reask'))"

mutate "session_recent_keeps_partial_nights" "EmuquTests/SessionRecordReachTests" "Emuqu/Sources/Assistant/Facts/SessionNamespace+Recent.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/SessionNamespace+Recent.swift');s=p.read_text();o='let all = overnightEntries()';assert s.count(o)==1;p.write_text(s.replace(o,'let all = overnightEntries().filter { entry in entry.isReliableForHRVAggregates }'))"
mutate "overnight_record_carries_provenance" "EmuquTests/SessionRecordReachTests" "Emuqu/Sources/Assistant/Facts/SessionFacts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/SessionFacts.swift');s=p.read_text();o='return identity.merging(overnightProvenanceFields(session)) { current, _ in current }';assert s.count(o)==1;p.write_text(s.replace(o,'return identity'))"
mutate "workout_record_carries_detail_fields" "EmuquTests/SessionRecordReachTests" "Emuqu/Sources/Assistant/Facts/SessionNamespace+WorkoutRecord.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/SessionNamespace+WorkoutRecord.swift');s=p.read_text();o='record.merge(workoutDetailFields(s, meta: meta)) { current, _ in current }';assert s.count(o)==1;p.write_text(s.replace(o,'_ = workoutDetailFields(s, meta: meta)'))"
mutate "workout_average_pace_per_km" "EmuquTests/SessionRecordReachTests" "Emuqu/Sources/Assistant/Facts/SessionNamespace+WorkoutDetail.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/SessionNamespace+WorkoutDetail.swift');s=p.read_text();o='return active / (distance / 1_000)';assert s.count(o)==1;p.write_text(s.replace(o,'return active / distance'))"
mutate "workout_splits_in_record" "EmuquTests/SessionRecordReachTests" "Emuqu/Sources/Assistant/Facts/SessionNamespace+WorkoutDetail.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/SessionNamespace+WorkoutDetail.swift');s=p.read_text();o='.prefix(maxRecordSplits).map(splitRecord)';assert s.count(o)==1;p.write_text(s.replace(o,'.prefix(0).map(splitRecord)'))"
mutate "workout_split_cap" "EmuquTests/SessionRecordReachTests" "Emuqu/Sources/Assistant/Facts/SessionNamespace+WorkoutDetail.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/SessionNamespace+WorkoutDetail.swift');s=p.read_text();o='static let maxRecordSplits = 25';assert s.count(o)==1;p.write_text(s.replace(o,'static let maxRecordSplits = 50'))"
mutate "rowing_drag_factor" "EmuquTests/SessionRecordReachTests" "Emuqu/Sources/Assistant/Facts/SessionNamespace+WorkoutDetail.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/SessionNamespace+WorkoutDetail.swift');s=p.read_text();o='meta?.dragFactor.map(FactValue.integer)';assert s.count(o)==1;p.write_text(s.replace(o,'meta?.strokeCount.map(FactValue.integer)'))"
mutate "workout_intensity_factor" "EmuquTests/SessionRecordReachTests" "Emuqu/Sources/Assistant/Facts/SessionNamespace+WorkoutDetail.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/SessionNamespace+WorkoutDetail.swift');s=p.read_text();o='meta?.intensityFactor.map(FactValue.double)';assert s.count(o)==1;p.write_text(s.replace(o,'meta?.variabilityIndex.map(FactValue.double)'))"
mutate "workout_notes" "EmuquTests/SessionRecordReachTests" "Emuqu/Sources/Assistant/Facts/SessionNamespace+WorkoutDetail.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/SessionNamespace+WorkoutDetail.swift');s=p.read_text();o='nonEmpty(s.notes)';assert s.count(o)==1;p.write_text(s.replace(o,'nonEmpty(nil)'))"
mutate "workout_own_hrv" "EmuquTests/SessionRecordReachTests" "Emuqu/Sources/Assistant/Facts/SessionNamespace+WorkoutDetail.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/SessionNamespace+WorkoutDetail.swift');s=p.read_text();o='.double(result.timeDomain.rmssd)';assert s.count(o)==1;p.write_text(s.replace(o,'.double(result.timeDomain.sdnn)'))"
mutate "session_by_id_workout_points_at_workout_by_id" "EmuquTests/SessionRecordReachTests" "Emuqu/Sources/Assistant/Facts/SessionFacts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/SessionFacts.swift');s=p.read_text();o='let instead = entry.sessionType == .workout';assert s.count(o)==1;p.write_text(s.replace(o,'let instead = entry.sessionType == .nap'))"
mutate "hrv_record_peak_capacity" "EmuquTests/NightRecordReachTests" "Emuqu/Sources/Assistant/Facts/HRVFacts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/HRVFacts.swift');s=p.read_text();o='peak.peakRMSSD)';assert s.count(o)==1;p.write_text(s.replace(o,'peak.peakSDNN)'))"
mutate "hrv_record_window_classification" "EmuquTests/NightRecordReachTests" "Emuqu/Sources/Assistant/Facts/HRVFacts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/HRVFacts.swift');s=p.read_text();o='analysis.windowClassification.map';assert s.count(o)==1;p.write_text(s.replace(o,'analysis.windowSelectionReason.map'))"
mutate "hrv_timeline_heart_rate" "EmuquTests/NightRecordReachTests" "Emuqu/Sources/Assistant/Facts/HRVNamespace+Timeline.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/HRVNamespace+Timeline.swift');s=p.read_text();o='(600_000 / meanRR)';assert s.count(o)==1;p.write_text(s.replace(o,'(60_000 / meanRR)'))"
mutate "sleep_record_wake_time" "EmuquTests/NightRecordReachTests" "Emuqu/Sources/Assistant/Facts/SleepNamespace+Timing.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/SleepNamespace+Timing.swift');s=p.read_text();o='sleep.sleepEnd.map';assert s.count(o)==1;p.write_text(s.replace(o,'sleep.sleepStart.map'))"
mutate "recovery_feeling_without_a_score" "EmuquTests/NightRecordReachTests" "Emuqu/Sources/Assistant/Facts/RecoveryFacts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/RecoveryFacts.swift');s=p.read_text();o='recoveryScore != nil ||';assert s.count(o)==1;p.write_text(s.replace(o,'recoveryScore != nil &&'))"
mutate "recovery_breakdown_spo2_penalty" "EmuquTests/NightRecordReachTests" "Emuqu/Sources/Assistant/Facts/RecoveryNamespace+Breakdown.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/RecoveryNamespace+Breakdown.swift');s=p.read_text();o='.boolean(breakdown.spo2PenaltyApplied)';assert s.count(o)==1;p.write_text(s.replace(o,'.boolean(false)'))"
mutate "hrv_readings_every_reading_of_a_day" "EmuquTests/NightRecordReachTests" "Emuqu/Sources/Assistant/Facts/HRVNamespace+Timeline.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/HRVNamespace+Timeline.swift');s=p.read_text();o='OvernightArchive.readings(on: iso, archive: archive).compactMap';assert s.count(o)==1;p.write_text(s.replace(o,'OvernightArchive.readings(on: iso, archive: archive).prefix(2).compactMap'))"
mutate "dated_month_ends_after_its_last_day" "EmuquTests/PeriodAndTagReachTests" "Emuqu/Sources/Assistant/Facts/PeriodParser+Explicit.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/PeriodParser+Explicit.swift');s=p.read_text();o='localDayCalendar.date(byAdding: component, value: 1, to: start)';assert s.count(o)==1;p.write_text(s.replace(o,'localDayCalendar.date(byAdding: component, value: 2, to: start)'))"
mutate "list_projection_keeps_the_asked_field" "EmuquTests/PeriodAndTagReachTests" "Emuqu/Sources/Assistant/Facts/FactListShaping.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/FactListShaping.swift');s=p.read_text();o='kept[path.rendered] = value';assert s.count(o)==1;p.write_text(s.replace(o,'kept[path.rendered] = nil'))"
mutate "tags_filed_by_midpoint_day" "EmuquTests/PeriodAndTagReachTests" "Emuqu/Sources/Assistant/Facts/LiveHRVFacts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/LiveHRVFacts.swift');s=p.read_text();o='OvernightArchive.midpoint(of: entry)';assert s.count(o)==1;p.write_text(s.replace(o,'entry.date'))"
mutate "sport_filter_picks_the_days_run" "EmuquTests/WorkoutReachTests" "Emuqu/Sources/Assistant/Facts/WorkoutNamespace+Selection.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/WorkoutNamespace+Selection.swift');s=p.read_text();o='{ sport.keeps(\$0) }';assert s.count(o)==1;p.write_text(s.replace(o,'{ !sport.keeps(\$0) }'))"
mutate "workout_by_id_reads_that_workout" "EmuquTests/WorkoutReachTests" "Emuqu/Sources/Assistant/Facts/WorkoutNamespace+Selection.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/WorkoutNamespace+Selection.swift');s=p.read_text();o='.sessionId == uuid })';assert s.count(o)==1;p.write_text(s.replace(o,'.sessionId != uuid })'))"
mutate "record_counts_the_days_workouts" "EmuquTests/WorkoutReachTests" "Emuqu/Sources/Assistant/Facts/WorkoutNamespace+Selection.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/WorkoutNamespace+Selection.swift');s=p.read_text();o='.integer(max(day.count, 1))';assert s.count(o)==1;p.write_text(s.replace(o,'.integer(1)'))"
mutate "get_workout_id_reaches_every_variant" "EmuquTests/WorkoutReachTests" "Emuqu/Sources/Assistant/Facts/CompactToolRouter+Resolvers.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/CompactToolRouter+Resolvers.swift');s=p.read_text();o='{ return id }';assert s.count(o)==1;p.write_text(s.replace(o,'{ _ = id }'))"
mutate "workout_list_filters_by_sport" "EmuquTests/WorkoutReachTests" "Emuqu/Sources/Assistant/Facts/WorkoutSelector.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/WorkoutSelector.swift');s=p.read_text();o='sport.map { \$0.keeps(session) } ?? true';assert s.count(o)==1;p.write_text(s.replace(o,'true'))"
mutate "grounding_never_reasked" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ViewModel/AssistantToolRunner+ReplyChecks.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ViewModel/AssistantToolRunner+ReplyChecks.swift');s=p.read_text();o='if mayReask, !state.reaskedUngrounded, AppleBackgroundAllowance';assert s.count(o)==1;p.write_text(s.replace(o,'if mayReask, state.reaskedUngrounded, AppleBackgroundAllowance'))"
mutate "grounding_misses_invented_numbers" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding.swift');s=p.read_text();o='return stated.filter { !grounded.contains(\$0) && !isDerived(\$0, from: grounded) }';assert s.count(o)==1;p.write_text(s.replace(o,'return stated.filter { false && !isDerived(\$0, from: grounded) }'))"
mutate "grounding_without_unit_conversion" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding.swift');s=p.read_text();o='1 / UnitConstants.metersPerMile, ';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "grounding_converts_into_any_unit" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding.swift');s=p.read_text();o='        default: [1]';assert s.count(o)==1;p.write_text(s.replace(o,'        default: [1, 1 / 60, 60]'))"
mutate "grounding_checks_general_norms" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding.swift');s=p.read_text();o='if hasAGeneralNormMarker(clause) { return [] }';assert s.count(o)==1;p.write_text(s.replace(o,'if hasAGeneralNormMarker(clause) && false { return [] }'))"
mutate "grounding_norm_exempts_the_whole_sentence" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding.swift');s=p.read_text();o='return replyClauses(sentence).flatMap(numbersAboutTheUser(inClause:))';assert s.count(o)==1;p.write_text(s.replace(o,'return numbersAboutTheUser(inClause: sentence)'))"
mutate "grounding_norm_exempts_the_users_numbers" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding.swift');s=p.read_text();o='compiledPattern(usersDataMarker, options: [.caseInsensitive])';assert s.count(o)==1;p.write_text(s.replace(o,'compiledPattern(usersDataMarker, options: [])'))"
mutate "grounding_exempts_a_norm_said_about_you" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding.swift');s=p.read_text();o='to|sit|average';assert s.count(o)==1;p.write_text(s.replace(o,'to|xsit|average'))"
mutate "grounding_reads_only_ascii_digits" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/SpelledNumberNormalizer.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/SpelledNumberNormalizer.swift');s=p.read_text();o='numericType == .decimal';assert s.count(o)==1;p.write_text(s.replace(o,'numericType == .digit'))"
mutate "grounding_cuts_with_unfolded_digits" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift');s=p.read_text();o='let reply = SpelledNumberNormalizer.normalizeWithRewrites(reply).text';assert s.count(o)==1;p.write_text(s.replace(o,'let reply = String(reply)'))"
mutate "grounding_reads_digits_only" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift');s=p.read_text();o='let reply = SpelledNumberNormalizer.normalizeWithRewrites(reply).text';assert s.count(o)==1;p.write_text(s.replace(o,'let reply = DigitFolding.folded(reply)'))"
mutate "grounding_reads_may_the_verb_as_a_month" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift');s=p.read_text();o='|(?-i:';assert s.count(o)==1;p.write_text(s.replace(o,'|(?i:'))"
mutate "grounding_reads_month_prefixes_as_months" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift');s=p.read_text();o='|dec(?:ember)?)';assert s.count(o)==1;p.write_text(s.replace(o,'|dec(?:ember)?[a-z]*)'))"
mutate "grounding_reads_any_number_by_a_month_as_a_day" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift');s=p.read_text();o='(1 ... 31).contains(value)';assert s.count(o)==1;p.write_text(s.replace(o,'(1 ... 3100).contains(value)'))"
mutate "grounding_skips_scores_out_of_a_scale" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift');s=p.read_text();o=' + scaleScores(in: reply)';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "grounding_reads_a_date_as_a_score" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift');s=p.read_text();o='(5|10|100)';assert s.count(o)==1;p.write_text(s.replace(o,'(5|10|100|30)'))"
mutate "coach_line_speaks_ungrounded_numbers" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/VoiceConversationController+Control.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/VoiceConversationController+Control.swift');s=p.read_text();o='guard !ungrounded.isEmpty else { return line }';assert s.count(o)==1;p.write_text(s.replace(o,'guard ungrounded.isEmpty else { return line }'))"
mutate "grounding_skips_numbers_after_kana" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift');s=p.read_text();o='Script=Cyrillic}';assert s.count(o)==1;p.write_text(s.replace(o,'Script=Cyrillic}ぁ-ヿ一-鿿'))"
mutate "grounding_drops_a_numbers_sign" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift');s=p.read_text();o='(?:[-−](?=';assert s.count(o)==1;p.write_text(s.replace(o,'(?:[-−](?!'))"
mutate "grounding_skips_range_ends" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift');s=p.read_text();o='return [1, 2].compactMap';assert s.count(o)==1;p.write_text(s.replace(o,'return [0].compactMap'))"
mutate "grounding_range_end_unit_from_itself" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift');s=p.read_text();o='unitFrom: unitStart ?? end.upperBound';assert s.count(o)==1;p.write_text(s.replace(o,'unitFrom: unitStart.map { _ in end.upperBound } ?? end.upperBound'))"
mutate "grounding_hides_numbers_before_a_rate" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift');s=p.read_text();o='private static let statedNumberPattern = notAfter + ';assert s.count(o)==1;p.write_text(s.replace(o,'private static let statedNumberPattern = \"(?!.*/)\" + notAfter + '))"
mutate "grounding_counts_negatives_as_small" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift');s=p.read_text();o='(0 ... 12).contains(value)';assert s.count(o)==1;p.write_text(s.replace(o,'value <= 12'))"
mutate "grounding_derives_unsigned_only" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding.swift');s=p.read_text();o='abs(abs(value) - abs(number.value)) <= number.halfStep';assert s.count(o)==1;p.write_text(s.replace(o,'abs(abs(value) - number.value) <= number.halfStep'))"
mutate "grounding_reads_cjk_dates_as_values" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift');s=p.read_text();o=', cjkDateOrClockAfter]';assert s.count(o)==1;p.write_text(s.replace(o,']'))"
mutate "grounding_unit_swallows_kana" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift');s=p.read_text();o='.isLetter && ';assert s.count(o)==1;p.write_text(s.replace(o,'.isLetter || '))"
mutate "grounding_cuts_a_whole_cjk_paragraph" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding.swift');s=p.read_text();o='!endsWithAnAbbreviation(current)) || ';assert s.count(o)==1;p.write_text(s.replace(o,'!endsWithAnAbbreviation(current)) && '))"
mutate "grounding_misses_cjk_durations" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift');s=p.read_text();o='?|時間|小时';assert s.count(o)==1;p.write_text(s.replace(o,'?|小时'))"
mutate "verifier_reads_only_ascii_digits" "EmuquTests/ChatNumberVerificationTests" "Emuqu/Sources/Assistant/SpelledNumberNormalizer.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/SpelledNumberNormalizer.swift');s=p.read_text();o='(spelled + DigitFolding.foldedRuns(in: text))';assert s.count(o)==1;p.write_text(s.replace(o,'(spelled + DigitFolding.foldedRuns(in: \"\"))'))"
mutate "sleep_marker_in_later_clause_exempts_claim" "EmuquTests/SleepClaimVerificationTests" "Emuqu/Sources/Assistant/MetricsVerifier+ClaimPlacement.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+ClaimPlacement.swift');s=p.read_text();o='let end = throughClause ? clauseEnd(after: claim, in: sentence, ns: structure.text) : NSMaxRange(sentence)';assert s.count(o)==1;p.write_text(s.replace(o,'let end = throughClause ? NSMaxRange(sentence) : NSMaxRange(sentence)'))"
mutate "voice_speaks_numbers_before_the_check" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ViewModel/StreamTextBuffer.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ViewModel/StreamTextBuffer.swift');s=p.read_text();o='!holdsTextForTheTurnCheck(owner.turns[index].text) {';assert s.count(o)==1;p.write_text(s.replace(o,'true {'))"
mutate "stored_passthrough" "EmuquTests/StoredRecordReachTests" "Emuqu/Sources/Assistant/Facts/StoredSessionTree.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/StoredSessionTree.swift');s=p.read_text();o='case let .only(keys): keys[key]';assert s.count(o)==1;p.write_text(s.replace(o,'case .only: .whole'))"
mutate "stored_deny_gps_track" "EmuquTests/StoredRecordReachTests" "Emuqu/Sources/Assistant/Facts/StoredSessionTree.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/StoredSessionTree.swift');s=p.read_text();o='\"sport\", \"distanceMeters\",';assert s.count(o)==1;p.write_text(s.replace(o,'\"sport\", \"gpsPolyline\", \"distanceMeters\",'))"
mutate "stored_midpoint_filing" "EmuquTests/StoredRecordReachTests" "Emuqu/Sources/Assistant/Facts/StoredRecordNamespace.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/StoredRecordNamespace.swift');s=p.read_text();o=': OvernightArchive.midpoint(of: entry)';assert s.count(o)==1;p.write_text(s.replace(o,': entry.date'))"
mutate "stored_kind_filter" "EmuquTests/StoredRecordReachTests" "Emuqu/Sources/Assistant/Facts/StoredRecordNamespace.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/StoredRecordNamespace.swift');s=p.read_text();o='entry.sessionType == kind';assert s.count(o)==1;p.write_text(s.replace(o,'entry.sessionType != kind'))"
mutate "stored_period_newest_first" "EmuquTests/StoredRecordReachTests" "Emuqu/Sources/Assistant/Facts/StoredRecordNamespace.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/StoredRecordNamespace.swift');s=p.read_text();o='lhs.date > rhs.date';assert s.count(o)==1;p.write_text(s.replace(o,'lhs.date < rhs.date'))"
mutate "stored_tool_by_id" "EmuquTests/StoredRecordReachTests" "Emuqu/Sources/Assistant/Facts/CompactToolRouter+Resolvers.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/CompactToolRouter+Resolvers.swift');s=p.read_text();o='stored.by_id(';assert s.count(o)==1;p.write_text(s.replace(o,'stored.by_ix('))"
mutate "stored_namespace_registered" "EmuquTests/StoredRecordReachTests" "Emuqu/Sources/Assistant/Facts/AppFactResolver.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/AppFactResolver.swift');s=p.read_text();o='registry.register(StoredRecordNamespace(archive: archive, now: now))';assert s.count(o)==1;p.write_text(s.replace(o,'_ = StoredRecordNamespace(archive: archive, now: now)'))"
mutate "analyze_trend_slope" "EmuquTests/AnalyzeDataTests" "Emuqu/Sources/Assistant/Facts/AnalyzeDataMath.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/AnalyzeDataMath.swift');s=p.read_text();o='return covariance / spreadX';assert s.count(o)==1;p.write_text(s.replace(o,'return covariance / spreadX / 2'))"
mutate "analyze_mean" "EmuquTests/AnalyzeDataTests" "Emuqu/Sources/Assistant/Facts/AnalyzeDataMath.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/AnalyzeDataMath.swift');s=p.read_text();o='amounts.reduce(0, +) / Double(amounts.count)';assert s.count(o)==1;p.write_text(s.replace(o,'amounts.reduce(0, +) / Double(amounts.count + 1)'))"
mutate "analyze_percent_change" "EmuquTests/AnalyzeDataTests" "Emuqu/Sources/Assistant/Facts/AnalyzeDataMath.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/AnalyzeDataMath.swift');s=p.read_text();o='abs(first) * 100';assert s.count(o)==1;p.write_text(s.replace(o,'abs(first) * 10'))"
mutate "analyze_sample_stdev" "EmuquTests/AnalyzeDataTests" "Emuqu/Sources/Assistant/Facts/AnalyzeDataMath.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/AnalyzeDataMath.swift');s=p.read_text();o='Double(amounts.count - 1)';assert s.count(o)==1;p.write_text(s.replace(o,'Double(amounts.count)'))"
mutate "analyze_min_with_date" "EmuquTests/AnalyzeDataTests" "Emuqu/Sources/Assistant/Facts/AnalyzeDataReport.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/AnalyzeDataReport.swift');s=p.read_text();o='points.min(by:';assert s.count(o)==1;p.write_text(s.replace(o,'points.max(by:'))"
mutate "analyze_difference_direction" "EmuquTests/AnalyzeDataTests" "Emuqu/Sources/Assistant/Facts/AnalyzeDataReport.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/AnalyzeDataReport.swift');s=p.read_text();o='second - first, places';assert s.count(o)==1;p.write_text(s.replace(o,'first - second, places'))"
mutate "analyze_recorded_day_without_value" "EmuquTests/AnalyzeDataTests" "Emuqu/Sources/Assistant/Facts/AnalyzeDataReport.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/AnalyzeDataReport.swift');s=p.read_text();o='union(recordedDays)';assert s.count(o)==1;p.write_text(s.replace(o,'union([])'))"
mutate "analyze_compare_periods_second_mean" "EmuquTests/AnalyzeDataTests" "Emuqu/Sources/Assistant/Facts/CompactToolRouter+AnalyzeData.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/CompactToolRouter+AnalyzeData.swift');s=p.read_text();o='analyzeDataMean(seriesB';assert s.count(o)==1;p.write_text(s.replace(o,'analyzeDataMean(seriesA'))"
mutate "analyze_sport_filter" "EmuquTests/AnalyzeDataTests" "Emuqu/Sources/Assistant/Facts/CompactToolRouter+AnalyzeData.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/CompactToolRouter+AnalyzeData.swift');s=p.read_text();o='source == .workout ? Self';assert s.count(o)==1;p.write_text(s.replace(o,'source == .hrv ? Self'))"
# A night with no window falls back on the morning route's sync analysis; it
# must read as the whole recording, or a noisy night is scored as good.
mutate "morning_fallback_unstamped" "EmuquTests/MorningProcessingServiceTests" "Emuqu/Sources/Analysis/HRVAnalysisPipeline.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/HRVAnalysisPipeline.swift');s=p.read_text();o='        attachFullSessionMetadata(&result, series: series)\n        result.peakCapacity = peakCapacity\n        return result';assert s.count(o)==1;p.write_text(s.replace(o,'        result.peakCapacity = peakCapacity\n        return result'))"
# Sync over an unread archive index drops queued uploads and overwrites local
# sessions with their iCloud copies; it must wait for the index.
mutate "sync_over_unread_index" "EmuquTests/CompletionClaimTests" "Emuqu/Sources/Storage/CloudKitSyncManager+FullSync.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudKitSyncManager+FullSync.swift');s=p.read_text();o='if !archive.hasCompleteIndexes { return \"the archive index';assert s.count(o)==1;p.write_text(s.replace(o,'if !archive.hasCompleteIndexes && archive.hasCompleteIndexes { return \"the archive index'))"
# A session file on disk exists while the index that lists it is unread.
mutate "exists_ignores_unread_index" "EmuquTests/CompletionClaimTests" "Emuqu/Sources/Storage/ArchiveStore.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/ArchiveStore.swift');s=p.read_text();o='return state.fileManager.fileExists(atPath: file.path)';assert s.count(o)==1;p.write_text(s.replace(o,'return state.fileManager.fileExists(atPath: file.path) && false'))"
# Boot adopts no session file over an unread index or deleted list.
mutate "orphans_adopted_over_unread_index" "EmuquTests/CompletionClaimTests" "Emuqu/Sources/Storage/SessionArchive+OrphanFiles.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/SessionArchive+OrphanFiles.swift');s=p.read_text();o='state.indexReadFailed || state.deletedIndexReadFailed';assert s.count(o)==1;p.write_text(s.replace(o,'state.deletedIndexReadFailed'))"
mutate "orphans_adopted_over_unread_deleted_list" "EmuquTests/CompletionClaimTests" "Emuqu/Sources/Storage/SessionArchive+OrphanFiles.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/SessionArchive+OrphanFiles.swift');s=p.read_text();o='state.indexReadFailed || state.deletedIndexReadFailed';assert s.count(o)==1;p.write_text(s.replace(o,'state.indexReadFailed'))"
mutate "complete_indexes_ignore_deleted_list" "EmuquTests/CompletionClaimTests" "Emuqu/Sources/Storage/ArchiveIndexIO.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/ArchiveIndexIO.swift');s=p.read_text();o=' && !deletedIndexReadFailed }';assert s.count(o)==1;p.write_text(s.replace(o,' }'))"
# Once the index reads after unlock, sync is told to run.
mutate "unlock_reload_does_not_announce" "EmuquTests/CompletionClaimTests" "Emuqu/Sources/Storage/SessionArchive.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/SessionArchive.swift');s=p.read_text();o='NotificationCenter.default.post(name: .flowRecoveryArchiveIndexLoaded, object: self)';assert s.count(o)==1;p.write_text(s.replace(o,''))"
# A dense stream with a dropout must download the strap's recording, not mark
# it saved for the next arming to clear.
mutate "dense_stream_gap_skips_fetch" "EmuquTests/WorkoutTickLogicTests" "Emuqu/Sources/Collection/WorkoutRecorder+DeviceFetch.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutRecorder+DeviceFetch.swift');s=p.read_text();o='guard longestGapMs < DeviceFetchDecision.fillableGapMs else {';assert s.count(o)==1;p.write_text(s.replace(o,'guard longestGapMs < Int64.max else {'))"
# A stop for another account must not settle an unsent deletion of a session
# deleted forever; only iCloud's confirmation or a gone zone does.
mutate "tombstone_settled_by_account_reset" "EmuquTests/CloudKitSyncManagerTests" "Emuqu/Sources/Storage/CloudDeletionCoordinator+SessionTombstones.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudDeletionCoordinator+SessionTombstones.swift');s=p.read_text();o='return confirmed || !manager.iCloudMayHoldSessions';assert s.count(o)==1;p.write_text(s.replace(o,'return confirmed || (manager.lastSyncDate == nil && !manager.zoneCreated)'))"
# Every web-search query passes the screen: one carrying a figure or a sex is
# refused before anything goes to Tavily.
mutate "web_search_query_unscreened" "EmuquTests/WebSearchQueryScreenTests" "Emuqu/Sources/Services/WebSearchQueryScreen.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/WebSearchQueryScreen.swift');s=p.read_text();o='        if let refusal = refusal(for: query) { throw refusal }\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
# A number spelled out in a shipped language is a figure too.
mutate "web_search_number_words_pass" "EmuquTests/WebSearchQueryScreenTests" "Emuqu/Sources/Services/WebSearchQueryScreen.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/WebSearchQueryScreen.swift');s=p.read_text();o='if queryWords.contains(where: { SpelledNumberWords.isNumberWord(\$0, in: languages) }) { return .figure }';assert s.count(o)==1;p.write_text(s.replace(o,'_ = languages'))"
# Number words count only in the languages the query is written in, or the
# Norwegian "to" refuses an English "how to".
mutate "web_search_number_words_every_language" "EmuquTests/WebSearchQueryScreenTests" "Emuqu/Sources/Services/SpelledNumberWords.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SpelledNumberWords.swift');s=p.read_text();o='.filter { \$0.value >= minimumLikelihood }';assert s.count(o)==1;p.write_text(s.replace(o,'.filter { _ in true }'))"
# An age band ("teenagers", "middle-aged", "пожилых") is refused like a figure.
mutate "web_search_age_band_passes" "EmuquTests/WebSearchQueryScreenTests" "Emuqu/Sources/Services/WebSearchQueryScreen.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/WebSearchQueryScreen.swift');s=p.read_text();o='        if WebSearchPersonalWords.age.matches(queryWords, in: languages) { return .age }\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
# Ordinals, decades and compounds built on a number word ("fifth",
# "vierzigste", "fortyfive") are figures too.
mutate "web_search_number_stems_ignored" "EmuquTests/WebSearchQueryScreenTests" "Emuqu/Sources/Services/SpelledNumberWords.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SpelledNumberWords.swift');s=p.read_text();o='|| languages.likely.contains { spellsNumberByBeginning(word, in: \$0) }';assert s.count(o)==1;p.write_text(s.replace(o,'|| languages.likely.isEmpty'))"
# English is always read: the recognizer misreads short English queries.
mutate "web_search_english_not_always_read" "EmuquTests/WebSearchQueryScreenTests" "Emuqu/Sources/Services/SpelledNumberWords.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SpelledNumberWords.swift');s=p.read_text();o='let likely = detected.contains(toolQueryLanguage) ? detected : detected + [toolQueryLanguage]';assert s.count(o)==1;p.write_text(s.replace(o,'let likely = detected'))"
# A query the recognizer is not sure of is read in every shipped language.
mutate "web_search_unsure_query_read_once" "EmuquTests/WebSearchQueryScreenTests" "Emuqu/Sources/Services/SpelledNumberWords.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SpelledNumberWords.swift');s=p.read_text();o='read: isConfident ? likely : Array(vocabularies.keys)';assert s.count(o)==1;p.write_text(s.replace(o,'read: likely'))"
# Without a search route web search is unavailable, whatever the stored setting.
mutate "web_available_ignores_search_route" "EmuquTests/WebSearchQueryScreenTests" "Emuqu/Sources/Assistant/Facts/SettingsFacts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/SettingsFacts.swift');s=p.read_text();o='hasSearchRoute: services.webSearchService.hasRoute';assert s.count(o)==1;p.write_text(s.replace(o,'hasSearchRoute: true'))"
# A third-person pronoun that says a sex ("her", "hun", "она") is refused.
mutate "web_search_pronouns_pass" "EmuquTests/WebSearchQueryScreenTests" "Emuqu/Sources/Services/WebSearchPersonalWords.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/WebSearchPersonalWords.swift');s=p.read_text();o='        if queryWords.contains(where: { writtenWords.contains(\$0) }) { return true }\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
# Pronouns count only in the languages the query is written in, not the
# English added to every query, or the Danish "her" (here) is refused.
mutate "web_search_pronouns_read_in_english_always" "EmuquTests/WebSearchQueryScreenTests" "Emuqu/Sources/Services/WebSearchPersonalWords.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/WebSearchPersonalWords.swift');s=p.read_text();o='let writtenWords = languages.written.flatMap';assert s.count(o)==1;p.write_text(s.replace(o,'let writtenWords = languages.likely.flatMap'))"
# A Roman numeral ("type II", "week XII") is a figure.
mutate "web_search_roman_numerals_pass" "EmuquTests/WebSearchQueryScreenTests" "Emuqu/Sources/Services/SpelledNumberWords.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SpelledNumberWords.swift');s=p.read_text();o='|| isRomanNumeral(word, in: languages)';assert s.count(o)==1;p.write_text(s.replace(o,'|| languages.read.isEmpty'))"
# Claude searches through the app's own web_search, so its queries pass the
# screen: the request must declare that tool.
mutate "anthropic_web_search_tool_dropped" "EmuquTests/AnthropicEndOfStreamTests" "Emuqu/Sources/Assistant/Providers/AnthropicProvider+Request.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Providers/AnthropicProvider+Request.swift');s=p.read_text();o='var combined: [RequestBody.ToolDecl] = tools.map { tool in';assert s.count(o)==1;p.write_text(s.replace(o,'var combined: [RequestBody.ToolDecl] = tools.filter { \$0.name != \\\"web_search\\\" }.map { tool in'))"
# Bulk re-scoring passes go oldest first, so each night is scored against the
# nights before it as the same pass leaves them.
mutate "bulk_pass_newest_first" "EmuquTests/ArchivedSessionsTests" "Emuqu/Sources/Services/ArchivedSessions.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/ArchivedSessions.swift');s=p.read_text();o='entries = Array(archive.store.entries.reversed())';assert s.count(o)==1;p.write_text(s.replace(o,'entries = archive.store.entries'))"
# Lost Sessions lists nothing while the archive index is unread, or every
# archived night's backup reads as lost.
mutate "lost_scan_over_unread_index" "EmuquTests/LostSessionRecoveryTests" "Emuqu/Sources/Services/SessionRecoveryService.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService.swift');s=p.read_text();o='        guard archive.hasCompleteIndexes else {';assert s.count(o)==1;p.write_text(s.replace(o,'        guard archive.hasCompleteIndexes || !archive.hasCompleteIndexes else {'))"
# A restore drops iCloud's confirmation of the deletion it undid, or a later
# "Delete forever" reads its new deletion as already sent.
mutate "restore_keeps_old_confirmation" "EmuquTests/CloudKitSyncManagerTests" "Emuqu/Sources/Storage/TrashRestoreCoordinator.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/TrashRestoreCoordinator.swift');s=p.read_text();o='        CloudDeletionCoordinator.forgetTombstoneConfirmation(of: sessionId)\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "stale_confirmation_settles" "EmuquTests/CloudKitSyncManagerTests" "Emuqu/Sources/Storage/CloudDeletionCoordinator+SessionTombstones.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudDeletionCoordinator+SessionTombstones.swift');s=p.read_text();o='let confirmed = confirmedAt.map { \$0 >= (deletedAt ?? 0) } ?? false';assert s.count(o)==1;p.write_text(s.replace(o,'let confirmed = confirmedAt != nil'))"
mutate "merge_repair_done_with_a_failed_write" "EmuquTests/CompletionClaimTests" "Emuqu/Sources/Collection/CollectorBindings+Observations.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/CollectorBindings+Observations.swift');s=p.read_text();o='complete: outcome.failed == 0';assert s.count(o)==1;p.write_text(s.replace(o,'complete: outcome.failed >= 0'))"
mutate "merge_repair_retries_forever" "EmuquTests/CompletionClaimTests" "Emuqu/Sources/Collection/CollectorBindings+Observations.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/CollectorBindings+Observations.swift');s=p.read_text();o='SessionDataMigrations.endMigrationPass(\n            key: UserDefaultsKeys.mergeDataLossRepaired, complete: outcome.failed == 0, defaults: defaults\n        )';assert s.count(o)==1;p.write_text(s.replace(o,'{ if outcome.failed == 0 { defaults.set(true, forKey: UserDefaultsKeys.mergeDataLossRepaired) }; return outcome.failed == 0 }()'))"
mutate "merge_repair_runs_on_an_unread_index" "EmuquTests/CompletionClaimTests" "Emuqu/Sources/Collection/CollectorBindings+Observations.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/CollectorBindings+Observations.swift');s=p.read_text();o='        !done && indexLoaded';assert s.count(o)==1;p.write_text(s.replace(o,'        !done || indexLoaded'))"
mutate "auto_remember_stores_unconfirmed" "EmuquTests/AutoRememberTests" "Emuqu/Sources/Assistant/ViewModel/AssistantViewModel+Memory.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ViewModel/AssistantViewModel+Memory.swift');s=p.read_text();o='            factsStore.suggest(trimmed, sensitivity: sensitivity)';assert s.count(o)==1;p.write_text(s.replace(o,'            factsStore.add(trimmed, origin: .inferred, sensitivity: sensitivity)'))"
mutate "kept_suggestion_not_the_users" "EmuquTests/AutoRememberTests" "Emuqu/Sources/Assistant/Chat/UserFactsStore.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Chat/UserFactsStore.swift');s=p.read_text();o='let outcome = add(suggestion.text, origin: .user, sensitivity: suggestion.sensitivity)';assert s.count(o)==1;p.write_text(s.replace(o,'let outcome = add(suggestion.text, origin: .inferred, sensitivity: suggestion.sensitivity)'))"
mutate "trail_label_not_from_the_user" "EmuquTests/FactTextArgumentTests" "Emuqu/Sources/Assistant/Facts/AppTaskFacts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/AppTaskFacts.swift');s=p.read_text();o='guard !named.isEmpty, ';assert s.count(o)==1;p.write_text(s.replace(o,'if !named.isEmpty { return FactTextArgument.label(raw, limit: maxTrailLabelLength) }; guard '))"
mutate "tool_text_keeps_control_characters" "EmuquTests/FactTextArgumentTests" "Emuqu/Sources/Assistant/Facts/FactTextArguments.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/FactTextArguments.swift');s=p.read_text();o='scalar.properties.generalCategory == .control';assert s.count(o)==1;p.write_text(s.replace(o,'scalar.properties.generalCategory == .format'))"
mutate "note_question_hides_a_field" "EmuquTests/FactTextArgumentTests" "Emuqu/Sources/Assistant/Facts/SessionEditFacts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/SessionEditFacts.swift');s=p.read_text();o='if existing.isEmpty {';assert s.count(o)==1;p.write_text(s.replace(o,'if !existing.isEmpty {'))"
mutate "alert_question_reads_the_raw_argument" "EmuquTests/FactTextArgumentTests" "Emuqu/Sources/Assistant/Facts/WorkoutControlFacts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/WorkoutControlFacts.swift');s=p.read_text();o='        FactTextArgument.singleLine(raw)\n';assert s.count(o)==1;p.write_text(s.replace(o,'        (raw ?? \"\").trimmingCharacters(in: .whitespaces)\n'))"
mutate "streamed_number_shown_before_its_check" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ViewModel/StreamTextBuffer.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ViewModel/StreamTextBuffer.swift');s=p.read_text();o='guard heldText.isEmpty, !Self.statesANumberToCheck(publishable) else {';assert s.count(o)==1;p.write_text(s.replace(o,'guard heldText.isEmpty, !Self.statesANumberToCheck(\"\") else {'))"
mutate "detail_grades_a_reading_the_score_left_out" "EmuquTests/HRVBaselineVerdictTests" "Emuqu/Sources/Views/RecoveryScoreDetailView+Explanations.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Views/RecoveryScoreDetailView+Explanations.swift');s=p.read_text();o='HRVReadingSetAside.replacedByBaseline(session.hrvDataQuality, baselineKnown: baselineStats != nil)';assert s.count(o)==1;p.write_text(s.replace(o,'HRVReadingSetAside.replacedByBaseline(nil, baselineKnown: baselineStats != nil)'))"
mutate "detail_below_baseline_by_fixed_percent" "EmuquTests/HRVBaselineVerdictTests" "Emuqu/Sources/Views/RecoveryScoreDetailView+Explanations.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Views/RecoveryScoreDetailView+Explanations.swift');s=p.read_text();o='return RecoveryScoreCalculator.hrvBaselineBand(rmssd: result.timeDomain.rmssd, stats: baselineStats)';assert s.count(o)==1;p.write_text(s.replace(o,'return (hrvPercentVsBaseline ?? 0) < -10 ? HRVBaselineBand.below : ((hrvPercentVsBaseline ?? 0) > 5 ? HRVBaselineBand.above : HRVBaselineBand.within)'))"
# The strongly sympathetic PNS − SNS band (below −1.5) takes 6 points off the
# HRV factor; giving it the mild band's 3 must fail the boundary table.
mutate "pns_sns_strong_band_takes_mild_points" "EmuquTests/RecoveryScoreCalculatorTests" "Emuqu/Sources/Analysis/RecoveryScoreCalculator+Tiers.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/RecoveryScoreCalculator+Tiers.swift');s=p.read_text();o='            return RecoveryScoreConstants.HRVAdjustments.ansStrongSympPenalty\n';assert s.count(o)==1;p.write_text(s.replace(o,'            return RecoveryScoreConstants.HRVAdjustments.ansMildSympPenalty\n'))"
mutate "hrv_band_off_the_score_bands" "EmuquTests/HRVBaselineVerdictTests" "Emuqu/Sources/Analysis/RecoveryScoreCalculator+Tiers.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/RecoveryScoreCalculator+Tiers.swift');s=p.read_text();o='return score < atBaseline ? .below : .within';assert s.count(o)==1;p.write_text(s.replace(o,'return z < -1.0 ? .below : .within'))"
mutate "pre_sleep_reading_still_graded" "EmuquTests/HRVBaselineVerdictTests" "Emuqu/Sources/Models/HRVDataQuality.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/HRVDataQuality.swift');s=p.read_text();o='        !allowsHRVAggregates(quality)\n';assert s.count(o)==1;p.write_text(s.replace(o,'        quality == .insufficient\n'))"
mutate "summary_grades_a_reading_the_score_left_out" "EmuquTests/HRVBaselineVerdictTests" "Emuqu/Sources/Analysis/AnalysisSummaryGenerator+Interpretation.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/AnalysisSummaryGenerator+Interpretation.swift');s=p.read_text();o='HRVReadingSetAside.replacedByBaseline(session.hrvDataQuality, baselineKnown: canonicalBaselineRMSSD != nil)';assert s.count(o)==1;p.write_text(s.replace(o,'HRVReadingSetAside.replacedByBaseline(nil, baselineKnown: canonicalBaselineRMSSD != nil)'))"
mutate "summary_below_baseline_by_fixed_percent" "EmuquTests/HRVBaselineVerdictTests" "Emuqu/Sources/Analysis/AnalysisSummaryGenerator+Interpretation.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/AnalysisSummaryGenerator+Interpretation.swift');s=p.read_text();o='guard let band = tonightBand else { return Self.averageBand(percent) }';assert s.count(o)==1;p.write_text(s.replace(o,'guard let band = tonightBand, band == .above else { return Self.averageBand(percent) }'))"
mutate "hrv_tier_label_by_ratio" "EmuquTests/HRVBaselineVerdictTests" "Emuqu/Sources/Analysis/AnalysisSummaryGenerator+Interpretation.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/AnalysisSummaryGenerator+Interpretation.swift');s=p.read_text();o='return personalCategory(rmssd: rmssd, lnMean: stats.lnRmssdMean, lnSD: stats.lnRmssdSD)\n            ?? personalCategory(ratio: rmssd / baseline)';assert s.count(o)==1;p.write_text(s.replace(o,'return personalCategory(ratio: rmssd / baseline)'))"
mutate "hrv_verdict_off_the_score_bands" "EmuquTests/HRVBaselineVerdictTests" "Emuqu/Sources/Views/HRVDetailV2View.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Views/HRVDetailV2View.swift');s=p.read_text();o='let band = RecoveryScoreCalculator.hrvBaselineBand(z: z) {';assert s.count(o)==1;p.write_text(s.replace(o,'let band = RecoveryScoreCalculator.hrvBaselineBand(z: z * 0.5) {'))"
mutate "trend_row_within_band_reads_better" "EmuquTests/HRVBaselineVerdictTests" "Emuqu/Sources/Views/SessionHRVDetailView+Metrics.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Views/SessionHRVDetailView+Metrics.swift');s=p.read_text();o='case .within?: nil';assert s.count(o)==1;p.write_text(s.replace(o,'case .within?: true'))"
mutate "loop_grades_a_reading_the_score_left_out" "EmuquTests/DailyLoopAnalysisTests" "Emuqu/Sources/Analysis/DailyLoopAnalysis.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/DailyLoopAnalysis.swift');s=p.read_text();o='HRVReadingSetAside.replacedByBaseline(overnightSession?.hrvDataQuality, baselineKnown: lnRmssdBaseline != nil)';assert s.count(o)==1;p.write_text(s.replace(o,'HRVReadingSetAside.replacedByBaseline(nil, baselineKnown: lnRmssdBaseline != nil)'))"
mutate "strap_download_window_ranked_without_baseline" "EmuquTests/WindowSelectionRouteTests" "Emuqu/Sources/Collection/DeviceRecordingSession+DownloadAssembly.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/DeviceRecordingSession+DownloadAssembly.swift');s=p.read_text();o='baselineStats: scoring.scoringBaselineStats(for: session)';assert s.count(o)==1;p.write_text(s.replace(o,'baselineStats: nil'))"
mutate "uploaded_asset_carries_unstripped_session" "EmuquTests/CloudSessionPayloadHealthReadingsTests" "Emuqu/Sources/Storage/CloudKitSyncManager+RecordPayload.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudKitSyncManager+RecordPayload.swift');s=p.read_text();o='let sanitized = CloudSessionPayload.uploadable(session)';assert s.count(o)==1;p.write_text(s.replace(o,'let sanitized = session'))"
# Lost Sessions' Delete tombstones a night archived after the list was
# read: the next launch drops it and the tombstone deletes it everywhere.
mutate "lost_session_delete_marks_archived_night" "EmuquTests/LostSessionRecoveryTests" \
    "Emuqu/Sources/Storage/ArchiveStore+Trash.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/ArchiveStore+Trash.swift');s=p.read_text();o='        guard !holdsLocked(id, followingFolds: followingFolds) else { return false }';assert s.count(o)==1;p.write_text(s.replace(o,'        _ = holdsLocked(id, followingFolds: followingFolds)'))"

# The duplicate cleanup retires a copy holding more beats than its keeper.
mutate "dedupe_retires_fuller_copy" "EmuquTests/ArchiveFoldIdentityTests" \
    "Emuqu/Sources/Storage/ArchiveMigrations+DuplicateQuarantine.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/ArchiveMigrations+DuplicateQuarantine.swift');s=p.read_text();o='let retired = losers.filter { Self.keeperCovers(keeper, \$0) }';assert s.count(o)==1;p.write_text(s.replace(o,'let retired = losers'))"

# A segment rebuilt with its parent's beats does not name the parent, so
# Resume or Stop merges the parent in a second time.
mutate "rebuilt_segment_drops_parent_link" "EmuquTests/RecoveryCompletenessTests" \
    "Emuqu/Sources/Services/SessionRecoveryService.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService.swift');s=p.read_text();o='            parentId.map { [\$0] }';assert s.count(o)==1;p.write_text(s.replace(o,'            nil'))"

# A copy put in the Trash for a months-old tombstone expires at once.
mutate "trash_expiry_ages_by_remote_deletion_time" "EmuquTests/CloudPullRecordTests" \
    "Emuqu/Sources/Storage/ArchiveStore+Trash.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/ArchiveStore+Trash.swift');s=p.read_text();o='guard let enteredTrash = [deletionTime(of: id), trashFileDate(id)].compactMap({ \$0 }).max() else { return false }';assert s.count(o)==1;p.write_text(s.replace(o,'guard let enteredTrash = deletionTime(of: id) ?? trashFileDate(id) else { return false }'))"

# The Trash expiry runs before a pull could bring in a restore.
mutate "trash_expiry_before_pull" "EmuquTests/CloudKitSyncManagerTests" \
    "Emuqu/Sources/Storage/CloudKitSyncManager+SessionsHeld.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudKitSyncManager+SessionsHeld.swift');s=p.read_text();o='!syncEnabled || !iCloudMayHoldSessions || pullCompletedThisLaunch';assert s.count(o)==1;p.write_text(s.replace(o,'!syncEnabled || !iCloudMayHoldSessions || !pullCompletedThisLaunch'))"

# Pull from strap & re-merge takes the day after the night into it.
mutate "strap_remerge_takes_beats_after_the_night" "EmuquTests/StrapRescueMergeTests" \
    "Emuqu/Sources/Collection/SessionRecoveryCoordinator+OvernightAugment.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/SessionRecoveryCoordinator+OvernightAugment.swift');s=p.read_text();o='guard kept.count < pulled.points.count else { return pulled }';assert s.count(o)==1;p.write_text(s.replace(o,'guard kept.count < 0 else { return pulled }'))"

# Raw backup retention: one whose night lacks beats, one younger than 90
# days, and one of a session the Trash lists are removed.
mutate "backup_retention_ignores_beats" "EmuquTests/RawBackupRetentionTests" \
    "Emuqu/Sources/Storage/RawBackupRetention.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/RawBackupRetention.swift');s=p.read_text();o='FullerCopy.covers(night.rrSeries?.points.count ?? 0, backup.beatCount)';assert s.count(o)==1;p.write_text(s.replace(o,'FullerCopy.covers(night.rrSeries?.points.count ?? 0, min(backup.beatCount, 0))'))"
mutate "backup_retention_ignores_age" "EmuquTests/RawBackupRetentionTests" "Emuqu/Sources/Storage/RawBackupRetention.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/RawBackupRetention.swift');s=p.read_text();o='let cutoff = now.addingTimeInterval(-Double(ArchiveConstants.trashKeepDays) * UnitConstants.secondsPerDay)';assert s.count(o)==1;p.write_text(s.replace(o,'let cutoff = now.addingTimeInterval(Double(ArchiveConstants.trashKeepDays) * 0)'))"
mutate "backup_retention_ignores_deletion_marks" "EmuquTests/RawBackupRetentionTests" \
    "Emuqu/Sources/Storage/RawBackupRetention.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/RawBackupRetention.swift');s=p.read_text();o='let removed = archive.store.deletedIds.union(archive.store.trashedIds).union(ForgottenSessions.ids)';assert s.count(o)==1;p.write_text(s.replace(o,'let removed = archive.store.trashedIds.union(ForgottenSessions.ids)'))"
mutate "backup_discard_ignores_rewrite" "EmuquTests/RawRRBackupTests" \
    "Emuqu/Sources/Storage/RawRRBackup.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/RawRRBackup.swift');s=p.read_text();o='rows.filter(isUnchanged)';assert s.count(o)==1;p.write_text(s.replace(o,'rows.filter { _ in true }'))"
# A failed Trash restore of a duplicate retired into its keeper reads the
# keeper as the copy itself, and the copy loses its Trash entry.
mutate "failed_restore_follows_folds" "EmuquTests/LostSessionRecoveryTests" \
    "Emuqu/Sources/Services/SessionRecoveryService.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService.swift');s=p.read_text();o='markAsDeletedUnlessArchived(sessionId, followingFolds: false)';assert s.count(o)==1;p.write_text(s.replace(o,'markAsDeletedUnlessArchived(sessionId, followingFolds: true)'))"

# A pull forgets the records it left unread, or drops them where it notes
# what it read: the Trash expiry then deletes what one of them may restore.
mutate "pull_forgets_unread_records" "EmuquTests/CloudPullRecordTests" \
    "Emuqu/Sources/Storage/CloudPullCoordinator.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudPullCoordinator.swift');s=p.read_text();o='if let id = outcome.unreadId { counts.unreadIds.insert(id) }';assert s.count(o)==1;p.write_text(s.replace(o,'_ = outcome.unreadId'))"
mutate "pull_read_drops_unread_ids" "EmuquTests/CloudPullRecordTests" \
    "Emuqu/Sources/Storage/CloudPullCoordinator.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudPullCoordinator.swift');s=p.read_text();o='manager.notePullRead(leavingUnread: counts.unreadIds)';assert s.count(o)==1;p.write_text(s.replace(o,'manager.notePullRead(leavingUnread: [])'))"
mutate "newer_schema_skip_not_named" "EmuquTests/CloudPullRecordTests" \
    "Emuqu/Sources/Storage/CloudPullCoordinator+RecordImport.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudPullCoordinator+RecordImport.swift');s=p.read_text();o='            return RecordOutcome(unreadId: unread)\n';assert s.count(o)==1;p.write_text(s.replace(o,'            return RecordOutcome()\n'))"

# The Trash expiry deletes what a record this launch could not read may
# restore.
mutate "trash_expiry_ignores_unread_records" "EmuquTests/LostSessionRecoveryTests" \
    "Emuqu/Sources/Services/SessionRecoveryService.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/SessionRecoveryService.swift');s=p.read_text();o='guard !unread.isEmpty else { return ids }';assert s.count(o)==1;p.write_text(s.replace(o,'guard unread.isEmpty else { return ids }'))"

# A re-merge whose download had beats left out keeps it aside at the write,
# and again when the analysis fails: two copies in Lost Sessions.
mutate "remerge_rescues_cut_download_twice" "EmuquTests/StrapRescueMergeTests" \
    "Emuqu/Sources/Collection/SessionRecoveryCoordinator+OvernightAugment.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/SessionRecoveryCoordinator+OvernightAugment.swift');s=p.read_text();o='case .written: leftBeatsOut ? .nothing : .markSaved';assert s.count(o)==1;p.write_text(s.replace(o,'case .written: leftBeatsOut ? .rescue : .markSaved'))"

# The Trash expiry waits only for the launch sync's pull, or runs before any.
mutate "trash_expiry_misses_later_pull" "EmuquTests/CloudKitSyncManagerTests" \
    "Emuqu/Sources/Collection/TrashExpiryTrigger.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/TrashExpiryTrigger.swift');s=p.read_text();o='center.addObserver(forName: .cloudKitPullRead,';assert s.count(o)==1;p.write_text(s.replace(o,'center.addObserver(forName: .flowRecoveryArchiveIndexLoaded,'))"
mutate "trash_expiry_runs_before_pull" "EmuquTests/CloudKitSyncManagerTests" \
    "Emuqu/Sources/Collection/TrashExpiryTrigger.swift" \
    "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/TrashExpiryTrigger.swift');s=p.read_text();o='guard !mayExpire() else { return fire() }';assert s.count(o)==1;p.write_text(s.replace(o,'guard mayExpire() else { return fire() }'))"
# A reply is corrected against last night's sleep, today's overnight and
# today's training load only when the user's turn (or the question a
# follow-up leans on) asks about now: a reply about Monday is Monday's.
mutate "sleep_check_ignores_the_question" "EmuquTests/TurnReferentVerificationTests" "Emuqu/Sources/Assistant/MetricsVerifier.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier.swift');s=p.read_text();o='let placed = turnAsksAboutAnotherTime(state.questions) ?';assert s.count(o)==1;p.write_text(s.replace(o,'let placed = turnAsksAboutAnotherTime([]) ?'))"
mutate "chat_check_drops_the_question" "EmuquTests/TurnReferentVerificationTests" "Emuqu/Sources/Assistant/ViewModel/StreamTextBuffer.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ViewModel/StreamTextBuffer.swift');s=p.read_text();o='.answering(replyAt: currentIndex, in: owner.turns)';assert s.count(o)==1;p.write_text(s.replace(o,'.answering(replyAt: nil, in: owner.turns)'))"
mutate "follow_up_ignores_the_earlier_question" "EmuquTests/TurnReferentVerificationTests" "Emuqu/Sources/Assistant/MetricsVerifier+Turn.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+Turn.swift');s=p.read_text();o='return namedTime(in: earlier) == .another';assert s.count(o)==1;p.write_text(s.replace(o,'return namedTime(in: earlier) == nil && earlier.isEmpty'))"
# The closing pass after the tool budget is grounded like any other reply.
mutate "budget_pass_skips_grounding" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ViewModel/AssistantToolRunner.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ViewModel/AssistantToolRunner.swift');s=p.read_text();o='_ = await ungroundedNumbersNudge(round, state: &state, buffer: buffer, mayReask: false)';assert s.count(o)==1;p.write_text(s.replace(o,'buffer.releaseHeldText()'))"
# A unit word in any of the app's languages converts as its English word does.
mutate "grounding_reads_only_english_unit_words" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift');s=p.read_text();o='if let localized = localizedUnit(openingWith: trimmed) { return localized }';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "grounding_counts_a_localized_unit" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift');s=p.read_text();o='return storedValueFactors(forUnit: unit) != storedValueFactors(forUnit: \"hours\")';assert s.count(o)==1;p.write_text(s.replace(o,'return unit.isEmpty'))"
mutate "grounding_misses_localized_compound_durations" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift');s=p.read_text();o='+ localizedDurationWords(\"min\")';assert s.count(o)==1;p.write_text(s.replace(o,'+ \"zzzz\"'))"
# A confirmation names every change it applies and binds the yes to the exact
# target asked about: the note removed or replaced, the trail, the workout's
# alerts, and the directions a new route stops.
mutate "note_clear_question_hides_what_is_removed" "EmuquTests/FactTextArgumentTests" "Emuqu/Sources/Assistant/Facts/SessionEditFacts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/SessionEditFacts.swift');s=p.read_text();o='if note.isEmpty {';assert s.count(o)==1;p.write_text(s.replace(o,'if note.isEmpty && false {'))"
mutate "workout_note_question_hides_the_replaced_note" "EmuquTests/FactTextArgumentTests" "Emuqu/Sources/Assistant/Facts/SessionEditFacts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/SessionEditFacts.swift');s=p.read_text();o='guard !existing.isEmpty else {';assert s.count(o)==1;p.write_text(s.replace(o,'guard false else {'))"
mutate "trail_yes_binds_to_any_trail" "EmuquTests/ConfirmationTargetTests" "Emuqu/Sources/Assistant/Facts/AppTaskFacts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/AppTaskFacts.swift');s=p.read_text();o='static func trailTarget(_ trail: BreadcrumbTrail) -> String {';assert s.count(o)==1;p.write_text(s.replace(o,'static func trailTarget(_ trail: BreadcrumbTrail) -> String { \"active\" }; static func unusedTrailTarget(_ trail: BreadcrumbTrail) -> String {'))"
mutate "alert_yes_binds_to_a_count" "EmuquTests/ConfirmationTargetTests" "Emuqu/Sources/Assistant/Facts/WorkoutControlFacts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/WorkoutControlFacts.swift');s=p.read_text();o='static func clearAlertsTarget(workout: String, alerts: [WorkoutThreshold]) -> String {';assert s.count(o)==1;p.write_text(s.replace(o,'static func clearAlertsTarget(workout: String, alerts: [WorkoutThreshold]) -> String { workout + String(alerts.count) }; static func unusedAlertsTarget(workout: String, alerts: [WorkoutThreshold]) -> String {'))"
mutate "route_replaces_engaged_directions_unasked" "EmuquTests/ConfirmationTargetTests" "Emuqu/Sources/Assistant/Facts/LiveCoachingFacts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/LiveCoachingFacts.swift');s=p.read_text();o='guard typed || engaged != nil else { return nil }';assert s.count(o)==1;p.write_text(s.replace(o,'guard typed else { return nil }'))"
mutate "route_to_a_place_requires_an_address" "EmuquTests/ConfirmationTargetTests" "Emuqu/Sources/Assistant/Facts/WorkoutLiveCoachingNamespace+Directions.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/WorkoutLiveCoachingNamespace+Directions.swift');s=p.read_text();o='Ignored for the other destinations.\", required: false),';assert s.count(o)==1;p.write_text(s.replace(o,'Ignored for the other destinations.\"),'))"
mutate "replacing_question_hides_engaged_directions" "EmuquTests/ConfirmationTargetTests" "Emuqu/Sources/Assistant/Facts/LiveCoachingFacts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/LiveCoachingFacts.swift');s=p.read_text();o='return stopDirectionsQuestion(engaged) + \" \" + question';assert s.count(o)==1;p.write_text(s.replace(o,'return engaged.isEmpty ? question : question'))"
# Risk framing, disease and certainty claims fail the copy linter in every locale.
mutate "static_copy_lints_no_certainty_claims" "EmuquTests/SafetyPhrasingMatrixTests" "Emuqu/Sources/Assistant/MedicalTermLexicon.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MedicalTermLexicon.swift');s=p.read_text();o='        riskZoneFraming, symptomOfDisease, physiologicalCertainty, categoricalAutonomicState,'+chr(10)+'        unsupportedMetricVerdict,'+chr(10)+'';assert s.count(o)==1;p.write_text(s.replace(o,''))"
# The debug log names a picked file's type, never its name.
mutate "import_log_names_the_picked_file" "EmuquTests/RRDataImporterTests" "Emuqu/Sources/Import/ImportErrorLog.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/ImportErrorLog.swift');s=p.read_text();o='let ns = error as NSError';assert s.count(o)==1;p.write_text(s.replace(o,'let ns = NSError(domain: error.localizedDescription, code: (error as NSError).code)'))"
# A new question that names no time is about now; a question names its time in any of the app's languages, and a range or a score is not a date.
mutate "fresh_question_reads_the_earlier_one" "EmuquTests/TurnReferentVerificationTests" "Emuqu/Sources/Assistant/MetricsVerifier+Turn.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+Turn.swift');s=p.read_text();o='guard isAFollowUp(newest), let earlier';assert s.count(o)==1;p.write_text(s.replace(o,'guard let earlier'))"
mutate "turn_time_reads_english_only" "EmuquTests/TurnReferentVerificationTests" "Emuqu/Sources/Assistant/MetricsVerifier+Turn.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+Turn.swift');s=p.read_text();o=' || namesTime(TurnWords.another, in: question)';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "turn_now_reads_english_only" "EmuquTests/TurnReferentVerificationTests" "Emuqu/Sources/Assistant/MetricsVerifier+Turn.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+Turn.swift');s=p.read_text();o=' || namesTime(TurnWords.now, in: question)';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "turn_time_misses_inflected_names" "EmuquTests/TurnReferentVerificationTests" "Emuqu/Sources/Assistant/MetricsVerifier+TurnWords.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+TurnWords.swift');s=p.read_text();o='guard inflectedLanguages.contains(language) else { return nil }';assert s.count(o)==1;p.write_text(s.replace(o,'guard inflectedLanguages.isEmpty else { return nil }'))"
mutate "turn_time_reads_ranges_as_dates" "EmuquTests/TurnReferentVerificationTests" "Emuqu/Sources/Assistant/MetricsVerifier+Turn.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+Turn.swift');s=p.read_text();o='\d{4}-\d{1,2}-\d{1,2}|\d{1,2}[/.]\d{1,2}[/.]\d{2,4}|on\s+\d{1,2}/\d{1,2}';assert s.count(o)==1;p.write_text(s.replace(o,'\d{1,4}[/-]\d{1,2}(?:[/-]\d{2,4})?'))"
# A clock hour written with an hour word is a time of day, not hours.
mutate "grounding_reads_a_clock_hour_as_hours" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift');s=p.read_text();o=' || isAClockHour(before: before, after: after)';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "grounding_reads_uhr_as_a_number" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift');s=p.read_text();o='|p\.m\.|uhr)';assert s.count(o)==1;p.write_text(s.replace(o,'|p\.m\.)'))"
# Each confirmed action binds the yes to what it asked about, at the call site.
mutate "end_trail_call_binds_to_any_trail" "EmuquTests/ConfirmationCallSiteTests" "Emuqu/Sources/Assistant/Facts/AppTaskFacts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/AppTaskFacts.swift');s=p.read_text();o='gate(action: \"app.task.end_trail\", target: Self.trailTarget(trail)';assert s.count(o)==1;p.write_text(s.replace(o,'gate(action: \"app.task.end_trail\", target: Self.trailTarget(trail).isEmpty ? \"\" : \"active\"'))"
mutate "discard_trail_call_binds_to_any_trail" "EmuquTests/ConfirmationCallSiteTests" "Emuqu/Sources/Assistant/Facts/AppTaskFacts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/AppTaskFacts.swift');s=p.read_text();o='gate(action: \"app.task.discard_trail\", target: Self.trailTarget(trail)';assert s.count(o)==1;p.write_text(s.replace(o,'gate(action: \"app.task.discard_trail\", target: Self.trailTarget(trail).isEmpty ? \"\" : \"active\"'))"
mutate "mute_call_binds_to_any_workout" "EmuquTests/ConfirmationCallSiteTests" "Emuqu/Sources/Assistant/Facts/WorkoutControlFacts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/WorkoutControlFacts.swift');s=p.read_text();o='gate(action: \"workout.control.mute_coach\", target: Self.workoutTarget(recorder)';assert s.count(o)==1;p.write_text(s.replace(o,'gate(action: \"workout.control.mute_coach\", target: \"active\"'))"
mutate "add_alert_call_binds_to_any_workout" "EmuquTests/ConfirmationCallSiteTests" "Emuqu/Sources/Assistant/Facts/WorkoutControlFacts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/WorkoutControlFacts.swift');s=p.read_text();o='let target = \"\(Self.workoutTarget(recorder)) \(text)\"';assert s.count(o)==1;p.write_text(s.replace(o,'let target = text'))"
mutate "clear_alerts_call_binds_to_a_count" "EmuquTests/ConfirmationCallSiteTests" "Emuqu/Sources/Assistant/Facts/WorkoutControlFacts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/WorkoutControlFacts.swift');s=p.read_text();o='let target = Self.clearAlertsTarget(workout: Self.workoutTarget(recorder), alerts: recorder.coaching.thresholds.thresholds)';assert s.count(o)==1;p.write_text(s.replace(o,'let target = \"\\(count)\"'))"
mutate "workout_target_ignores_the_workout" "EmuquTests/ConfirmationCallSiteTests" "Emuqu/Sources/Assistant/Facts/WorkoutControlFacts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/WorkoutControlFacts.swift');s=p.read_text();o='recorder.lifecycle.sessionStartDate?.timeIntervalSince1970 ?? 0';assert s.count(o)==1;p.write_text(s.replace(o,'recorder.voiceCoach.isMuted ? 0 : 0'))"
mutate "engage_route_question_hides_engaged_directions" "EmuquTests/ConfirmationCallSiteTests" "Emuqu/Sources/Assistant/Facts/RoutesAndDevicesFacts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/RoutesAndDevicesFacts.swift');s=p.read_text();o='let question = WorkoutLiveCoachingNamespace.replacing(engaged, services: services, then: follow)';assert s.count(o)==1;p.write_text(s.replace(o,'let question = follow'))"
# The log names only a known import type.
mutate "import_log_names_a_name_tail" "EmuquTests/RRDataImporterTests" "Emuqu/Sources/Import/ImportErrorLog.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Import/ImportErrorLog.swift');s=p.read_text();o='return knownTypes.contains(type) ?';assert s.count(o)==1;p.write_text(s.replace(o,'return !type.isEmpty ?'))"
# A small whole number before another language's hour word stays a count; after "klockan", "a las" and the like a number with no unit is a time of day.
mutate "small_number_before_an_hour_word_measured" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift');s=p.read_text();o='return storedValueFactors(forUnit: unit) != storedValueFactors(forUnit: \"hours\")';assert s.count(o)==1;p.write_text(s.replace(o,'return !unit.isEmpty'))"
mutate "clock_only_word_takes_a_las" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift');s=p.read_text();o='(?:alle\s+ore|kl';assert s.count(o)==1;p.write_text(s.replace(o,'(?:a\s+las?|alle\s+ore|kl'))"
mutate "year_before_a_localized_unit_is_measured" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding+Extraction.swift');s=p.read_text();o='(1900 ... 2100).contains(value), !matches(measurementUnit, after) { return true }';assert s.count(o)==1;p.write_text(s.replace(o,'(1900 ... 2100).contains(value), !matches(measurementUnit, after), localizedUnit(openingWith: Substring(after.lowercased().drop { \$0 == \" \" })) == nil { return true }'))"
mutate "kl_ends_a_sentence" "EmuquTests/ReplyNumberGroundingTests" "Emuqu/Sources/Assistant/ReplyNumberGrounding.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/ReplyNumberGrounding.swift');s=p.read_text();o='sept?|oct|nov|dec|kl)';assert s.count(o)==1;p.write_text(s.replace(o,'sept?|oct|nov|dec)'))"
# Last night in every app language is now; Arabic "per day" is not now; "hier", Italian "media" and inflected Russian weekdays name another time.
mutate "turn_now_misses_last_night_phrases" "EmuquTests/TurnReferentVerificationTests" "Emuqu/Sources/Assistant/MetricsVerifier+TurnWords.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+TurnWords.swift');s=p.read_text();o='\"gestern abend\", \"gestern nacht\", ';assert s.count(o)==1;s=s.replace(o,'');p.write_text(s)"
mutate "turn_time_misses_hier" "EmuquTests/TurnReferentVerificationTests" "Emuqu/Sources/Assistant/MetricsVerifier+TurnWords.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+TurnWords.swift');s=p.read_text();o='\"hier\", \"avant[- ]hier\",';assert s.count(o)==1;p.write_text(s.replace(o,'\"avant[- ]hier\",'))"
mutate "turn_time_misses_italian_media" "EmuquTests/TurnReferentVerificationTests" "Emuqu/Sources/Assistant/MetricsVerifier+TurnWords.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+TurnWords.swift');s=p.read_text();o='\"média\", \"media\",';assert s.count(o)==1;p.write_text(s.replace(o,'\"média\",'))"
mutate "turn_now_reads_arabic_per_day" "EmuquTests/TurnReferentVerificationTests" "Emuqu/Sources/Assistant/MetricsVerifier+TurnWords.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+TurnWords.swift');s=p.read_text();o='\"هذا الصباح\", \"صباح اليوم\"';assert s.count(o)==1;s=s.replace(o,'\"هذا الصباح\", \"صباح اليوم\", \"اليوم\"');p.write_text(s)"
mutate "turn_time_misses_russian_inflections" "EmuquTests/TurnReferentVerificationTests" "Emuqu/Sources/Assistant/MetricsVerifier+TurnWords.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/MetricsVerifier+TurnWords.swift');s=p.read_text();o='\"fi\", \"is\", \"ru\"]';assert s.count(o)==1;p.write_text(s.replace(o,'\"fi\", \"is\"]'))"
# Ranking an old night's windows measures the baseline's staleness to today, not to the night.
mutate "window_ranked_against_today" "EmuquTests/WindowSelectionRouteTests" "Emuqu/Sources/Analysis/WindowSelector.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/WindowSelector.swift');s=p.read_text();o='baselineStats: ranking.baselineStats, readiness: nil, referenceDate: ranking.referenceDate';assert s.count(o)==1;p.write_text(s.replace(o,'baselineStats: ranking.baselineStats, readiness: nil'))"
# The morning sleep refresh takes whichever recording of a resumed night comes first, the paused segment included.
mutate "sleep_refresh_takes_paused_segment" "EmuquTests/SessionOwnershipTests" "Emuqu/Sources/Models/DashboardSessionPolicy.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/DashboardSessionPolicy.swift');s=p.read_text();o='return nightRepresentative(of: entries.filter { \$0.date == newest })';assert s.count(o)==1;p.write_text(s.replace(o,'return entries.first { \$0.date == newest }'))"
# The readiness message invites a hard day whatever the morning's recovery score.
mutate "readiness_message_pushes_on_low_recovery" "EmuquTests/TrainingAdviceGateTests" "Emuqu/Sources/Analysis/ReadinessScoring.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/ReadinessScoring.swift');s=p.read_text();o='           !TrainingAdviceGate.allowsPush(recoveryScore: recoveryScore, load: load) {';assert s.count(o)==1;p.write_text(s.replace(o,'           !TrainingAdviceGate.allowsPush(recoveryScore: 100, load: load) {'))"
# The readiness label reads Ready on a recovery score the advice gate holds back.
mutate "readiness_label_ready_on_low_recovery" "EmuquTests/TrainingAdviceGateTests" "Emuqu/Sources/Analysis/ReadinessScoring.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/ReadinessScoring.swift');s=p.read_text();o='guard label == Band.ready, !TrainingAdviceGate.allowsPush(recoveryScore: recoveryScore, load: load) else';assert s.count(o)==1;p.write_text(s.replace(o,'guard label == Band.ready, TrainingAdviceGate.level(load) == .easier else'))"
# The morning push says to train hard under a load the advice gate holds back.
mutate "morning_push_train_hard_under_load" "EmuquTests/TrainingAdviceGateTests" "Emuqu/Sources/Services/MorningNotificationScheduler.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/MorningNotificationScheduler.swift');s=p.read_text();o='recoveryScore: score10 * 10, breakdown: session.scoreBreakdown, load: .about(session, live: nil)';assert s.count(o)==1;p.write_text(s.replace(o,'recoveryScore: score10 * 10, breakdown: session.scoreBreakdown, load: nil'))"
# The score detail gives a green light on a Good score under the well-recovered line.
mutate "score_detail_green_light_below_80" "EmuquTests/TrainingAdviceGateTests" "Emuqu/Sources/Views/RecoveryScoreDetailView+TodayActions.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Views/RecoveryScoreDetailView+TodayActions.swift');s=p.read_text();o='TrainingAdviceGate.allowsHardDay(recoveryScore: compositeScore, breakdown: breakdown, load: adviceGateLoad)';assert s.count(o)==1;p.write_text(s.replace(o,'TrainingAdviceGate.allowsHardDay(recoveryScore: 100, breakdown: breakdown, load: adviceGateLoad)'))"
# The daily loop calls a morning short of well recovered "room to push".
mutate "daily_loop_room_to_push_on_low_recovery" "EmuquTests/DailyLoopAnalysisTests" "Emuqu/Sources/Analysis/DailyLoopAnalysis.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/DailyLoopAnalysis.swift');s=p.read_text();o='return recoveryAllowsHardDay ? .underloading : .sustainable';assert s.count(o)==1;p.write_text(s.replace(o,'return .underloading'))"
# The upload keeps the nocturnal dip, which with the nocturnal median gives Apple Health's resting heart rate back.
mutate "uploaded_payload_keeps_the_dip" "EmuquTests/CloudSessionPayloadHealthReadingsTests" "Emuqu/Sources/Storage/CloudSessionPayload.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudSessionPayload.swift');s=p.read_text();o='metrics.withDaytimeRestingHR(nil, nocturnalHRDip: nil)';assert s.count(o)==1;p.write_text(s.replace(o,'metrics.withDaytimeRestingHR(nil, nocturnalHRDip: metrics.nocturnalHRDip)'))"
# Day keys after a midnight daylight-saving change keep its 01:00 start.
mutate "load_day_keys_keep_the_dst_hour" "EmuquTests/TrainingLoadConsistencyTests" "Emuqu/Sources/Analysis/TrainingLoadSeries.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/TrainingLoadSeries.swift');s=p.read_text();o='day = calendar.startOfDay(for: next)';assert s.count(o)==1;p.write_text(s.replace(o,'day = next'))"
# The workout PDF's Duration counts paused time.
mutate "report_duration_counts_pauses" "EmuquTests/WorkoutReportSmokeTests" "Emuqu/Sources/Export/WorkoutPDFReport.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Export/WorkoutPDFReport.swift');s=p.read_text();o='session.activeWorkoutSeconds.map { drawing.formatDuration(Int(\$0)) }';assert s.count(o)==1;p.write_text(s.replace(o,'session.duration.map { drawing.formatDuration(Int(\$0)) }'))"
# The total HRV drop is measured against the last morning, not the first.
mutate "total_drop_against_the_last_morning" "EmuquTests/CauseDetectorTests" "Emuqu/Sources/Analysis/CauseDetection/MetricBasedCauseDetector.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/CauseDetection/MetricBasedCauseDetector.swift');s=p.read_text();o='(newer - current) / newer * 100';assert s.count(o)==1;p.write_text(s.replace(o,'(newer - current) / current * 100'))"
# The launch paywall goes up ahead of an interrupted recording, and the user's own data waits behind it.
mutate "paywall_ahead_of_interrupted_recording" "EmuquTests/PaywallGatePolicyTests" "Emuqu/Sources/Services/PaywallGatePolicy.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/PaywallGatePolicy.swift');s=p.read_text();o='        modal == .paywall\n';assert s.count(o)==1;p.write_text(s.replace(o,'        modal == .trialReminder\n'))"
# The interrupted-recording alert offers Resume while the paywall waits on it.
mutate "interrupted_alert_resumes_behind_the_paywall" "EmuquTests/PaywallGatePolicyTests" "Emuqu/EmuquApp.swift" "import pathlib;p=pathlib.Path('Emuqu/EmuquApp.swift');s=p.read_text();o='guard resumeAllowed, sessionType != .workout else { return false }';assert s.count(o)==1;p.write_text(s.replace(o,'guard sessionType != .workout else { return false }'))"

# The derived rates and a rebuilt analysis snapshot are over the wall clock,
# pauses included, while the snapshot built at Stop is over moving time.
mutate "derived_rates_over_wall_clock" "EmuquTests/ViewSnapshotTests" "Emuqu/Sources/Views/ThresholdCards+DerivedMetrics.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Views/ThresholdCards+DerivedMetrics.swift');s=p.read_text();o='let moving = session.activeWorkoutSeconds ?? wallClock';assert s.count(o)==1;p.write_text(s.replace(o,'let moving = wallClock'))"
mutate "edit_rebuilds_snapshot_over_wall_clock" "EmuquTests/WorkoutReportSmokeTests" "Emuqu/Sources/Views/FitnessSummaryCards+Rewrites.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Views/FitnessSummaryCards+Rewrites.swift');s=p.read_text();o='          let duration = stored.activeWorkoutSeconds';assert s.count(o)==1;p.write_text(s.replace(o,'          let duration = stored.duration'))"
mutate "rebuilt_snapshot_checked_against_wall_clock" "EmuquTests/WorkoutReportSmokeTests" "Emuqu/Sources/Views/FitnessPostSummaryView+Feeling.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Views/FitnessPostSummaryView+Feeling.swift');s=p.read_text();o='stored.activeWorkoutSeconds == inputs.durationSec';assert s.count(o)==1;p.write_text(s.replace(o,'stored.duration == inputs.durationSec'))"
mutate "hrr_peak_not_kept" "EmuquTests/HRRBaselineTests" "Emuqu/Sources/Analysis/HRRCaptureService.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/HRRCaptureService.swift');s=p.read_text();o='provenance: provenance, sessionPeakHR: reference.peakHR';assert s.count(o)==1;p.write_text(s.replace(o,'provenance: provenance, sessionPeakHR: nil'))"
mutate "hrr_peak_not_the_summarys_peak" "EmuquTests/HRRBaselineTests" "Emuqu/Sources/Collection/WorkoutRecorder+Stop.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutRecorder+Stop.swift');s=p.read_text();o='.heartRate).max() ?? 0';assert s.count(o)==1;p.write_text(s.replace(o,'.heartRate).first ?? 0'))"
mutate "hrr_peak_reading_graded" "EmuquTests/HRRBaselineTests" "Emuqu/Sources/Models/HRRSample.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/HRRSample.swift');s=p.read_text();o='guard let one = bestAtOneMinute, one.measuredFrom == .stop else { return nil }';assert s.count(o)==1;p.write_text(s.replace(o,'guard let one = bestAtOneMinute else { return nil }'))"
mutate "hrr_stored_drop_not_from_stop" "EmuquTests/HRRBaselineTests" "Emuqu/Sources/Analysis/HRRCaptureService.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/HRRCaptureService.swift');s=p.read_text();o='drop: sample.drop, peakHR: sample.peakHR,';assert s.count(o)==1;p.write_text(s.replace(o,'drop: reference.referenceHR - sample.hr, peakHR: reference.referenceHR,'))"
mutate "hrr_card_grades_peak" "EmuquTests/HRRBaselineTests" "Emuqu/Sources/Views/WorkoutStatsCards+HRRCard.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Views/WorkoutStatsCards+HRRCard.swift');s=p.read_text();o='        guard one.measuredFrom == .stop else {\n';assert s.count(o)==1;p.write_text(s.replace(o,'        guard one.measuredFrom != .stop else {\n'))"
mutate "hrr_week_mean_mixes_references" "EmuquTests/HRRBaselineTests" "Emuqu/Sources/Views/HRRWeekMeans.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Views/HRRWeekMeans.swift');s=p.read_text();o='fromPeak: Self.mean(readings.compactMap { \$0.drop(from: .peak) })';assert s.count(o)==1;p.write_text(s.replace(o,'fromPeak: Self.mean(readings.map { \$0.drop })'))"
mutate "hrr_flo_average_ignores_setting" "EmuquTests/HRRBaselineTests" "Emuqu/Sources/Assistant/Facts/LiveHRVFacts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/LiveHRVFacts.swift');s=p.read_text();o='private var baseline: HRRBaseline { settings().hrrBaseline }';assert s.count(o)==1;p.write_text(s.replace(o,'private var baseline: HRRBaseline { .stop }'))"
mutate "hrr_from_peak_on_by_default" "EmuquTests/HRRBaselineTests" "Emuqu/Sources/Models/UserSettings+Model.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/UserSettings+Model.swift');s=p.read_text();o='var hrrFromPeak: Bool = false';assert s.count(o)==1;p.write_text(s.replace(o,'var hrrFromPeak: Bool = true'))"
mutate "workout_save_waits_on_strap_stop" "EmuquTests/WorkoutSaveStrapWaitTests" "Emuqu/Sources/Collection/WorkoutRecorder+DeviceFetch.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutRecorder+DeviceFetch.swift');s=p.read_text();o='            return StrapAtStop(points: streamingPoints, stopAfterSave: true, droppedByWindow: [])\n';assert s.count(o)==1;p.write_text(s.replace(o,'            await core.strapRecorder.stopDeviceRecordingIfNeeded(streamHoldsIt: true)\n            return StrapAtStop(points: streamingPoints, stopAfterSave: false, droppedByWindow: [])\n'))"
mutate "strap_stop_after_save_not_held" "EmuquTests/WorkoutSaveStrapWaitTests" "Emuqu/Sources/Collection/StrapRecordingCoordinator+Transfer.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/StrapRecordingCoordinator+Transfer.swift');s=p.read_text();o='    func stopRecordingAfterSave(streamHoldsIt: Bool) async {\n        device.transfersInFlight += 1\n        defer { device.transfersInFlight -= 1 }\n';assert s.count(o)==1;p.write_text(s.replace(o,'    func stopRecordingAfterSave(streamHoldsIt: Bool) async {\n'))"
mutate "flo_workout_hrr_hides_peak_reference" "EmuquTests/HRRBaselineTests" "Emuqu/Sources/Assistant/Facts/WorkoutFacts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/WorkoutFacts.swift');s=p.read_text();o='guard sample.measuredFrom == .peak else { return .integer(sample.drop) }';assert s.count(o)==1;p.write_text(s.replace(o,'guard sample.measuredFrom == .stop else { return .integer(sample.drop) }'))"
mutate "hrr_spoken_line_grades_peak" "EmuquTests/HRRBaselineTests" "Emuqu/Sources/Collection/WorkoutRecorder+Stop.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutRecorder+Stop.swift');s=p.read_text();o='let ask: String = fromPeak ? peakAsk : stopAsk';assert s.count(o)==1;p.write_text(s.replace(o,'let ask: String = fromPeak ? stopAsk : peakAsk'))"
mutate "hrr_spoken_line_quotes_apple_rate" "EmuquTests/HRRBaselineTests" "Emuqu/Sources/Collection/WorkoutRecorder+Stop.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutRecorder+Stop.swift');s=p.read_text();o='let measured = one.provenance == .healthKitComputed';assert s.count(o)==1;p.write_text(s.replace(o,'let measured = one.provenance == .strap'))"
# A memory fact or note saved before marks existed goes to DeepSeek and Gemini.
mutate "legacy_fact_reads_unmarked" "EmuquTests/AppleHealthSharingTests" "Emuqu/Sources/Assistant/Chat/UserFactsStore.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Chat/UserFactsStore.swift');s=p.read_text();o=': Self.unrecordedMark';assert s.count(o)==1;p.write_text(s.replace(o,': nil'))"
mutate "legacy_artifact_reads_unmarked" "EmuquTests/AppleHealthSharingTests" "Emuqu/Sources/Assistant/Chat/AssistantArtifactStore.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Chat/AssistantArtifactStore.swift');s=p.read_text();o=': Self.unrecordedMark';assert s.count(o)==1;p.write_text(s.replace(o,': nil'))"
# The heat readout a training provider reads replays Apple Health workouts.
mutate "heat_recorded_readout_keeps_apple_health" "EmuquTests/HeatTrackingConsentTests" "Emuqu/Sources/Analysis/HeatAcclimationCache.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/HeatAcclimationCache.swift');s=p.read_text();o='archivedWorkouts(since: window.start, keepingAppleHealthImports: false)';assert s.count(o)==1;p.write_text(s.replace(o,'archivedWorkouts(since: window.start, keepingAppleHealthImports: true)'))"
# The iCloud payload carries the motion readings, or zones binned at an Apple Health age.
mutate "upload_keeps_motion_readings" "EmuquTests/CloudSessionPayloadMotionAndProfileTests" "Emuqu/Sources/Storage/CloudSessionPayload.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudSessionPayload.swift');s=p.read_text();o='withoutProfileFigures(withoutAppleHealthOrMotionReadings(session), profile: profile)';assert s.count(o)==1;p.write_text(s.replace(o,'withoutProfileFigures(withoutAppleHealthReadings(session), profile: profile)'))"
mutate "upload_keeps_health_age_zones" "EmuquTests/CloudSessionPayloadMotionAndProfileTests" "Emuqu/Sources/Storage/CloudSessionPayload.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudSessionPayload.swift');s=p.read_text();o='maxHeartRate = own.effectiveMaxHR != settings.effectiveMaxHR';assert s.count(o)==1;p.write_text(s.replace(o,'maxHeartRate = false'))"
# A copy trimmed on another device takes this device's distance source without its distance.
mutate "trimmed_copy_takes_local_distance_source" "EmuquTests/WorkoutDistanceSourceTests" "Emuqu/Sources/Storage/CloudSessionPayload.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudSessionPayload.swift');s=p.read_text();o='remote.distanceMeters == nil ? sameSpan :';assert s.count(o)==1;p.write_text(s.replace(o,'remote.distanceMeters == nil ? true :'))"
# The upload or a training provider judges a workout's profile figures by today's settings, or reads an unrecorded one as safe.
mutate "upload_ignores_profile_record" "EmuquTests/CloudSessionPayloadMotionAndProfileTests" "Emuqu/Sources/Storage/CloudSessionPayload.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudSessionPayload.swift');s=p.read_text();o='let profile = ProfileFromAppleHealth(recordedOn: session.workoutMetadata)';assert s.count(o)==1;p.write_text(s.replace(o,'let profile = ProfileFromAppleHealth(maxHeartRate: false, bodyWeight: false)'))"
mutate "unrecorded_profile_read_as_own" "EmuquTests/CloudSessionPayloadMotionAndProfileTests" "Emuqu/Sources/Storage/CloudSessionPayload.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudSessionPayload.swift');s=p.read_text();o='maxHeartRate = metadata?.maxHeartRateFromAppleHealth != false';assert s.count(o)==1;p.write_text(s.replace(o,'maxHeartRate = metadata?.maxHeartRateFromAppleHealth == true'))"
mutate "pulled_zones_binned_at_default_max" "EmuquTests/PulledWorkoutFiguresTests" "Emuqu/Sources/Analysis/WorkoutProfileFiguresRestore.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/WorkoutProfileFiguresRestore.swift');s=p.read_text();o='        guard hasProfile(settings) else { return .waitingForProfile }\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "pulled_energy_from_pedometer_rows" "EmuquTests/PulledWorkoutFiguresTests" "Emuqu/Sources/Analysis/WorkoutProfileFiguresRestore.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/WorkoutProfileFiguresRestore.swift');s=p.read_text();o='            && metadata.pedometerRows.isEmpty';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "pulled_max_marked_today" "EmuquTests/PulledWorkoutFiguresTests" "Emuqu/Sources/Analysis/WorkoutProfileFiguresRestore.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/WorkoutProfileFiguresRestore.swift');s=p.read_text();o='maxHeartRate(settings.withoutHealthFilledProfile(), on: session.startDate) != maxHR';assert s.count(o)==1;p.write_text(s.replace(o,'CloudSessionPayload.ProfileFromAppleHealth(settings).maxHeartRate'))"
mutate "pulled_figures_dropped_after_waiting" "EmuquTests/PulledWorkoutFiguresTests" "Emuqu/Sources/Collection/PulledWorkoutFiguresQueue.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/PulledWorkoutFiguresQueue.swift');s=p.read_text();o=' + ids.filter { deferred.contains(\$0) })';assert s.count(o)==1;p.write_text(s.replace(o,')'))"
mutate "relay_keeps_model_sentences" "EmuquTests/WebSearchServiceTests" "Emuqu/Sources/Services/ClaudeWebSearchRelay.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/ClaudeWebSearchRelay.swift');s=p.read_text();o='lines: [citation.cited_text])';assert s.count(o)==1;p.write_text(s.replace(o,'lines: [citation.cited_text, block.text])'))"
mutate "claude_refusal_reads_as_network" "EmuquTests/WebSearchServiceTests" "Emuqu/Sources/Services/WebSearchService.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/WebSearchService.swift');s=p.read_text();o='        try Self.checkClaudeStatus(response, body: data)';assert s.count(o)==1;p.write_text(s.replace(o,'        try Self.checkStatus(response)'))"
mutate "pulled_unreadable_settles" "EmuquTests/PulledWorkoutFiguresTests" "Emuqu/Sources/Analysis/WorkoutProfileFiguresRestore.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/WorkoutProfileFiguresRestore.swift');s=p.read_text();o='case .unreadable: return .waiting';assert s.count(o)==1;p.write_text(s.replace(o,'case .unreadable: return .settled'))"
mutate "pulled_weight_dated_on_old_workout" "EmuquTests/PulledWorkoutFiguresTests" "Emuqu/Sources/Collection/WorkoutEnergyWriteBack.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutEnergyWriteBack.swift');s=p.read_text();o='in: &estimate, now: date)';assert s.count(o)==1;p.write_text(s.replace(o,'in: &estimate, now: .distantPast)'))"
mutate "pulled_waiting_workout_settled" "EmuquTests/PulledWorkoutFiguresTests" "Emuqu/Sources/Collection/SessionReanalysisCoordinator+PulledWorkoutFigures.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/SessionReanalysisCoordinator+PulledWorkoutFigures.swift');s=p.read_text();o='        case .waiting: pass.record(sessionId, settled: false)';assert s.count(o)==1;p.write_text(s.replace(o,'        case .waiting: pass.record(sessionId, settled: true)'))"
mutate "claude_refusal_hides_reason" "EmuquTests/WebSearchServiceTests" "Emuqu/Sources/Assistant/Facts/SettingsFacts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/SettingsFacts.swift');s=p.read_text();o='claudeRefusedDetail(status: status, message: message))';assert s.count(o)==1;p.write_text(s.replace(o,'noRouteDetail)'))"
mutate "unmarked_weight_marked_typed_without_readings" "EmuquTests/VO2MaxCoordinatorTests" "Emuqu/Sources/Services/VO2MaxCoordinator+Settings.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/VO2MaxCoordinator+Settings.swift');s=p.read_text();o='        guard !readings.isEmpty else { return weights }\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "rebuild_drops_health_age_mark" "EmuquTests/CloudSessionPayloadMotionAndProfileTests" "Emuqu/Sources/Models/WorkoutMetadata+AppleHealthMarks.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/WorkoutMetadata+AppleHealthMarks.swift');s=p.read_text();o='maxHeartRateFromAppleHealth.map { \$0 || profile.maxHeartRate }';assert s.count(o)==1;p.write_text(s.replace(o,'maxHeartRateFromAppleHealth.map { \$0 }'))"
mutate "save_records_no_age_mark" "EmuquTests/CloudSessionPayloadMotionAndProfileTests" "Emuqu/Sources/Models/WorkoutMetadata+AppleHealthMarks.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/WorkoutMetadata+AppleHealthMarks.swift');s=p.read_text();o='        maxHeartRateFromAppleHealth = profile.maxHeartRate\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
# Zone times binned from Apple Watch heart rate go to iCloud.
mutate "watch_zone_times_uploaded" "EmuquTests/CloudSessionPayloadMotionAndProfileTests" "Emuqu/Sources/Storage/CloudSessionPayload.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudSessionPayload.swift');s=p.read_text();o='return healthOffsets.isEmpty ? snapshot : snapshot.withHeartRateZones(.withheld)';assert s.count(o)==1;p.write_text(s.replace(o,'return snapshot'))"
# The name of a saved route that may be Apple Health's goes to iCloud or a training provider, or is lost on pull.
mutate "apple_health_route_name_uploaded" "EmuquTests/StoredWorkoutSharingTests" "Emuqu/Sources/Storage/CloudSessionPayload.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudSessionPayload.swift');s=p.read_text();o='        if metadata.recognizedRouteNameMayBeFromAppleHealth { stripped.recognizedRouteName = nil }\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "unmarked_route_name_read_as_phone" "EmuquTests/StoredWorkoutSharingTests" "Emuqu/Sources/Models/WorkoutMetadata+AppleHealthMarks.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/WorkoutMetadata+AppleHealthMarks.swift');s=p.read_text();o='recognizedRouteName != nil && recognizedRouteFromAppleHealth != false';assert s.count(o)==1;p.write_text(s.replace(o,'recognizedRouteName != nil && recognizedRouteFromAppleHealth == true'))"
mutate "apple_health_route_name_not_restored" "EmuquTests/StoredWorkoutSharingTests" "Emuqu/Sources/Storage/CloudSessionPayload.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudSessionPayload.swift');s=p.read_text();o='        restoreAppleHealthRouteNames(into: &metadata, from: local)\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "carried_route_name_loses_mark" "EmuquTests/StoredWorkoutSharingTests" "Emuqu/Sources/Services/WorkoutRecoveryService+CarryForward.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/WorkoutRecoveryService+CarryForward.swift');s=p.read_text();o='            new.recognizedRouteFromAppleHealth = old.recognizedRouteFromAppleHealth\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
# A weight Settings filled from Apple Health goes to iCloud in the VO2max estimate's list, or the energy worked out at it is not marked.
mutate "health_filled_weight_uploaded" "EmuquTests/UserSettingsDecodeContractTests" "Emuqu/Sources/Models/UserSettings+AppleHealth.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/UserSettings+AppleHealth.swift');s=p.read_text();o='        copy.vo2MaxEstimate.typedWeights.removeAll(where: \.mayBeFromAppleHealth)\n';assert s.count(o)==1;p.write_text(s.replace(o,''))"
mutate "health_filled_weight_not_restored" "EmuquTests/UserSettingsDecodeContractTests" "Emuqu/Sources/Models/UserSettings+AppleHealth.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/UserSettings+AppleHealth.swift');s=p.read_text();o='copy.vo2MaxEstimate.typedWeights = (restored + held).sorted';assert s.count(o)==1;p.write_text(s.replace(o,'copy.vo2MaxEstimate.typedWeights = restored.sorted'))"
mutate "settings_weight_dated_unmarked" "EmuquTests/VO2MaxCoordinatorTests" "Emuqu/Sources/Services/VO2MaxCoordinator+Settings.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Services/VO2MaxCoordinator+Settings.swift');s=p.read_text();o='filledFromAppleHealth: filledFromAppleHealth))';assert s.count(o)==1;p.write_text(s.replace(o,'filledFromAppleHealth: false))'))"
mutate "health_weight_energy_unmarked" "EmuquTests/WorkoutEnergyWriteBackTests" "Emuqu/Sources/Collection/WorkoutEnergyWriteBack.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Collection/WorkoutEnergyWriteBack.swift');s=p.read_text();o='recordEnergyWeight(fromAppleHealth: weight.restsOnAppleHealth)';assert s.count(o)==1;p.write_text(s.replace(o,'recordEnergyWeight(fromAppleHealth: false)'))"
mutate "health_history_weight_not_marked" "EmuquTests/BodyWeightInEffectTests" "Emuqu/Sources/Analysis/BodyWeightInEffect.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/BodyWeightInEffect.swift');s=p.read_text();o='restsOnAppleHealth: kg != nil';assert s.count(o)==1;p.write_text(s.replace(o,'restsOnAppleHealth: false'))"
mutate "replaced_health_filled_weight_still_marks" "EmuquTests/BodyWeightInEffectTests" "Emuqu/Sources/Analysis/BodyWeightInEffect.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Analysis/BodyWeightInEffect.swift');s=p.read_text();o='inEffect.contains(where: \.mayBeFromAppleHealth)';assert s.count(o)==1;p.write_text(s.replace(o,'settings.contains(where: \.mayBeFromAppleHealth)'))"
# A memory add tells a training provider the text of a fact written from Apple Health that it pushed out.
mutate "evicted_health_fact_text_shown" "EmuquTests/UserFactsStoreTests" "Emuqu/Sources/Assistant/Facts/AssistantMemoryFacts.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Assistant/Facts/AssistantMemoryFacts.swift');s=p.read_text();o='let shown = evicted.filter { sharing.mayRead(\$0.sensitivity) }';assert s.count(o)==1;p.write_text(s.replace(o,'let shown = evicted'))"
# A pedometer row's METs, or the energy and load worked out from them, reach iCloud or a training provider, or the load changes where they are left out.
mutate "pedometer_row_mets_kept" "EmuquTests/CloudSessionPayloadMotionAndProfileTests" "Emuqu/Sources/Storage/HealthDataShaping.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/HealthDataShaping.swift');s=p.read_text();o='alpha1: alpha1, mets: nil,';assert s.count(o)==1;p.write_text(s.replace(o,'alpha1: alpha1, mets: mets,'))"
mutate "pedometer_energy_uploaded" "EmuquTests/CloudSessionPayloadMotionAndProfileTests" "Emuqu/Sources/Storage/CloudSessionPayload.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudSessionPayload.swift');s=p.read_text();o='if profile.bodyWeight || !metadata.pedometerRows.isEmpty {';assert s.count(o)==1;p.write_text(s.replace(o,'if profile.bodyWeight {'))"
mutate "pedometer_mets_not_restored" "EmuquTests/CloudSessionPayloadMotionAndProfileTests" "Emuqu/Sources/Storage/CloudSessionPayload.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Storage/CloudSessionPayload.swift');s=p.read_text();o='mets: restoresDistance ? local.mets : mets';assert s.count(o)==1;p.write_text(s.replace(o,'mets: mets'))"
mutate "stored_met_load_ignored" "EmuquTests/TrainingLoadPrecedenceTests" "Emuqu/Sources/Models/WorkoutMetadata+TrainingLoad.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/WorkoutMetadata+TrainingLoad.swift');s=p.read_text();o='        metLoad ?? computedMETLoad\n';assert s.count(o)==1;p.write_text(s.replace(o,'        computedMETLoad\n'))"
mutate "met_load_filled_from_stripped_rows" "EmuquTests/TrainingLoadPrecedenceTests" "Emuqu/Sources/Models/WorkoutMetadata+TrainingLoad.swift" "import pathlib;p=pathlib.Path('Emuqu/Sources/Models/WorkoutMetadata+TrainingLoad.swift');s=p.read_text();o='return (samples ?? []).contains { rows.contains(\$0.offsetSec) && (\$0.mets != nil || \$0.paceSecPerKm != nil) }';assert s.count(o)==1;p.write_text(s.replace(o,'return true'))"
echo
echo "  $PASS caught, $FAIL survived, $INVALID did not compile, $SKIP skipped"
# The shares are cut from the count of `mutate "` lines. A mutation called any
# other way would fall past the last share and run in none of them.
if (( MUTATION_INDEX != MUTATION_TOTAL )); then
    echo "  $MUTATION_INDEX mutations ran through the shares, but $MUTATION_TOTAL lines start with 'mutate \"'." >&2
    echo "  Start every mutation with 'mutate \"' at the beginning of a line." >&2
    exit 1
fi
# A share that ran nothing measured nothing.
if [[ -z "$FILTER" ]] && (( PASS + FAIL + SKIP + INVALID == 0 )); then
    echo "  No mutation ran in share $SHARD: fewer mutations than shares." >&2
    exit 1
fi
# A SKIP means the mutation was never applied or the suite could not be run —
# in either case that mutation was NOT verified. Treating skips as success is
# the same "reports clean while measuring nothing" failure this whole script
# exists to catch, so they fail the run.
# A mutation that does not compile was never seen by a test either.
if (( FAIL != 0 || SKIP != 0 || INVALID != 0 )); then
    if (( INVALID != 0 )); then
        echo
        echo "  $INVALID mutation(s) do not compile, so no test was asked about them."
        echo "  That is a bug in the mutation: rewrite it to change behaviour, not syntax."
    fi
    if (( SKIP != 0 )); then
        echo
        echo "  $SKIP mutation(s) were NOT verified. A skip is not a pass."
        echo "  'already red' usually means another xcodebuild was running against"
        echo "  the same derived data — run this script on its own."
    fi
    exit 1
fi
