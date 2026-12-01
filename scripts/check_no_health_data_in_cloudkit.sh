#!/usr/bin/env bash
#
# A source scan of the CloudKit write paths for the shapes that put a health
# reading into a CKRecord field, and for the sealing of every payload writer.
#
# ## Why
#
# App Review Guideline 5.1.3(ii): apps "may not store personal health
# information in iCloud." The text carries no HealthKit-origin qualification.
#
# A sync path that assumes one uploads `recoveryScore` and `meanRMSSD` as
# plaintext CKRecord fields plus a compressed, unencrypted session payload
# containing RR intervals, with nothing reading those two fields back: health
# data published to iCloud for no functional gain. Compression is not
# confidentiality.
#
# What it matches, and nothing more:
#
#   1. A CKRecord field write (subscript, `encryptedValues` subscript,
#      `setValue`/`setObject(_:forKey:)`) whose key, or whose right-hand side,
#      or a local that right-hand side names, contains a word on the health
#      list below; and any `setValuesForKeys` on a record.
#   2. Each named payload writer calls `CloudPayloadCodec.sealForUpload` and
#      returns what it sealed; the seal throws when the key is missing; each
#      named reader decodes the envelope before it decompresses.
#   3. Every CKRecord field assigned bytes (an encoder's or a compressor's
#      output, a `Data` value, a CKAsset) and every `CKAsset(fileURL:)` in the
#      scanned sources is built from `CloudPayloadCodec.sealForUpload`'s
#      result: in the same function, through a function whose every return is
#      sealed, or through a parameter every caller passes sealed bytes.
#
# It is lexical. A health value reached through a name with no health word in
# it, across a function call, or more than two local hops away is out of its
# reach. Bytes the seal check cannot see as bytes (an untyped name holding
# them that no encoder, local or parameter type gives away) are out of its
# reach too. What decides which session fields are uploaded at all is
# `CloudSessionPayload.uploadable` (Emuqu/Sources/Storage), held by its unit
# tests and by CloudUploadRecordTests, which reads the keys and asset bytes of
# the real records.

set -uo pipefail
cd "$(dirname "$0")/.."

# Words that mark a field as health data. A key is split into its camelCase and
# snake_case words, and it is a health field when any word is on this list, so
# `avgHR`, `hrvScore` and `resting_heart_rate_bpm` are caught as well as the
# exact names, not only a fixed set of spellings.
HEALTH_WORDS='hr|hrv|rmssd|sdnn|pnn50|heart|pulse|bpm|spo2|oxygen|respiratory|respiration|sleep|recovery|readiness|score|vo2|resting|temperature|alpha1|strain|stress|calories|rr|ibi|beat|beats|interval|intervals|dfa|hrr|ecg|weight|mass|bmi|glucose|blood|pressure|cadence|power|energy|steps|workout|route|location|latitude|longitude|altitude|elevation|distance|pace|speed'
bad=0

# function_body <name> <file>: prints `func <name>` through the closing brace at
# the indentation the declaration has, whatever that is. Exits 3 when the
# function is not found or never closes, so a range cannot run on to the end of
# the file and find the call it looks for in some other function.
function_body() {
    awk -v fn="$1" '
        !inside && $0 ~ ("func " fn "[^A-Za-z0-9_]") {
            match($0, /^[ \t]*/); indent = substr($0, 1, RLENGTH); inside = 1; print; next
        }
        inside { print; if ($0 ~ ("^" indent "}[ \t]*$")) { closed = 1; exit } }
        END { if (!closed) exit 3 }
    ' "$2"
}

# Fail closed: the gate is meaningless if the files it inspects are not
# there, and it must not depend on process substitution (/dev/fd), which
# some sandboxes lack; a failed substitution reads as "no hits".
if ! ls Emuqu/Sources/Storage/CloudKit*.swift >/dev/null 2>&1; then
    echo "check_no_health_data_in_cloudkit: no CloudKit sources found under Emuqu/Sources/Storage." >&2
    exit 2
fi

# Field writes. Every Swift file in the app and watch targets that imports
# CloudKit, names `CKRecord` or writes `encryptedValues` is read, not only
# `Storage/CloudKit*.swift`: the health scrub, the trash restore and the
# settings sync all touch records from elsewhere, and a record reached by type
# inference need not be spelled out in the file that writes it. A key
# is recognised as a string literal (`record["rmssd"] = ...`), through a
# string constant declared in the scanned files (`record[payloadField] = ...`
# where `payloadField = "settingsJSON"`), or through `setValue(_:forKey:)` /
# `setObject(_:forKey:)`. The record is any variable named `*record` or
# `*Record`, any name a file binds to one (`let ck = record`, `ck: CKRecord`,
# `= CKRecord(`, `= try await db.record(for:)`), a closure's `$0`, written
# directly or through `?` or `!`, and its `encryptedValues`, which are still
# stored in iCloud.
# `setValuesForKeys` hides its keys from a line scan, so it is refused outright
# on a record: write the fields one by one. The right-hand side of each write
# is read as well as the key (see "The value side" below).
#
#   * No field write may name a health word in its key or its value.
#   * The settings record's plaintext fields — `settingsJSON` held birthday,
#     sex, weight, heart-rate thresholds and baselines, and `deviceName` often
#     the owner's name — may only ever be cleared (`= nil`). Records from older
#     builds still carry them, which is why the names cannot simply disappear
#     from the source.
hits="$(python3 - "$HEALTH_WORDS" Emuqu "EmuquWatch Watch App" <<'PY'
import pathlib
import re
import sys

health_words = set(sys.argv[1].split("|"))
WORD = re.compile(r"[A-Z]+(?![a-z])|[A-Z]?[a-z0-9]+")


def is_health(key):
    return any(word.lower() in health_words for word in WORD.findall(key))


legacy = re.compile(r"^(?:settingsJSON|deviceName)$")
RECORD_FILE = re.compile(r"CKRecord|^import CloudKit\b|\.encryptedValues\b", re.M)
files = [p for root in sys.argv[2:] for p in sorted(pathlib.Path(root).rglob("*.swift"))
         if RECORD_FILE.search(p.read_text(encoding="utf-8", errors="ignore"))]
if not files:
    sys.stderr.write("check_no_health_data_in_cloudkit: no Swift file touches CloudKit records.\n")
    sys.exit(2)

CONSTANT = re.compile(r"\blet\s+(\w+)\s*(?::\s*String\s*)?=\s*\"([^\"]+)\"")
SUBSCRIPT = re.compile(r"(?<![\w$])(\$\d+|\w+)[?!]?(?:\.encryptedValues[?!]?)?\s*\[\s*(?:\"([^\"]+)\"|([A-Za-z_][\w.]*))\s*\]\s*=(?!=)\s*(.*)$")
ALIAS = re.compile(r"\b(?:let|var)\s+(\w+)\s*(?::\s*CKRecord\b[^=]*)?=\s*(?:\w*[rR]ecord\b|CKRecord\s*\()"
                   r"|\b(?:let|var)\s+(\w+)\s*=\s*(?:try[?!]?\s+)?(?:await\s+)?[\w.]*\.record\s*\(\s*for:"
                   r"|\b(\w+)\s*:\s*CKRecord\b(?!\s*\.)"
                   r"|\b(?:let|var)\s+(\w+)\s*=\s*\w*[rR]ecords\b|\bfor\s+(\w+)\s+in\s+\w*[rR]ecords\b")
BULK = re.compile(r"\.setValuesForKeys\s*\(")
SETTER = re.compile(r"\.set(?:Value|Object)\s*\((.*),\s*forKey:\s*(?:\"([^\"]+)\"|([A-Za-z_][\w.]*))\s*\)")

texts = {p: p.read_text(encoding="utf-8", errors="ignore") for p in files}
# A constant name may be declared in more than one file with different
# values, so a name resolves to every value it is given anywhere. A bare name
# resolves among the record files' constants. A qualified one (`Keys.score`)
# names its type, and key types often live in a file that never names
# CKRecord, so it resolves among every Swift file's, where a
# `case name = "value"` counts too.
CASE_VALUE = re.compile(r"\bcase\s+(\w+)\s*=\s*\"([^\"]+)\"")


def collect(sources, pattern_sets):
    found = {}
    for text in sources:
        for pattern in pattern_sets:
            for name, value in pattern.findall(text):
                found.setdefault(name, set()).add(value)
    return found


constants = collect(texts.values(), (CONSTANT,))
all_texts = [q.read_text(encoding="utf-8", errors="ignore") for root in sys.argv[2:] for q in pathlib.Path(root).rglob("*.swift")]
qualified_constants = collect(all_texts, (CONSTANT, CASE_VALUE))


def keys_of(literal, name):
    """Every key a subscript or setter can write. A name that resolves to no
    constant is still checked by its own name, so an unresolved key is never
    skipped: `Field.meanRMSSD.rawValue` is the key `meanRMSSD` unless the case
    gives another raw value."""
    if literal:
        return {literal}
    parts = (name or "").split(".")
    if len(parts) > 1 and parts[-1] == "rawValue":
        parts = parts[:-1]
    table = qualified_constants if len(parts) > 1 else constants
    return table.get(parts[-1], set()) | {parts[-1]}


def is_record(name, aliases):
    return name.lower().endswith("record") or name in aliases or name.startswith("$")


# The value side. A key the gate reads as innocuous (`record["m1"]`) can still
# carry a health reading, so the right-hand side of every field write is read
# too: its identifiers are split into words the same way a key is, and a value
# that names a health word (`session.rmssd`, `s.meanHR as CKRecordValue`,
# `"\(rmssd)"`) is reported whatever the key says. String-literal text is not
# code and is dropped; what is interpolated into it is kept. Type names
# (capitalised) and the `timeInterval…` members of Date are not read.
STRING_LITERAL = re.compile(r'"(?:[^"\\]|\\.)*"')
INTERPOLATION = re.compile(r"\\\(([^)]*)\)")
IDENT = re.compile(r"(?<![\w$])([a-z_]\w*)")
NOT_A_READING = {"timeIntervalSince1970", "timeIntervalSinceReferenceDate", "timeIntervalSinceNow"}
LOCAL_DECL = r"\b(?:let|var)\s+{name}\b\s*(?::[^=\n]*)?=(?!=)\s*(.*)$"


def value_code(value):
    return STRING_LITERAL.sub(lambda m: " ".join(INTERPOLATION.findall(m.group(0))) or " ", value)


def health_reads(value):
    return [i for i in IDENT.findall(value_code(value)) if i not in NOT_A_READING and is_health(i)]


def aliased_reads(value, lines, line_index, depth=2):
    """Health words reached through a local the value names: the nearest
    `let`/`var` of it in the 80 lines above the write (`let v = s.rmssd`,
    then `record["m1"] = v`), followed two levels deep."""
    found = []
    for name in sorted(set(IDENT.findall(value_code(value)))):
        decl = re.compile(LOCAL_DECL.format(name=re.escape(name)))
        for k in range(line_index - 1, max(-1, line_index - 81), -1):
            m = decl.search(lines[k].split("//")[0])
            if m is None:
                continue
            if health_reads(m.group(1)):
                found.append(f"{name} = {m.group(1).strip()}")
            elif depth > 1:
                found += aliased_reads(m.group(1), lines, k, depth - 1)
            break
    return found


for path, text in texts.items():
    aliases = {next(g for g in groups if g) for groups in ALIAS.findall(text)}
    lines = text.split("\n")
    for n, line in enumerate(lines, 1):
        code = line.split("//")[0]
        if BULK.search(code):
            print(f"{path}:{n}: {line.strip()}: setValuesForKeys on a record; its keys cannot be checked")
        writes = [(k, m.group(4)) for m in SUBSCRIPT.finditer(code) if is_record(m.group(1), aliases)
                  for k in keys_of(m.group(2), m.group(3))]
        writes += [(k, m.group(1)) for m in SETTER.finditer(code) for k in keys_of(m.group(2), m.group(3))]
        for key, value in writes:
            # Clearing a field writes nothing; the bytes of an asset are held to
            # the sealing checks on its writer below.
            if value.strip() == "nil" or value.strip().startswith("CKAsset("):
                continue
            if is_health(key):
                print(f"{path}:{n}: {line.strip()} — CKRecord field whose key names a health word is written")
            elif legacy.match(key):
                print(f"{path}:{n}: {line.strip()} — legacy plaintext settings field written with a value")
            elif health_reads(value):
                print(f"{path}:{n}: {line.strip()} — CKRecord field written from a value that names a health word ({', '.join(health_reads(value))})")
            else:
                via = aliased_reads(value, lines, n - 1)
                if via:
                    print(f"{path}:{n}: {line.strip()} — CKRecord field written from a local that names a health word ({'; '.join(via)})")
PY
)" || exit 2
if [[ -n "$hits" ]]; then
    while IFS= read -r hit; do
        echo "ERROR: $hit" >&2
        bad=$((bad + 1))
    done <<< "$hits"
fi

# Every function that builds bytes for a CKAsset or the settings record must
# seal them with `CloudPayloadCodec.sealForUpload`: the shared envelope with a
# SYNCHRONIZABLE key, so a replacement device can read the backup. A writer
# that encrypts with the device-only archive key would pass an "it encrypts"
# check and still produce backups no other device can open.
for fn in compressedPayload compressedPoints sealedLocalSettings scrubStoredRecord; do
    file="$(grep -rlnE "func $fn\b" Emuqu/Sources/Storage 2>/dev/null | head -1)"
    # A writer that was renamed or moved is not a writer that passed: say so.
    if [[ -z "$file" ]]; then
        echo "check_no_health_data_in_cloudkit: writer $fn not found under Emuqu/Sources/Storage — re-point this gate at it." >&2
        exit 2
    fi
    if ! body="$(function_body "$fn" "$file")"; then
        echo "check_no_health_data_in_cloudkit: cannot find the end of $fn in $file — re-point this gate at it." >&2
        exit 2
    fi
    if ! grep -qF "CloudPayloadCodec.sealForUpload(" <<<"$body"; then
        echo "ERROR: ${file#Emuqu/Sources/Storage/}: $fn does not seal through CloudPayloadCodec.sealForUpload" >&2
        bad=$((bad + 1))
    fi
    # Sealing and then returning something else uploads the plaintext: the
    # sealed bytes are what a writer hands back, never a bare variable.
    if grep -qE "^[[:space:]]*return[[:space:]]+[A-Za-z_][A-Za-z0-9_]*[[:space:]]*$" <<<"$body" \
        || grep -qE "^[[:space:]]*_[[:space:]]*=[[:space:]]*try[[:space:]]+CloudPayloadCodec\.sealForUpload" <<<"$body"; then
        echo "ERROR: ${file#Emuqu/Sources/Storage/}: $fn seals and then hands back something other than the sealed bytes" >&2
        bad=$((bad + 1))
    fi
done

# What is sealed is the stripped copy. Each writer that uploads something
# Apple Health can fill strips it through its one function first: a session
# through `CloudSessionPayload.uploadable` (sleep, vitals, Watch heart rate,
# VO2max), the settings through `CloudSettingsRecord.uploadable` or
# `.scrubbed` (the Health-filled profile). A writer that drops the call, or
# encodes the session it was given rather than the stripped copy, still
# seals and would pass every check above. The live backup's points carry no
# Health data and are not listed.
for pair in "compressedPayload:CloudSessionPayload.uploadable(" \
            "sealedLocalSettings:CloudSettingsRecord.uploadable(" \
            "scrubStoredRecord:CloudSettingsRecord.scrubbed("; do
    fn="${pair%%:*}"; strip="${pair#*:}"
    file="$(grep -rlnE "func $fn\b" Emuqu/Sources/Storage 2>/dev/null | head -1)"
    if [[ -z "$file" ]] || ! body="$(function_body "$fn" "$file")"; then
        echo "check_no_health_data_in_cloudkit: writer $fn not found under Emuqu/Sources/Storage — re-point this gate at it." >&2
        exit 2
    fi
    if ! grep -qF "$strip" <<<"$body"; then
        echo "ERROR: ${file#Emuqu/Sources/Storage/}: $fn does not strip Apple Health data through $strip...)" >&2
        bad=$((bad + 1))
    fi
done
payload_file="$(grep -rlnE "func compressedPayload\b" Emuqu/Sources/Storage | head -1)"
if grep -qE "encode\([[:space:]]*session[[:space:]]*\)" <<<"$(function_body compressedPayload "$payload_file")"; then
    echo "ERROR: ${payload_file#Emuqu/Sources/Storage/}: compressedPayload encodes the session it was given, not its stripped copy" >&2
    bad=$((bad + 1))
fi
# Every byte payload that reaches a record is sealed. A CKRecord field
# (subscript, `encryptedValues`, `setValue`/`setObject`) assigned bytes, and
# every `CKAsset(fileURL:)`, anywhere in the scanned sources, must be built from
# what `CloudPayloadCodec.sealForUpload` returned, not only in the writers named
# above. A value is bytes when it is built by an encoder or a compressor
# (`encode(`, `JSONEncoder`, `PropertyListEncoder`, `DataCompression.compress`,
# `JSONSerialization.data`, `Data(`), is a CKAsset, is a call to a function
# returning `Data` or `CKAsset`, or is a name holding one (a local, a typed
# local or parameter, a `case let` binding). It is sealed when the expression
# calls `sealForUpload`, or calls a function every `return` of which is sealed
# (`compressedPayload`, `sessionAsset`), or is a local assigned a sealed value,
# a `case let .x(name)` of a `switch` over a function whose every `.x(` is
# sealed, or a parameter every call site in the sources passes a sealed value
# (`CloudSettingsRecord.write(_ sealed:)`, from both its callers). An asset is
# sealed when its own expression is, or when the file it reads is written in
# the same function from a sealed value (`sealed.write(to: tempURL)`). An
# encoded or compressed payload that reaches a record or an asset without the
# seal is reported; a scan that finds no byte field or no asset is a config
# error, not a pass.
seal_hits="$(python3 - Emuqu/Sources "EmuquWatch Watch App" <<'PY'
import pathlib
import re
import sys

SEAL = "CloudPayloadCodec.sealForUpload("
ENCODED = re.compile(r"\bencode\s*\(|\bJSONEncoder\b|\bPropertyListEncoder\b|\bDataCompression\.compress\b"
                     r"|\bJSONSerialization\.data\b|\bNSKeyedArchiver\b|\.data\s*\(\s*using:|\bData\s*\(")
PAYLOAD_TYPE = re.compile(r"^\s*(?:Data|NSData|CKAsset|\[UInt8\])\??\s*$")


def mask(text):
    """`text` with comments and string-literal text blanked (newlines kept),
    the code inside an interpolation kept, so braces and calls are read from
    code only."""
    out, i, n = list(text), 0, len(text)
    mode = "code"
    depth = 0
    interp = []  # paren depths at which an interpolation closes back into a string
    while i < n:
        c = text[i]
        if mode == "code":
            if text.startswith("//", i):
                j = text.find("\n", i)
                j = n if j < 0 else j
                for k in range(i, j):
                    out[k] = " "
                i = j
                continue
            if text.startswith("/*", i):
                j = text.find("*/", i + 2)
                j = n if j < 0 else j + 2
                for k in range(i, j):
                    if out[k] != "\n":
                        out[k] = " "
                i = j
                continue
            if text.startswith('"""', i):
                mode = "multi"
                i += 3
                continue
            if c == '"':
                mode = "string"
                i += 1
                continue
            if c == "(":
                depth += 1
            elif c == ")":
                depth -= 1
                if interp and depth == interp[-1][0]:
                    mode = interp.pop()[1]
                    out[i] = " "
            i += 1
            continue
        # inside a string literal
        if c == "\\" and text.startswith("(", i + 1):
            interp.append((depth, mode))
            depth += 1
            out[i] = out[i + 1] = " "
            mode = "code"
            i += 2
            continue
        if c == "\\":
            out[i] = " "
            if i + 1 < n and text[i + 1] != "\n":
                out[i + 1] = " "
            i += 2
            continue
        if mode == "multi" and text.startswith('"""', i):
            mode = "code"
            i += 3
            continue
        if mode == "string" and c in '"\n':
            mode = "code"
            i += 1
            continue
        if c != "\n":
            out[i] = " "
        i += 1
    return "".join(out)


PAIRS = {}


def pairs(masked):
    """Every bracket's partner, found in one pass."""
    if id(masked) not in PAIRS:
        found, stack = {}, []
        for j, c in enumerate(masked):
            if c in "({[":
                stack.append(j)
            elif c in ")}]" and stack:
                found[stack.pop()] = j
        PAIRS[id(masked)] = (masked, found)
    return PAIRS[id(masked)][1]


def match_close(masked, i, open_c, close_c):
    if len(masked) > 4000:
        return pairs(masked).get(i, -1)
    depth = 0
    for j in range(i, len(masked)):
        if masked[j] == open_c:
            depth += 1
        elif masked[j] == close_c:
            depth -= 1
            if depth == 0:
                return j
    return -1


def split_args(s):
    parts, depth, cur = [], 0, []
    for c in s:
        if c in "([{<":
            depth += 1
        elif c in ")]}>":
            depth -= 1
        if c == "," and depth == 0:
            parts.append("".join(cur))
            cur = []
        else:
            cur.append(c)
    if "".join(cur).strip():
        parts.append("".join(cur))
    return parts


class Func:
    def __init__(self, path, text, masked, name, params, returns, start, end):
        self.path, self.text, self.masked = path, text, masked
        self.name, self.params, self.returns = name, params, returns
        self.start, self.end = start, end  # body braces, inclusive

    @property
    def body(self):
        return self.masked[self.start + 1:self.end]


FUNC = re.compile(r"\bfunc\s+(\w+)\s*(?:<[^>{]*>)?\s*\(")
PARAM = re.compile(r"^\s*(?:@\w+\s+)*(\w+)(?:\s+(\w+))?\s*:\s*(.*?)\s*(?:=.*)?$", re.S)


def functions(path, text, masked):
    found = []
    for m in FUNC.finditer(masked):
        open_paren = m.end() - 1
        close_paren = match_close(masked, open_paren, "(", ")")
        if close_paren < 0:
            continue
        brace = masked.find("{", close_paren)
        if brace < 0:
            continue
        sig_tail = masked[close_paren + 1:brace]
        if "\n\n" in sig_tail or ";" in sig_tail or "}" in sig_tail:
            continue  # a protocol requirement, no body
        end = match_close(masked, brace, "{", "}")
        if end < 0:
            continue
        params = []
        for raw in split_args(masked[open_paren + 1:close_paren]):
            pm = PARAM.match(raw)
            if not pm:
                continue
            label, internal = pm.group(1), pm.group(2) or pm.group(1)
            params.append((label, internal, pm.group(3).strip(), "=" in raw))
        rm = re.search(r"->\s*(.+?)\s*(?:where\b.*)?$", sig_tail.strip(), re.S)
        found.append(Func(path, text, masked, m.group(1), params, rm.group(1).strip() if rm else "", brace, end))
    return found


roots = sys.argv[1:]
files = {p: p.read_text(encoding="utf-8", errors="ignore") for root in roots for p in sorted(pathlib.Path(root).rglob("*.swift"))}
masks = {p: mask(t) for p, t in files.items()}
funcs = [f for p in files for f in functions(p, files[p], masks[p])]
by_name = {}
for f in funcs:
    by_name.setdefault(f.name, []).append(f)


by_path = {}
for f in funcs:
    by_path.setdefault(f.path, []).append(f)


def enclosing(path, offset):
    best = None
    for f in by_path.get(path, []):
        if f.start < offset < f.end and (best is None or f.start > best.start):
            best = f
    return best


def statements_returned(f):
    """The expressions a function hands back: each `return` statement, or a
    body of one expression."""
    body = f.body
    rets = [body[m.end():].split("\n")[0] for m in re.finditer(r"\breturn\b", body)]
    if rets:
        return rets
    stripped = body.strip()
    return [stripped] if stripped else []


memo = {}


def is_sealer(name, seen):
    """A function every `return` of which hands back sealed bytes."""
    if name in memo:
        return memo[name]
    if name in seen:
        return False
    candidates = [f for f in by_name.get(name, []) if PAYLOAD_TYPE.match(f.returns)]
    if not candidates:
        return False
    seen = seen | {name}
    result = all(
        (rets := statements_returned(f)) and all(sealed(r, f, f.start + 1 + f.body.find(r), seen) for r in rets)
        for f in candidates
    )
    memo[name] = result
    return result


CALL = re.compile(r"(?<![\w$])(\w+)\s*\(")
IDENT_ONLY = re.compile(r"^\s*(?:try[!?]?\s+)?(?:await\s+)?(\w+)\s*(?:as\s+CKRecordValue)?\s*$")


def local_value(f, name, before):
    """What the nearest `let`/`var` of `name` above `before` in `f` was assigned."""
    region = f.masked[f.start:before]
    decl = None
    for d in re.finditer(r"\b(?:let|var)\s+" + re.escape(name) + r"\b\s*(?::[^=\n]*)?=(?!=)", region):
        decl = d
    if decl is None:
        return None
    rest = region[decl.end():]
    return rest.split("\n")[0]


def case_binding(f, name, before):
    """The function whose result `name` was bound from by `case let .x(name)`
    under `switch g()`, and the case's name."""
    region = f.masked[f.start:before]
    m = None
    for m2 in re.finditer(r"\bcase\s+(?:let\s+)?\.(\w+)\(\s*(?:let\s+)?" + re.escape(name) + r"\s*\)", region):
        m = m2
    if m is None:
        return None
    sw = None
    for s in re.finditer(r"\bswitch\s+(?:try\s+)?(?:await\s+)?(?:self\.|Self\.)?(\w+)\s*\(", region[:m.start()]):
        sw = s
    return (sw.group(1), m.group(1)) if sw else None


def callers(target, position):
    """Each argument passed at `position` to a call of `target` in the sources,
    with the function it is passed from."""
    labels = [p[0] for p in target.params]
    required = [not p[3] for p in target.params]
    out = []
    for p, masked in masks.items():
        for m in re.finditer(r"(?<![\w$])" + re.escape(target.name) + r"\s*\(", masked):
            if masked[max(0, m.start() - 5):m.start()].strip().endswith("func"):
                continue
            close = match_close(masked, m.end() - 1, "(", ")")
            args = split_args(masked[m.end():close])
            got = []
            for a in args:
                lm = re.match(r"^\s*(\w+)\s*:(?!:)", a)
                got.append((lm.group(1) if lm else "_", a[lm.end():] if lm else a))
            # The call's labels must be the function's, defaulted ones optional.
            k, ok, mapped = 0, True, {}
            for i, label in enumerate(labels):
                if k < len(got) and got[k][0] == label:
                    mapped[i] = got[k][1]
                    k += 1
                elif required[i]:
                    ok = False
                    break
            if not ok or k != len(got) or position not in mapped:
                continue
            caller = enclosing(p, m.start())
            if caller is None:
                return None
            out.append((mapped[position], caller, m.start()))
    return out


def sealed(expr, f, at, seen=frozenset()):
    """Whether `expr`, read at offset `at` inside `f`, is bytes that went
    through the seal."""
    if SEAL in expr:
        return True
    for c in CALL.findall(expr):
        if c != f.name and is_sealer(c, seen):
            return True
    m = IDENT_ONLY.match(expr)
    if not m or f is None:
        return False
    name = m.group(1)
    key = (f.path, f.start, name)
    if key in seen:
        return False
    seen = seen | {key}
    value = local_value(f, name, at)
    if value is not None:
        return sealed(value, f, at - 1, seen)
    binding = case_binding(f, name, at)
    if binding:
        producer, case = binding
        bodies = [g for g in by_name.get(producer, [])]
        if not bodies:
            return False
        for g in bodies:
            built = [g.body[m2.end():match_close(g.body, m2.end() - 1, "(", ")")] for m2 in re.finditer(r"\." + case + r"\(", g.body)]
            if not built or not all(sealed(b, g, g.start + 1, seen) for b in built):
                return False
        return True
    for i, param in enumerate(f.params):
        if param[1] == name:
            sites = callers(f, i)
            return bool(sites) and all(sealed(a, g, pos, seen) for a, g, pos in sites)
    return False


def payload(expr, f, at, seen=frozenset()):
    """Whether `expr` is bytes or an asset rather than a scalar: built by an
    encoder or a compressor, a CKAsset, a call to a function returning Data or
    CKAsset, or a name holding one."""
    if "CKAsset(" in expr or ENCODED.search(expr):
        return True
    for c in CALL.findall(expr):
        if any(PAYLOAD_TYPE.match(g.returns) for g in by_name.get(c, [])):
            return True
    m = IDENT_ONLY.match(expr)
    if not m or f is None:
        return False
    name = m.group(1)
    if name in seen:
        return False
    seen = seen | {name}
    region = f.masked[f.start:at]
    typed = None
    for d in re.finditer(r"\b(?:let|var)\s+" + re.escape(name) + r"\s*:\s*([\w\[\]?]+)", region):
        typed = d
    if typed and PAYLOAD_TYPE.match(typed.group(1)):
        return True
    value = local_value(f, name, at)
    if value is not None:
        return payload(value, f, at - 1, seen)
    if case_binding(f, name, at):
        return True
    return any(p[1] == name and PAYLOAD_TYPE.match(p[2]) for p in f.params)


RECORD_WRITE = re.compile(r"\b(\w+)(?:\.encryptedValues)?\s*\[[^\]\n]+\]\s*=(?!=)\s*(.*)$")
SETTER = re.compile(r"\b(\w+)\.set(?:Value|Object)\s*\((.*),\s*forKey:")
ASSET = re.compile(r"\bCKAsset\s*\(\s*fileURL:\s*")

measured = {"writes": 0, "assets": 0}
for path, text in files.items():
    if "CKRecord" not in text and "CKAsset" not in text:
        continue
    masked = masks[path]
    aliases = set(re.findall(r"\b(\w+)\s*:\s*CKRecord\b(?!\s*\.)", masked))
    aliases |= set(re.findall(r"\b(?:let|var)\s+(\w+)\s*(?::\s*CKRecord\b[^=]*)?=\s*(?:\w*[rR]ecord\b|CKRecord\s*\()", masked))
    offset = 0
    for n, line in enumerate(masked.split("\n"), 1):
        here = offset
        offset += len(line) + 1
        writes = []
        for m in RECORD_WRITE.finditer(line):
            if m.group(1).lower().endswith("record") or m.group(1) in aliases:
                writes.append(m.group(2))
        for m in SETTER.finditer(line):
            if m.group(1).lower().endswith("record") or m.group(1) in aliases:
                writes.append(m.group(2))
        f = enclosing(path, here)
        for value in writes:
            value = value.strip()
            # An asset built in place is held to the asset check below.
            if value == "nil" or value.startswith("CKAsset(") or not payload(value, f, here):
                continue
            measured["writes"] += 1
            if f is None or not sealed(re.sub(r"\s+as\s+CKRecordValue\s*$", "", value), f, here):
                print(f"{path}:{n}: {text.split(chr(10))[n - 1].strip()} — bytes reach a CKRecord field without CloudPayloadCodec.sealForUpload")
        for m in ASSET.finditer(line):
            start = here + m.start()
            close = match_close(masked, start + line[m.start():].find("("), "(", ")")
            url = masked[here + m.end():close].strip()
            measured["assets"] += 1
            if f is None:
                print(f"{path}:{n}: CKAsset built outside a function")
                continue
            if sealed(masked[start:close + 1].replace("CKAsset", "", 1), f, start):
                continue
            # The file the asset reads was written, in this function, from sealed bytes.
            written = [w for w in re.finditer(r"(?:try\s+)?(\w+)\.write\s*\(\s*to:\s*" + re.escape(url) + r"\b", f.body)]
            if written and all(sealed(w.group(1), f, f.start + 1 + w.start()) for w in written):
                continue
            print(f"{path}:{n}: {text.split(chr(10))[n - 1].strip()} — CKAsset built from a file not written from CloudPayloadCodec.sealForUpload output")

if not measured["writes"] or not measured["assets"]:
    sys.stderr.write("check_no_health_data_in_cloudkit: the seal scan found no byte-valued CKRecord field or no CKAsset; nothing was measured.\n")
    sys.exit(3)
PY
)"
seal_status=$?
if (( seal_status != 0 )); then
    echo "check_no_health_data_in_cloudkit: the seal scan failed (exit $seal_status); nothing was measured." >&2
    exit 2
fi
if [[ -n "$seal_hits" ]]; then
    while IFS= read -r hit; do
        echo "ERROR: $hit" >&2
        bad=$((bad + 1))
    done <<< "$seal_hits"
fi

# The seal fails closed: with no cloud key it throws encryptionUnavailable and
# never hands back the payload unsealed.
codec="Emuqu/Sources/Storage/CloudPayloadCodec.swift"
if ! seal_body="$(function_body sealForUpload "$codec")"; then
    echo "check_no_health_data_in_cloudkit: sealForUpload not found in $codec — re-point this gate at it." >&2
    exit 2
fi
if ! grep -qF "throw CloudSyncError.encryptionUnavailable" <<<"$seal_body"; then
    echo "ERROR: CloudPayloadCodec.swift: sealForUpload has no `throw CloudSyncError.encryptionUnavailable`" >&2
    bad=$((bad + 1))
fi
if grep -qE "return[[:space:]]+payload\b" <<<"$seal_body"; then
    echo "ERROR: CloudPayloadCodec.swift: sealForUpload contains `return payload`" >&2
    bad=$((bad + 1))
fi


# Every writer has a reader. An encrypted writer paired with a reader that
# decompresses without decrypting makes the backup unreadable the
# same day, on the same device, and it surfaces as "no backup" rather than an
# error.
# The readers are the functions that actually decompress: `decodePayload`
# (live backups, called by `liveBackupSummary`) and `decodeSessionAsset`
# (CloudPullCoordinator; every session payload, for the pull and for the
# health scrub). A reader that is not found, or no longer decompresses in its
# own body, is a config error rather than a pass.
for reader in decodePayload decodeSessionAsset; do
    file="$(grep -rlnE "func $reader\b" Emuqu/Sources/Storage 2>/dev/null | head -1)"
    if [[ -z "$file" ]]; then
        echo "check_no_health_data_in_cloudkit: reader $reader not found under Emuqu/Sources/Storage — re-point this gate at it." >&2
        exit 2
    fi
    if ! body="$(function_body "$reader" "$file")"; then
        echo "check_no_health_data_in_cloudkit: cannot find the end of $reader in $file — re-point this gate at it." >&2
        exit 2
    fi
    if ! grep -q "DataCompression.decompress" <<<"$body"; then
        echo "check_no_health_data_in_cloudkit: $reader no longer decompresses in its own body — re-point this gate at the function that does." >&2
        exit 2
    fi
    if ! grep -q "CloudPayloadCodec.decode" <<<"$body"; then
        echo "ERROR: ${file#Emuqu/Sources/Storage/}: $reader decompresses without decoding the envelope" >&2
        bad=$((bad + 1))
    fi
done

if (( bad > 0 )); then
    echo >&2
    echo "Guideline 5.1.3(ii) forbids storing personal health information in iCloud." >&2
    echo "Compression is not confidentiality; a compressed payload is readable." >&2
    exit 1
fi

echo "check_no_health_data_in_cloudkit: clean. No CKRecord field write names a health word in its key, its value or a local the value reads; compressedPayload, compressedPoints, sealedLocalSettings and scrubStoredRecord call CloudPayloadCodec.sealForUpload and neither discard its result nor return a bare variable; sealForUpload throws encryptionUnavailable; decodePayload and decodeSessionAsset decode the envelope before decompressing; every byte-valued CKRecord field and every CKAsset is built from sealForUpload's result."
