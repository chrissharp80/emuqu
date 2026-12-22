#!/usr/bin/env bash
#
# An Apple Health read that failed or timed out is not an empty answer.
#
# ## Why this exists
#
# A HealthKit query that fails (the store locked, a timeout, an I/O error)
# hands its result handler an error and no samples. Read with the error
# ignored, that is "no workouts", "0 steps", "no route", and a caller that
# keeps the result keeps it as data: a heat readout computed without the
# Watch's workouts, a crash-shortened workout rewritten with distance only
# while its Watch route sits in Health, a Fitness card cached with "0 workout
# steps". The
# rule (`TrainingHealthQueries.answersAsNone`) is that only an authorization
# refusal, `errorNoData` or Health missing from the device answers a read
# with none; anything else leaves it unanswered. A query handler that drops
# its error, and a bounded query whose timeout (`nil`) is defaulted to an
# empty value, are the two shapes that break the rule, and both are visible
# in the source.
#
# ## The rules
#
# 1. Every result handler of a HealthKit query is written inline, and its
#    last parameter — the error, in every HealthKit query handler — is named
#    and read in the body. `_` there, or a name the body never reads, is a
#    violation. A handler passed by name is reported: its body is not here.
# 2. A `runBoundedQuery` result is never defaulted to an empty value
#    (`?? 0`, `?? []`, `?? false`, `?? [:]`, `?? ""`, `?? .zero`) right after
#    the call: `nil` is how it says the query timed out.
#
# Lexical, as the other source gates are: a result stored first and
# defaulted later, or a helper that returns nil for unanswered and is then
# defaulted, is not seen. Comments and string literals are blanked first.
#
# Exit 0 clean, 1 on violation, 2 on config error.
set -uo pipefail
cd "$(dirname "$0")/.."

if (( $# == 0 )); then
    SOURCE_ROOTS=("Emuqu" "EmuquWatch Watch App")
else
    SOURCE_ROOTS=("$@")
fi

if ! find "${SOURCE_ROOTS[@]}" -name '*.swift' -print -quit 2>/dev/null | grep -q .; then
    echo "check_health_read_errors: no Swift sources found under: ${SOURCE_ROOTS[*]}" >&2
    exit 2
fi

python3 - "${SOURCE_ROOTS[@]}" <<'PY'
import pathlib
import re
import sys

QUERY_TYPES = (
    "HKSampleQuery", "HKStatisticsQuery", "HKStatisticsCollectionQuery", "HKAnchoredObjectQuery",
    "HKWorkoutRouteQuery", "HKQuantitySeriesSampleQuery", "HKHeartbeatSeriesQuery", "HKObserverQuery",
    "HKActivitySummaryQuery", "HKCorrelationQuery", "HKSourceQuery", "HKDocumentQuery",
    "HKElectrocardiogramQuery", "HKVerifiableClinicalRecordQuery",
)
CALL = re.compile(r"\b(" + "|".join(QUERY_TYPES) + r")\s*\(")
HANDLER_PROPERTY = re.compile(r"\.(initialResultsHandler|statisticsUpdateHandler|updateHandler)\s*=\s*\{")
HANDLER_LABEL = re.compile(r"\b(?:resultsHandler|updateHandler|dataHandler|completion|completionHandler)\s*:\s*$")
HANDLER_BY_NAME = re.compile(r"\b(?:resultsHandler|updateHandler|dataHandler)\s*:")
BOUNDED = re.compile(r"\brunBoundedQuery\s*(?:<[^>]*>)?\s*\(")
EMPTY_FALLBACK = re.compile(r"\s*\?\?\s*(?:0(?:\.0+)?|\[\s*\]|\[\s*:\s*\]|false|\"\"|\.zero)(?![\w.])")


def blank_comments_and_strings(text):
    """Comments and the inside of string literals become spaces, so a brace
    or a word in them is not code. Offsets and line numbers are kept."""
    out = list(text)
    i, n = 0, len(text)
    while i < n:
        if text.startswith("//", i):
            j = text.find("\n", i)
            j = n if j < 0 else j
            for k in range(i, j):
                out[k] = " "
            i = j
        elif text.startswith("/*", i):
            j = text.find("*/", i + 2)
            j = n if j < 0 else j + 2
            for k in range(i, j):
                if out[k] != "\n":
                    out[k] = " "
            i = j
        elif text[i] == '"':
            j = i + 1
            while j < n and text[j] not in '"\n':
                j += 2 if text[j] == "\\" else 1
            for k in range(i + 1, min(j, n)):
                out[k] = " "
            i = j + 1
        else:
            i += 1
    return "".join(out)


def matching(text, open_index, opener, closer):
    depth = 0
    for index in range(open_index, len(text)):
        if text[index] == opener:
            depth += 1
        elif text[index] == closer:
            depth -= 1
            if depth == 0:
                return index
    return None


def closure_params(text, brace):
    """The closure at `brace`: its parameter names and its body's span."""
    end = matching(text, brace, "{", "}")
    if end is None:
        return None
    header = re.match(r"\s*(?:@\w+\s*)*(\[[^\]]*\]\s*)?(.*?)\bin\b", text[brace + 1:end], re.S)
    if not header:
        return ([], brace + 1, end)
    params = header.group(2).strip().strip("()")
    names = [p.split(":")[0].strip() for p in params.split(",") if p.strip()]
    return (names, brace + 1 + header.end(), end)


def check_handler(text, brace, label, where, out):
    parsed = closure_params(text, brace)
    if parsed is None:
        out.append(f"{where}: {label} handler is never closed")
        return
    names, body_start, body_end = parsed
    if not names:
        out.append(f"{where}: {label} handler takes no error parameter")
    elif names[-1] == "_":
        out.append(f"{where}: {label} handler drops its error (`_`)")
    elif not re.search(r"\b" + re.escape(names[-1]) + r"\b(?!\s*:)", text[body_start:body_end]):
        out.append(f"{where}: {label} handler names its error `{names[-1]}` but never reads it")


def check_query_calls(text, path, out):
    for match in CALL.finditer(text):
        where = f"{path}:{text.count(chr(10), 0, match.start()) + 1}"
        close = matching(text, match.end() - 1, "(", ")")
        if close is None:
            out.append(f"{where}: {match.group(1)} call is never closed")
            continue
        after = text[close + 1:]
        if after.lstrip().startswith("{"):
            check_handler(text, close + 1 + len(after) - len(after.lstrip()), match.group(1), where, out)
            continue
        args = text[match.end():close]
        inline = [i for i, c in enumerate(args) if c == "{" and HANDLER_LABEL.search(args[:i])]
        if inline:
            check_handler(text, match.end() + inline[0], match.group(1), where, out)
        elif HANDLER_BY_NAME.search(args):
            out.append(f"{where}: {match.group(1)} handler is passed by name; write it inline")


def check_handler_properties(text, path, out):
    for match in HANDLER_PROPERTY.finditer(text):
        where = f"{path}:{text.count(chr(10), 0, match.start()) + 1}"
        check_handler(text, match.end() - 1, match.group(1), where, out)


def check_bounded_defaults(text, path, out):
    for match in BOUNDED.finditer(text):
        close = matching(text, match.end() - 1, "(", ")")
        if close is None:
            continue
        end, rest = close, text[close + 1:]
        if rest.lstrip().startswith("{"):
            brace = close + 1 + len(rest) - len(rest.lstrip())
            end = matching(text, brace, "{", "}") or brace
        if EMPTY_FALLBACK.match(text, end + 1):
            out.append(f"{path}:{text.count(chr(10), 0, match.start()) + 1}: runBoundedQuery's timeout (nil) defaulted to an empty answer")


violations = []
scanned = 0
for root in sys.argv[1:]:
    for path in sorted(pathlib.Path(root).rglob("*.swift")):
        text = blank_comments_and_strings(path.read_text(encoding="utf-8", errors="ignore"))
        scanned += 1
        check_query_calls(text, path, violations)
        check_handler_properties(text, path, violations)
        check_bounded_defaults(text, path, violations)

if not violations:
    print(f"check_health_read_errors: clean. {scanned} Swift file(s) scanned; every HealthKit query handler "
          "reads its error and no bounded query defaults its timeout to an empty answer.")
    raise SystemExit(0)

print("check_health_read_errors: Apple Health reads that can turn a failure into an empty answer:\n", file=sys.stderr)
for violation in violations:
    print(f"  {violation}", file=sys.stderr)
print(
    "\n  A failed or timed-out read is not \"none\". Classify the error with"
    "\n  TrainingHealthQueries.answersAsNone(error) in a static `…(_:unlessFailed:)`"
    "\n  that returns nil (or throws) for an unanswered read, and let the caller"
    "\n  keep what it has. Do not default runBoundedQuery's nil to 0, [] or false.",
    file=sys.stderr,
)
raise SystemExit(1)
PY
