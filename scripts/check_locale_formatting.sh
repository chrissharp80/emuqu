#!/usr/bin/env bash
#
# CI guard: user-facing decimal formatting must name a locale.
#
# Why this exists. `String(format: "%.1f", x)` takes NO locale, and with no
# locale Foundation formats POSIX-style: the decimal separator is always ".".
# The app ships 16 non-English localizations, and in de/fr/es/it/pt and the
# rest the separator is ",", so a metric would render as "3.5" to users whose
# language writes "3,5".
#
# The required form is `String(format: "%.1f", locale: .current, x)`.
#
# SCOPE — deliberately narrow, and the narrowness is the point:
#
#   * Only float conversions (%f/%e/%g). A locale changes those in exactly the
#     way we want.
#
#   * NEVER integer conversions. A locale also adds GROUPING separators, so
#     `String(format: "%d:%02d", 1234, 7)` becomes "1.234:07" in German — a
#     corrupted duration, not a localized one. Measured, not assumed. Any format
#     string mixing %d with %f is left alone for a human to split.
#
#   * Only directories whose output a person reads: the Watch app, Views/ and Export/ (all of
#     whose format sites are PDF report text — CSVExporter has none, and must
#     keep none, since a comma decimal separator would break the columns).
#     Analysis/, Services/, Storage/ and friends mostly compute and log; POSIX
#     is right there.
#
#     "mostly" was doing a lot of work in that sentence.
#     Four of them do not compute, they WRITE PROSE THE USER READS:
#     `AnalysisSummaryGenerator` ("Your HRV is low at 45ms"),
#     `CoachReportGenerator`, `ScoreDetailBuilder` (the score
#     breakdown shown on the dashboard) and `MorningResultsViewModel`. Between
#     them they held 102 unlocalized decimal sites that this gate reported
#     nothing about while printing "clean. User-facing decimals name a locale."
#     All 102 now pass `locale: .current`, and the four are in scope below so
#     they stay that way. The rest of Analysis/ genuinely does compute, and
#     stays out. Assistant/ is excluded as a directory because it is genuinely mixed
#     — WorkoutAIContext and AssistantSystemPrompt build LLM prompts, where
#     unambiguous POSIX numbers are what we want the model to see — so only the
#     files in it whose output a person reads or hears are guarded: the view
#     file, and `WorkoutTriggerEngine`, whose coaching messages are shown and
#     spoken during a workout.
#
#   * Logging calls are skipped wherever they appear. A log line is machine
#     output that happens to live in a UI file.
#
# Exit 0 clean, 1 on violations, 2 on config error.

set -uo pipefail
cd "$(dirname "$0")/.."

# The Watch app is all display: every number it formats is read on the wrist.
SCAN_DIRS=("Emuqu/Sources/Views" "Emuqu/Sources/Export" "Emuqu/Sources/Assistant/Views" "Emuqu/Sources/ViewModels" "EmuquWatch Watch App")
# Narrative generators: they live under Analysis/ and ViewModels/ but their
# output is sentences, not numbers for a machine.
SCAN_GLOBS=(
    "Emuqu/Sources/Analysis/AnalysisSummaryGenerator"*.swift
    "Emuqu/Sources/Analysis/CoachReportGenerator"*.swift
    "Emuqu/Sources/Analysis/ScoreDetailBuilder.swift"
    "Emuqu/Sources/Assistant/WorkoutTriggerEngine"*.swift
)
# `SessionStorageDiagnostic` builds its strings in Storage/ but they are
# rendered by `SettingsDiagnosticsViews`. A gate that scans where a string is
# WRITTEN rather than where it is SHOWN misses exactly this shape — the RMSSD
# and SDNN figures on the diagnostics screen printed a hardcoded "." decimal
# separator to every comma-locale user.
SCAN_FILES=(
    "Emuqu/EmuquApp.swift"
    "Emuqu/Sources/Storage/SessionStorageDiagnostic.swift"
    "${SCAN_GLOBS[@]}"
)

for d in "${SCAN_DIRS[@]}"; do
    if [[ ! -d "$d" ]]; then
        echo "check_locale_formatting: scan directory missing: $d" >&2
        echo "check_locale_formatting: fix the path in this script, or remove the entry." >&2
        exit 2
    fi
done
for f in "${SCAN_FILES[@]}"; do
    if [[ ! -f "$f" ]]; then
        echo "check_locale_formatting: scan file missing: $f" >&2
        echo "check_locale_formatting: fix the path in this script, or remove the entry." >&2
        exit 2
    fi
done

# The Python runs from a function rather than from inside "$( … )": bash 3.2
# (macOS /bin/bash) scans a here-document inside a command substitution for
# quotes, and an odd number of ' in the Python ends the substitution early.
scan_violations() {
    python3 - "$@" <<'PY'
import re, sys, pathlib

# The call may be split across lines, so the whole file is searched, and the
# locale is looked for inside THIS call's parentheses, not anywhere on the line.
FMT   = re.compile(r'(?:\b(?:NS)?String|\.init)\(\s*format:\s*(?:String\(\s*localized:\s*|NSLocalizedString\(\s*)?"((?:[^"\\\n]|\\.)*)"')
FLOAT = re.compile(r"%[-+ #0-9.']*[efgEFG]")
INT   = re.compile(r"%[-+ #0-9.']*(?:l{0,2}[diu])")
LOG   = re.compile(r'\b(debugLog|NSLog|os_log)\s*\(')


def call_text(text, start):
    """From `String(` at `start` to its closing parenthesis."""
    depth, i, in_string = 0, start, False
    while i < len(text):
        c = text[i]
        if in_string:
            if c == "\\":
                i += 1
            elif c == '"':
                in_string = False
        elif c == '"':
            in_string = True
        elif c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
            if depth == 0:
                return text[start:i + 1]
        i += 1
    return text[start:]


paths = []
for arg in sys.argv[1:]:
    p = pathlib.Path(arg)
    paths.extend(sorted(p.rglob('*.swift')) if p.is_dir() else [p])

for f in paths:
    text = f.read_text(encoding='utf-8', errors='ignore')
    lines = text.split('\n')
    for m in FMT.finditer(text):
        n = text.count('\n', 0, m.start()) + 1
        line = lines[n - 1]
        if line.lstrip().startswith('//') or LOG.search(line):
            continue
        if re.search(r'\blocale:', call_text(text, m.start())):
            continue
        fmt = m.group(1)
        if FLOAT.search(fmt) and not INT.search(fmt):
            print(f"{f}:{n}: String(format: \"{fmt}\", …) has no locale")
PY
}

VIOLATIONS="$(scan_violations "${SCAN_DIRS[@]}" "${SCAN_FILES[@]}")"
# Without this, a crash in the measurement prints nothing and reads as clean.
measure_status=$?
if (( measure_status != 0 )); then
    echo "check_locale_formatting: the scan itself failed (exit ${measure_status}); nothing was measured." >&2
    exit 2
fi

if [[ -n "$VIOLATIONS" ]]; then
    COUNT="$(printf '%s\n' "$VIOLATIONS" | grep -c .)"
    echo "check_locale_formatting: $COUNT user-facing site(s) format a decimal without a locale." >&2
    printf '%s\n' "$VIOLATIONS" >&2
    echo >&2
    echo "Pass the locale explicitly:" >&2
    echo '    String(format: "%.1f", locale: .current, value)' >&2
    echo >&2
    echo "Without it the separator is always \".\", so users reading de/fr/es/it/pt" >&2
    echo "and the other localizations see \"3.5\" where their language writes \"3,5\"." >&2
    exit 1
fi

echo "check_locale_formatting: clean. Every float String(format:) in the scoped directories and files names a locale."
exit 0
