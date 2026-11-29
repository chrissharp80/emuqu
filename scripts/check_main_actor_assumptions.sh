#!/usr/bin/env bash
#
# `MainActor.assumeIsolated` is counted, and the fact catalog has none.
#
# ## Why this exists
#
# `MainActor.assumeIsolated { … }` tells the compiler "this runs on the main
# actor" without the compiler checking it. Called from any other thread it
# traps at runtime. Behind a synchronous `@Sendable` interface that is a crash
# a caller compiles cleanly into, and one of that class already reached users.
#
# The assistant's fact catalog was the largest home of them: resolver closures
# typed nonisolated, each body wrapping its main-actor reads. The catalog is
# now main-actor isolated end to end (`FactNamespaceResolver`, the closure
# types in `FactCatalog.swift`, `FactResolverRegistry`), so the compiler checks
# every call and a caller off the main actor does not build. A new
# `assumeIsolated` there would reopen the hole, so `Emuqu/Sources/Assistant/Facts`
# is held at zero.
#
# Elsewhere the remaining uses sit on framework callbacks the system delivers
# on the main queue. They are held to a budget that only falls
# (`.ci/assume_isolated_budget.txt`): a count above it fails, and so does one
# below it, so a change that removes one lowers the file in the same commit.
#
# Comments are not counted.
#
# Exit 0 clean, 1 on violation, 2 on config error.
set -uo pipefail
cd "$(dirname "$0")/.."

BUDGET_FILE="${ASSUME_ISOLATED_BUDGET_FILE:-.ci/assume_isolated_budget.txt}"
if (( $# == 0 )); then
    SOURCE_ROOTS=("Emuqu" "EmuquWatch Watch App")
else
    SOURCE_ROOTS=("$@")
fi

if [[ ! -r "$BUDGET_FILE" ]]; then
    echo "check_main_actor_assumptions: budget file not found: $BUDGET_FILE" >&2
    exit 2
fi
budget="$(tr -d '[:space:]' < "$BUDGET_FILE")"
if [[ ! "$budget" =~ ^(0|[1-9][0-9]*)$ ]]; then
    echo "check_main_actor_assumptions: budget is not a whole number: $BUDGET_FILE" >&2
    exit 2
fi

python3 - "$budget" "$BUDGET_FILE" "${SOURCE_ROOTS[@]}" <<'PY'
import pathlib
import re
import sys

budget, budget_file, roots = int(sys.argv[1]), sys.argv[2], sys.argv[3:]
BLOCK = re.compile(r"/\*.*?\*/", re.DOTALL)
LINE = re.compile(r"//[^\n]*")
USE = re.compile(r"\bMainActor\s*\.\s*assumeIsolated\b")
FACTS = "Emuqu/Sources/Assistant/Facts/"

files = [p for root in roots for p in pathlib.Path(root).rglob("*.swift")]
if not files:
    print(f"check_main_actor_assumptions: no Swift sources found under: {roots}", file=sys.stderr)
    sys.exit(2)

count, in_facts = 0, []
for path in files:
    code = path.read_text(encoding="utf-8", errors="ignore")
    code = BLOCK.sub(lambda m: re.sub(r"[^\n]", " ", m.group(0)), code)
    code = LINE.sub(lambda m: " " * len(m.group(0)), code)
    for match in USE.finditer(code):
        count += 1
        if path.as_posix().startswith(FACTS):
            in_facts.append(f"{path}:{code.count(chr(10), 0, match.start()) + 1}")

failed = False
if in_facts:
    failed = True
    print("check_main_actor_assumptions: the fact catalog is main-actor isolated; use the isolation, not assumeIsolated:")
    for site in in_facts:
        print(f"  {site}")
if count > budget:
    failed = True
    print(f"check_main_actor_assumptions: {count} uses of MainActor.assumeIsolated against a budget of {budget}. "
          "Make the caller main-actor isolated so the compiler checks it.")
elif count < budget:
    failed = True
    print(f"check_main_actor_assumptions: {count} uses against a budget of {budget}; lower {budget_file} to {count} in this change.")
if failed:
    sys.exit(1)
print(f"check_main_actor_assumptions: clean. {count} use(s) of MainActor.assumeIsolated, budget {budget}; none in the fact catalog.")
PY
