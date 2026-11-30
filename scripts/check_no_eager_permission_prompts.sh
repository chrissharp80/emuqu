#!/usr/bin/env bash
#
# CI guard: nothing that triggers an iOS permission prompt may be constructed
# eagerly.
#
# `CBCentralManager` and `CBPeripheralManager` show the Bluetooth prompt when
# they are CONSTRUCTED, not when they are first used. A stored property that
# builds one, or an `init()` that does, therefore prompts every user the moment
# the owning object exists — including users who never turned the feature on.
#
# Why this exists. Eager construction is easy to introduce and expensive when
# it ships: a surprise Bluetooth prompt is an App Review question and a trust
# cost, and it is invisible in a simulator run.
#
# `lazy var` is fine — that is construction on first access, which is the fix,
# not the defect. Creation inside a function body is fine for the same reason.
# But a `lazy` (or computed) property that `init()` reads unconditionally is
# built in `init()` all the same: `_ = central` at the top of an init made the
# foot-pod manager prompt at launch, during onboarding, for users with no
# sensor. So the gate also flags any unconditional read of such a property in
# an init body. A read behind a condition (the Watch connector touches its
# central only when a strap is already paired, so permission was already
# given) is left alone.
#
# Constructions it recognises: `CBCentralManager(...)`,
# `let x: CBCentralManager = .init(...)`, and the Polar SDK's
# `PolarBleApiDefaultImpl.polarImplementation(...)`, which builds a
# `CBCentralManager` inside.
#
# A method that builds one (or reads such a property) is followed too: an init
# that calls `setUpBluetooth()` unconditionally, where that method builds the
# central, prompts exactly as if the init had built it. Methods are followed
# within the same file, transitively.
#
# `HKHealthStore()` is deliberately NOT covered: constructing one prompts
# nothing, only `requestAuthorization` does.
set -euo pipefail

# The roots are relative; from any other directory they hold no files and the
# gate would report clean having read nothing.
cd "$(dirname "$0")/.."

python3 - <<'PY'
import pathlib
import re
import sys

PROMPT_TYPES = r"(?:CBCentralManager|CBPeripheralManager)"
# Expressions that CONSTRUCT something whose initialiser shows a system
# permission prompt.
PROMPTING = re.compile(
    rf"\b{PROMPT_TYPES}\s*(?:\.\s*init\s*)?\("
    rf"|:\s*{PROMPT_TYPES}\s*[!?]?\s*=\s*\.init\s*\("
    r"|\bPolarBleApiDefaultImpl\s*\.\s*polarImplementation\s*\("
)
# A member property that builds one when first read: `lazy var x = CBCentralManager(`,
# `lazy var x: CBCentralManager = .init(`, or a computed `var x: CBCentralManager {`.
# An optional (`CBPeripheralManager?`) is storage, not a builder, so it is skipped.
BUILDER_PROPERTY = re.compile(
    rf"\bvar\s+(\w+)\s*(?::\s*{PROMPT_TYPES}\b(?!\s*[?!])|=\s*{PROMPT_TYPES}\s*\()"
)
INIT_HEADER = re.compile(
    r"\s*(?:@\w+(?:\([^)]*\))?\s+)*"
    r"(?:(?:public|internal|private|fileprivate|required|convenience|override|nonisolated)(?:\(\w+\))?\s+)*init[?!]?\s*[(<]"
)
# A line that opens a type body: its first `{` holds members.
TYPE_HEADER = re.compile(r"(?:^|\s)(?:class|struct|enum|actor|extension)\s+[A-Za-z_]")
STORED = re.compile(
    r"\s*(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:public|internal|private|fileprivate|static|final|nonisolated)(?:\(\w+\))?\s+)*(?:let|var)\s+\w+"
)

ROOTS = ["Emuqu/Sources", "EmuquWatch Watch App", "Emuqu/EmuquApp.swift"]


def code_lines(file):
    return [raw.split("//")[0] for raw in file.read_text(encoding="utf-8", errors="ignore").split("\n")]


def builder_properties(lines):
    """Names of member properties that construct a prompting type on first read."""
    names, depth = set(), 0
    for line in lines:
        if depth <= 1:
            match = BUILDER_PROPERTY.search(line)
            if match:
                names.add(match.group(1))
        depth += line.count("{") - line.count("}")
    return names


FUNC_HEADER = re.compile(r"\s*(?:@\w+\s+)*(?:(?:public|internal|private|fileprivate|static|final|nonisolated|override|mutating|class)(?:\(\w+\))?\s+)*func\s+(\w+)")


def function_bodies(lines):
    """name -> the lines of each method body in the file (all overloads together)."""
    bodies, current, start_depth, depth = {}, None, 0, 0
    for line in lines:
        header = FUNC_HEADER.match(line)
        opened = depth
        depth += line.count("{") - line.count("}")
        if current is None and header and "{" in line:
            current, start_depth = header.group(1), opened
            bodies.setdefault(current, []).append(line.split("{", 1)[1])
            if depth <= start_depth:
                current = None
            continue
        if current is not None:
            bodies[current].append(line)
            if depth <= start_depth:
                current = None
    return bodies


def builder_functions(lines, properties):
    """Methods that build a prompting type when called: they construct one,
    read a builder property, or call another such method."""
    bodies = function_bodies(lines)
    found = {name for name, body in bodies.items()
             if any(PROMPTING.search(l) for l in body)
             or unconditional_init_touch("\n".join(body), properties, strip_braces=False)}
    changed = True
    while changed:
        changed = False
        for name, body in bodies.items():
            if name not in found and called(("\n".join(body)), found):
                found.add(name)
                changed = True
    return found


def called(text, functions):
    """The first of `functions` that `text` calls (`name(`, `self.name(`, or
    through a type: `Self.name(`, `Owner.name(`), if any."""
    for name in sorted(functions):
        if re.search(rf"(?<![\w.])(?:(?:self|Self|[A-Z]\w*)\s*\.\s*)?{name}\s*\(", text):
            return name
    return None


def stored_calls(text, functions):
    """The first of `functions` a property initialiser calls, bare or through
    a type (`makeCentral()`, `Self.makeCentral()`, `Owner.makeCentral()`)."""
    for name in sorted(functions):
        if re.search(rf"(?<![\w])(?:\w+\s*\.\s*)?{name}\s*\(", text):
            return name
    return None


def unconditional_init_touch(text, names, strip_braces=True):
    """The builder property this init-body text reads, if any (`_ = central`, `central.state`).

    Braced parts are dropped first: in `if paired { _ = central }` the read
    sits behind the condition.
    """
    while strip_braces and re.search(r"\{[^{}]*\}", text):
        text = re.sub(r"\{[^{}]*\}", "", text)
    for name in names:
        if re.search(rf"(?<![\w.])(?:self\s*\.\s*)?{name}\b(?!\s*:)", text):
            return name
    return None


def scan(file, problems):
    lines = code_lines(file)
    builders = builder_properties(lines)
    builder_methods = builder_functions(lines, builders)
    in_init, init_depth, depth = False, 0, 0
    # One entry per open brace: "type" (a type body, whose direct lines are
    # members), "propinit" (the closure that initialises a stored property,
    # run when the owner is built), or "other".
    stack = []
    # A declaration wrapped after its `=` continues on the next line.
    continued = False
    for n, line in enumerate(lines, 1):
        header = bool(INIT_HEADER.match(line))
        if header:
            in_init, init_depth = True, depth
        opened = depth
        member = not stack or stack[-1] == "type"
        in_propinit = "propinit" in stack
        stored_line = continued or (member and STORED.match(line) and " lazy " not in f" {line} ")
        continued = bool(stored_line) and line.split("//", 1)[0].rstrip().endswith("=")
        first = "type" if TYPE_HEADER.search(line) and not re.search(r"\bclass\s+(?:func|var|let)\b", line) \
            else "propinit" if stored_line and re.search(r"=\s*\{", line) else "other"
        for char in line:
            if char == "{":
                stack.append(first)
                first = "other"
            elif char == "}" and stack:
                stack.pop()
        depth = len(stack)
        # Code at the init body's own top level runs every time; code nested
        # deeper sits behind a condition or in a closure.
        top_level = line.split("{", 1)[1] if header and "{" in line else (line if opened == init_depth + 1 else "")
        if PROMPTING.search(line):
            # Depth distinguishes a STORED PROPERTY from a local. A member of a
            # type sits at brace depth 1 (0 at file scope); anything inside a
            # function or closure is 2 or more, and a local built there is
            # exactly the lazy construction this gate is asking for.
            if stored_line:
                problems.append((file, n, line.strip(), "built in a stored property"))
            elif in_propinit:
                problems.append((file, n, line.strip(), "built in a stored property's initialiser closure"))
            elif in_init:
                problems.append((file, n, line.strip(), "built inside init()"))
        elif stored_line and stored_calls(line.split("=", 1)[-1], builder_methods):
            problems.append((file, n, line.strip(),
                             f"stored property calls `{stored_calls(line.split('=', 1)[-1], builder_methods)}()`, which builds one"))
        elif in_init and top_level:
            touched = unconditional_init_touch(top_level, builders)
            calls = called(re.sub(r"\{[^{}]*\}", "", top_level), builder_methods)
            if touched:
                problems.append((file, n, line.strip(), f"init() reads `{touched}`, which builds one"))
            elif calls:
                problems.append((file, n, line.strip(), f"init() calls `{calls}()`, which builds one"))
        if in_init and depth <= init_depth and (opened != init_depth or (header and "{" in line)):
            in_init = False


problems = []
scanned = 0
for root in ROOTS:
    path = pathlib.Path(root)
    if not path.exists():
        print(f"check_no_eager_permission_prompts: scan root missing: {root}", file=sys.stderr)
        raise SystemExit(2)
    files = [path] if path.is_file() else sorted(path.rglob("*.swift"))
    for file in files:
        scanned += 1
        scan(file, problems)

if problems:
    print(f"check_no_eager_permission_prompts: {len(problems)} eager construction(s).\n", file=sys.stderr)
    for file, n, code, why in problems:
        print(f"  {file}:{n}  ({why})", file=sys.stderr)
        print(f"      {code[:96]}", file=sys.stderr)
    print(
        "\n  These types prompt the user when CONSTRUCTED. Building one eagerly shows"
        "\n  the Bluetooth prompt to people who never enabled the feature."
        "\n  Make it `lazy` or computed, build it inside the method that starts the"
        "\n  feature, and do not read it from init() except behind a condition that"
        "\n  proves permission was already given.",
        file=sys.stderr,
    )
    raise SystemExit(1)

print(f"check_no_eager_permission_prompts: clean. {scanned} file(s); no stored property or init() builds a CBCentralManager or CBPeripheralManager in a shape this scan recognises.")
PY
