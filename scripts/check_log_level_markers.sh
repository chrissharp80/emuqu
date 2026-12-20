#!/usr/bin/env bash
#
# A log line's severity is its `level:`, never words in its text.
#
# Why this exists. The debug logger decides what "Recent Problems" lists, and
# what wakes the Diagnostics badge, from `level` alone. A `debugLog` call that
# puts its severity in the text instead ("❌", "⚠️", "ERROR", "WARNING", "✅",
# "disconnected") and leaves `level:` at its `.info` default is a problem the
# user is never shown. Every call whose text carries one of those markers must
# say its level. The scan follows each call to its closing bracket, so a call
# split across lines is read whole.
set -uo pipefail
cd "$(dirname "$0")/.."

source "$(dirname "$0")/lib/preflight.sh"

roots=("Emuqu" "EmuquWatch Watch App")
for root in "${roots[@]}"; do
    if [[ ! -d "$root" ]]; then
        echo "check_log_level_markers: missing input $root" >&2
        exit 2
    fi
done

hits="$(python3 - "${roots[@]}" <<'PY'
import os
import re
import sys

MARKERS = ("❌", "⚠️", "ERROR", "WARNING", "✅", "disconnected")
CALL = re.compile(r'(?<![\w.])debugLog\(')


def arguments(src, start):
    """The text between `debugLog(` at `start` and its closing bracket,
    stepping over string literals and their interpolations."""
    depth, in_string, escaped, interpolations, j = 1, False, False, [], start
    while j < len(src) and depth:
        c = src[j]
        if in_string:
            if escaped:
                escaped = False
            elif c == '\\' and src[j + 1:j + 2] == '(':
                interpolations.append(depth)
                depth += 1
                in_string = False
                j += 2
                continue
            elif c == '\\':
                escaped = True
            elif c == '"':
                in_string = False
        elif c == '"':
            in_string = True
        elif c == '(':
            depth += 1
        elif c == ')':
            depth -= 1
            if interpolations and interpolations[-1] == depth:
                interpolations.pop()
                in_string = True
        j += 1
    return src[start:j - 1]


for root in sys.argv[1:]:
    for directory, _, files in os.walk(root):
        for name in sorted(files):
            if not name.endswith('.swift'):
                continue
            path = os.path.join(directory, name)
            src = open(path, encoding='utf-8').read()
            for match in CALL.finditer(src):
                args = arguments(src, match.end())
                if 'level:' in args:
                    continue
                found = [m for m in MARKERS if m in args]
                if found:
                    line = src.count('\n', 0, match.start()) + 1
                    print(f"{path}:{line}: {' '.join(found)}")
PY
)"
if [[ -n "$hits" ]]; then
    echo "check_log_level_markers: debugLog calls that put their severity in the text and leave level at .info:" >&2
    echo "$hits" >&2
    echo >&2
    echo "Give each an explicit level: (.error, .warning or .info). The logger reads only the level." >&2
    exit 1
fi
echo "check_log_level_markers: clean."
