#!/usr/bin/env bash
set -euo pipefail

# Debt budgets may fall. They may not rise. Coverage floors are the mirror
# image: they may rise, and they may not fall.
#
# Every gate in `enforce_tech_debt_budgets.sh` and `enforce_swiftlint_budget.sh`
# compares `count > budget`, and every budget currently sits exactly at its
# measured value. That is the ratchet working — but a ratchet whose stop can be
# unscrewed is a suggestion. The cheapest way to make CI green after adding a
# `try?` is to edit `.ci/try_optional_budget.txt`, and nothing else tells the
# difference between paying the debt and moving the goalpost.
#
# So: compare every `.ci/*.txt` value against the baseline ref (on a pull
# request, the tip of the target branch — not the merge base, so a budget
# lowered on the target after the branch point reads as a raise here; on a
# push, the tip before the push). A decrease is the point of the exercise. An
# increase fails unless the commit range explicitly says why, via a trailer in
# any commit message, with a reason after the file name:
#
#     budget-raise-ok: .ci/shared_usage_budget.txt <reason>
#
# Each acknowledged raise is printed with its reason and listed on the run's
# summary page.
#
# The escape hatch is deliberate and deliberately noisy — some raises are
# legitimate (a vendored subsystem lands, a threshold is retuned) and those
# should be a sentence in the history rather than an invisible edit.
#
# DIRECTION MATTERS. Not every `.ci/*.txt` is a ceiling: every `min_*` file is
# a floor — `min_coverage.txt`, `min_coverage_logic.txt`,
# `min_coverage_views.txt`, `min_localization_coverage.txt`,
# `min_science_register_entries.txt` today. Compare those as though smaller were always better and gutting the
# logic-coverage floor from 37 % to 5 % prints "ratcheted: 37 -> 5" and passes —
# the one edit the script exists to catch, waved through with congratulations.
# Files named `min_*` ratchet upward, and a decrease is what needs justifying.
#
# A value is a number, whole or decimal (`min_coverage_views.txt` is 43.5).
# Skipping anything that is not a bare integer left that floor free to fall.
# A budget that held a number at the baseline and is now deleted, or no longer
# a number, is loosened too: `check_coverage.sh` falls back to far lower
# built-in floors when its file is missing. A file that was not a number at
# the baseline either (`scoring_constants_hash.txt`, a version and a digest) is
# not a budget, and is listed as not compared.

BASE_REF="${1:-}"
CI_DIR="${CI_DIR:-.ci}"

if [[ ! -d "$CI_DIR" ]]; then
    echo "check_budget_monotonicity: no $CI_DIR directory; nothing to check."
    exit 0
fi

if ! git rev-parse --git-dir >/dev/null 2>&1; then
    echo "check_budget_monotonicity: not a git repository; skipping."
    exit 0
fi

# Resolve the baseline. In CI, GITHUB_BASE_REF names the PR target — a real
# branch someone is proposing to merge into, which is the only place this check
# means anything.
#
# The local fallback is deliberately NOT `HEAD~1`. On a solo repo whose history
# is squashed before it goes public, HEAD~1 is a commit that is about to stop
# existing; asserting things about a diff against it manufactures work with
# nobody on the other end of it. Worse, it fires on your own uncommitted work
# in progress, so the only way to a green local run is a justification
# addressed to no one. No explicit baseline and no PR target means no
# comparison. Pass a ref explicitly (`check_budget_monotonicity.sh main`) when
# you actually want one.
#
# PUSH-TO-MAIN IS THE HOLE `BUDGET_BASE_REF` closes. `GITHUB_BASE_REF` is set
# only for pull_request events. This repo is developed by committing straight
# to `main`, so with only `GITHUB_BASE_REF` every run that actually matters
# prints "no PR baseline … Skipping" and compares nothing — every ratchet in
# `.ci/`, all sitting exactly at their measured value, unprotected by the one
# gate whose entire job is to stop a budget being edited instead of paid.
# `ci.yml` resolves the baseline itself — the `baseline-ref` input when given,
# else the parent commit `HEAD~1`, else `HEAD` on a root commit with budget
# edits in the tree — and passes it as `BUDGET_BASE_REF` with
# `BUDGET_REQUIRE_BASELINE=1`. `gates.yml` passes the pull request's base or
# the tip before the push as an argument, also with a baseline required.
# `make budget-monotonicity` passes the merge base with `origin/main` (or
# `HEAD` where there is none). Running this script directly with no baseline
# still skips, deliberately, for the reasons above.

# No usable baseline.
#
# Skipping is right locally and wrong in CI. A release gate that cannot compare
# must say so rather than pass; otherwise "enforced" and "did not run" print
# the same green tick.
no_baseline() {
    local reason="$1"
    if [[ -n "${BUDGET_REQUIRE_BASELINE:-}" ]]; then
        echo "check_budget_monotonicity: $reason." >&2
        echo "A baseline is REQUIRED here — refusing to report enforcement that did not happen." >&2
        exit 1
    fi
    echo "check_budget_monotonicity: $reason; skipping (set BUDGET_REQUIRE_BASELINE=1 to make this fatal)."
    exit 0
}

# A push's baseline is the tip before the push (`BUDGET_PUSH_BEFORE`, which
# gates.yml sets from `github.event.before`), so every pushed commit is inside
# the compared range and inside the trailer scan. A forced push replaces the
# tip it overwrote, so no ref in the checkout reaches that commit and even a
# full-history checkout does not hold it; in CI it is fetched by its SHA, as
# check_scoring_governance.sh fetches it. A push whose tip before it cannot be
# had has no baseline, and with a baseline required it fails: the parent
# commit holds only the last commit's change, so a raise in an earlier commit
# of a forced push would go unseen.
push_baseline() {
    local before="$1"
    if [[ "${GITHUB_ACTIONS:-}" == "true" && "$before" =~ ^[0-9a-f]{40}$ ]] \
        && ! git rev-parse --verify --quiet "${before}^{commit}" >/dev/null; then
        if ! git fetch --quiet --no-tags origin "$before" >/dev/null 2>&1; then
            echo "check_budget_monotonicity: fetching $before from origin failed" >&2
        fi
    fi
    git rev-parse --verify --quiet "${before}^{commit}" >/dev/null || return 1
    printf '%s' "$before"
}

if [[ -z "$BASE_REF" ]]; then
    if [[ -n "${GITHUB_BASE_REF:-}" ]]; then
        BASE_REF="origin/${GITHUB_BASE_REF}"
    elif [[ -n "${BUDGET_PUSH_BEFORE:-}" ]]; then
        if [[ "$BUDGET_PUSH_BEFORE" =~ ^0{40}$ ]]; then
            no_baseline "the tip before this push is the null SHA (the branch was created)"
        fi
        BASE_REF="$(push_baseline "$BUDGET_PUSH_BEFORE")" \
            || no_baseline "the tip before this push ($BUDGET_PUSH_BEFORE) is not in this checkout and could not be fetched"
    elif [[ -n "${BUDGET_BASE_REF:-}" ]]; then
        BASE_REF="${BUDGET_BASE_REF}"
    else
        # With no baseline this function exits before any file is read — there
        # is no working-tree-vs-HEAD comparison "for free". To check your own
        # uncommitted budget edits, ask for it by name:
        #
        #     ./scripts/check_budget_monotonicity.sh HEAD
        no_baseline "no baseline supplied"
    fi
fi

# An all-zero SHA (what a push event reports as `before` for a new or
# force-pushed branch, should a caller ever pass one) is not a baseline, it is
# the absence of one.
if [[ "$BASE_REF" =~ ^0{40}$ ]]; then
    no_baseline "baseline is the null SHA (new or force-pushed branch)"
fi

if ! git rev-parse --verify --quiet "$BASE_REF^{commit}" >/dev/null; then
    no_baseline "baseline '$BASE_REF' is not resolvable"
fi

# Collect the acknowledged raises from every commit message in the range. A
# trailer counts only with a reason after the file name: a bare
# `budget-raise-ok: <file>` acknowledges nothing.
raise_trailers="$(git log --format=%B "${BASE_REF}..HEAD" 2>/dev/null \
    | grep -Ei '^budget-raise-ok:[[:space:]]*[^[:space:]]+[[:space:]]+[^[:space:]]' \
    | sed -E 's/^[Bb][^:]*:[[:space:]]*//' || true)"
allowed_changes="$(awk '{ print $1 }' <<< "$raise_trailers")"

is_allowed() {
    local file="$1"
    [[ -n "$allowed_changes" ]] || return 1
    grep -Fxq "$file" <<< "$allowed_changes"
}

# The reason a trailer gives for raising `file`.
raise_reason() {
    awk -v f="$1" '$1 == f { $1 = ""; sub(/^ +/, ""); print; exit }' <<< "$raise_trailers"
}

# `min_*` budgets are floors: the value is a minimum to clear, so raising it
# tightens the gate and lowering it loosens one.
is_floor() {
    [[ "$(basename "$1")" == min_* ]]
}

read_number() {
    # Budget files hold a single non-negative number, whole or decimal.
    # Anything else fails here; the caller decides what that means.
    local raw="$1"
    raw="$(tr -d '[:space:]' <<< "$raw")"
    [[ "$raw" =~ ^[0-9]+(\.[0-9]+)?$ ]] || return 1
    printf '%s' "$raw"
}

# Succeeds when stdin is a keyed floor file: comment lines and at least one
# "<key> <number>" line, nothing else.
keyed_floors() {
    python3 -c '
import re, sys
lines = [l.split() for l in sys.stdin if l.strip() and not l.lstrip().startswith("#")]
ok = lines and all(len(f) == 2 and re.fullmatch(r"[0-9]+(\.[0-9]+)?", f[1]) for f in lines)
sys.exit(0 if ok else 1)'
}

# Prints "<key> <baseline> -> <current>" for each key of keyed floor file $1
# (baseline text) whose floor is lower, or gone, in $2 (current text).
keyed_loosenings() {
    python3 -c '
import sys
def floors(text):
    out = {}
    for line in text.splitlines():
        fields = line.split()
        if len(fields) == 2 and not line.lstrip().startswith("#"):
            try:
                out[fields[0]] = float(fields[1])
            except ValueError:
                pass
    return out
before, after = floors(sys.argv[1]), floors(sys.argv[2])
for key, value in before.items():
    if key not in after:
        print(f"{key} {value:g} -> (removed)")
    elif after[key] < value:
        print(f"{key} {value:g} -> {after[key]:g}")' "$1" "$2"
}

# Succeeds when moving from $2 (baseline) to $3 (current) loosens budget $1.
# awk, not `(( ))`: bash arithmetic is integer-only and rejects 43.5.
loosens() {
    local file="$1" previous="$2" current="$3"
    if is_floor "$file"; then
        awk -v a="$current" -v b="$previous" 'BEGIN { exit !(a < b) }'
    else
        awk -v a="$current" -v b="$previous" 'BEGIN { exit !(a > b) }'
    fi
}

# Record a loosening: echoed when a trailer acknowledges it, else a violation.
report_loosened() {
    local file="$1" change="$2"
    if is_allowed "$file"; then
        echo "  ALLOWED: $file $change (acknowledged: $(raise_reason "$file"))"
        # Every acknowledged raise is listed on the run's summary page, so a
        # loosened budget is seen on the run that loosened it.
        if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
            echo "- Budget loosened: \`$file\` $change. Reason: $(raise_reason "$file")" >> "$GITHUB_STEP_SUMMARY"
        fi
    else
        violations+=("$file $change")
    fi
}

# Every budget file in the tree or at the baseline, so a deleted one is seen.
budget_files() {
    {
        find "$CI_DIR" -maxdepth 1 -name '*.txt'
        git ls-tree --name-only "$BASE_REF" -- "$CI_DIR/" | grep '\.txt$' || true
    } | sed 's#^\./##' | sort -u
}

violations=()
compared=0
not_budgets=()

while IFS= read -r file; do
    # A file that did not exist at the baseline is a new budget, not a raise.
    previous_raw="$(git show "${BASE_REF}:${file}" 2>/dev/null || true)"
    [[ -n "$previous_raw" ]] || continue
    # A keyed floor file (`min_coverage_areas.txt`: one "<area> <floor>" per
    # line) is compared area by area: an area whose floor fell, or that was
    # removed, loosens it.
    if is_floor "$file" && keyed_floors <<< "$previous_raw" >/dev/null; then
        compared=$((compared + 1))
        while IFS= read -r change; do
            [[ -n "$change" ]] && report_loosened "$file" "$change"
        done < <(keyed_loosenings "$previous_raw" "$(cat "$file" 2>/dev/null || true)")
        continue
    fi
    if ! previous="$(read_number "$previous_raw")"; then
        not_budgets+=("$file"); continue
    fi

    compared=$((compared + 1))
    if [[ ! -f "$file" ]]; then
        report_loosened "$file" "${previous} -> (deleted)"; continue
    fi
    if ! current="$(read_number "$(cat "$file")")"; then
        report_loosened "$file" "${previous} -> (not a number)"; continue
    fi
    # Debt ceilings are counts, and the gates that read them accept only a
    # whole number. `83` -> `83.0` compares equal here but is a value those
    # gates refuse, so a ceiling that stops being whole is a change to justify.
    # `08` equals 8 to awk, but bash reads a leading zero as octal and every
    # `(( count > budget ))` gate turns into an error that `if` reads as false.
    if [[ "$current" =~ ^0[0-9] ]]; then
        report_loosened "$file" "${previous} -> ${current} (leading zero: bash reads it as octal)"; continue
    fi
    if ! is_floor "$file" && [[ "$previous" =~ ^[0-9]+$ && ! "$current" =~ ^[0-9]+$ ]]; then
        report_loosened "$file" "${previous} -> ${current} (no longer a whole number)"; continue
    fi

    if loosens "$file" "$previous" "$current"; then
        report_loosened "$file" "${previous} -> ${current}"
    elif loosens "$file" "$current" "$previous"; then
        echo "  ratcheted: $file ${previous} -> ${current}"
    fi
done < <(budget_files)

# The limits the budgets are counted AGAINST live outside `.ci/`: SwiftLint's
# thresholds and rule lists, and the spec and large-file limits in the gate
# scripts. Raising one lowers every count at once, so the budgets above never
# move and the ratchet never sees it. Any change to them needs the same trailer.
threshold_lines() {
    case "$1" in
        .swiftlint.yml) cat ;;
        scripts/check_refactor_spec_conformance.sh) grep -E '^MAX_(BODY|DEPTH) = ' || true ;;
        scripts/enforce_tech_debt_budgets.sh) grep -E 'LARGE_FILE_THRESHOLD:-' || true ;;
    esac
}
for file in .swiftlint.yml scripts/check_refactor_spec_conformance.sh scripts/enforce_tech_debt_budgets.sh; do
    before="$(git show "${BASE_REF}:${file}" 2>/dev/null | threshold_lines "$file")"
    after="$(threshold_lines "$file" < "$file" 2>/dev/null || true)"
    if [[ "$before" != "$after" ]]; then
        report_loosened "$file" "(gate thresholds changed)"
    fi
done

if (( ${#not_budgets[@]} > 0 )); then
    echo "  not compared (not a number at ${BASE_REF}): ${not_budgets[*]}"
fi

if (( ${#violations[@]} > 0 )); then
    echo >&2
    echo "ERROR: gate loosened without justification (base: ${BASE_REF}):" >&2
    for violation in "${violations[@]}"; do
        echo "  - $violation" >&2
    done
    echo >&2
    echo "Debt ceilings ratchet down; coverage floors (min_*) ratchet up. Pay the" >&2
    echo "debt, or record the reason — either as a commit message trailer:" >&2
    echo >&2
    echo "    budget-raise-ok: <path> <why this gate legitimately loosened>" >&2
    exit 1
fi

echo "check_budget_monotonicity: clean. ${compared} budgets compared against ${BASE_REF}."
