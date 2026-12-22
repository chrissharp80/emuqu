#!/usr/bin/env bash
#
# A source scan for the network hosts the app's code names, and a name scan of
# the dependency files for analytics SDKs.
#
# Emuqu has no server, no account and no login. The privacy policy states
# outright that the developer receives nothing, and that claim is only as good
# as the next dependency somebody adds. What this matches:
#
#   1. The project file and Package.resolved contain none of the analytics,
#      tracking or crash-reporting names in BANNED below.
#   2. Every host named in a URL literal (literals joined with `+` read as one),
#      or in a `host:` / `.host =` string, is on the reviewed list below, and
#      every host built from a runtime value is on DYNAMIC_HOSTS.
#
# Rule 2 is the one that matters. A first-party telemetry endpoint would not
# announce itself as an SDK: it would be one `URL(string:)` in a service class,
# and nothing else in CI would notice. Adding a host here is a deliberate act
# that shows up in a diff next to the reason.
#
# It is lexical. A host assembled by a function call, read from a file or a
# server response, or held in an array of fragments is out of its reach, and a
# reviewed host is only as trustworthy as the review.

set -uo pipefail

cd "$(dirname "$0")/.."

# The whole app target (EmuquApp.swift sits at `Emuqu/`, outside Sources), the
# same roots the Zip and firmware checks below read.
SOURCES=("Emuqu" "EmuquWatch Watch App")

python3 - "${SOURCES[@]}" <<'PY'
import pathlib
import re
import sys

# Hosts the app is allowed to contact. Each is either a service the user opts
# into with their own credentials, an open public API, or a documentation link
# rendered as a tappable URL. NONE of them is controlled by the developer.
ALLOWED = {
    # Hosted AI providers. Opt-in, user-supplied API key, user's own account.
    "api.anthropic.com", "api.openai.com", "api.deepseek.com", "api.x.ai",
    "generativelanguage.googleapis.com", "ai.google.dev", "cdn.deepseek.com",
    # Optional web search. Opt-in, user-supplied key.
    "api.tavily.com", "app.tavily.com", "tavily.com",
    "x.ai",   # xAI docs link, alongside api.x.ai above
    # Open geodata / weather. No account, no key, coordinates coarsened first.
    "nominatim.openstreetmap.org", "overpass-api.de",
    "api.met.no",
    "api.opentopodata.org", "www.opentopodata.org",
    "overpass.private.coffee", "private.coffee",
    # Attribution and licence links shown on the open-source licences screen.
    "www.openstreetmap.org", "creativecommons.org", "www.met.no", "huggingface.co", "www.apache.org",
    # Documentation, policy and reference links shown to the user.
    "developer.apple.com", "www.apple.com", "maps.apple.com",
    "docs.claude.com", "platform.claude.com", "www.anthropic.com",
    "openai.com", "platform.openai.com", "policies.google.com", "www.google.com",
    "github.com", "forums.swift.org", "www.hackingwithswift.com", "easings.net",
    "en.wikipedia.org", "pubmed.ncbi.nlm.nih.gov", "pmc.ncbi.nlm.nih.gov",
    "www.frontiersin.org", "www.trainingimpulse.com", "www.trainingpeaks.com",
    "fellrnr.com", "polar.com", "www.garmin.com", "www.concept2.cn",
    "www.bluetooth.com", "www.topografix.com", "www.w3.org",
    # Official sources cited beside the emergency-number table (comments only).
    "jp.usembassy.gov", "english.seoul.go.kr", "english.gov.taipei", "en.nhc.gov.cn", "www.gov.pl",
    "e911.gov.ph", "pia.gov.ph", "rcmp.ca", "www.911.gov", "www.citizensinformation.ie",
    "www.defesacivil.pr.gov.br", "www.fdma.go.jp", "www.gob.mx", "www.govt.nz",
    "www.hkengage.gov.hk", "www.infrastructure.gov.au", "www.nhs.uk", "www.nik.gov.pl",
    # Inside the Protocol Buffers BSD notice shown on the licences screen.
    "developers.google.com",
}

# A host reaches the code as a URL literal, or as a bare host string handed to
# URLComponents (`components.host = "x"`, `host: "x"`). Hosts the USER types
# (a custom base URL for a self-hosted model) are not the developer's and
# cannot be listed here; this gate is about the hosts the code names.
#
# The match is lexical. A host the code builds at runtime cannot be read off
# the source, so building one is itself what is flagged: an interpolated host
# (`"https://\(host)/..."`), a host concatenated on (`"https://" + host`), and
# a host assigned from a variable (`components.host = host`,
# `URLComponents(..., host: host)`). Each such site is either on the reviewed
# DYNAMIC_HOSTS list below, keyed by file and host expression with the reason
# the host is not the developer's (typically: the user typed it), or it fails.
# Bare domain strings are not matched on their own because the assistant's
# source lists name dozens of sites the app never contacts.
# Every network scheme, and the host after any `user@` (in
# `https://api.openai.com@x.net` the host is x.net).
URL = re.compile(r"\b(?:https?|wss?|ftps?)://(?:[^/\s\"@]*@)?([A-Za-z0-9.-]+)", re.I)
HOST = re.compile(r"(?:\.host\s*=\s*|\bhost:\s*)\"([A-Za-z0-9.-]+)\"")
# A runtime part anywhere in the host, not only at its start:
# `"https://\(host)/"`, `"https://api.\(domain)/"`, `"https://api." + domain`.
INTERPOLATED_HOST = re.compile(r"://[A-Za-z0-9.-]*\\\(([^)]*)\)")
CONCATENATED_HOST = re.compile(r"://[A-Za-z0-9.-]*\"\s*\+\s*([A-Za-z_][\w.]*)")
VARIABLE_HOST = re.compile(r"(?:\.host\s*=(?!=)\s*|URLComponents\([^)]*\bhost:\s*)([A-Za-z_][\w.]*)")


def literal_spans(text):
    """(start, end, body) of each one-line string literal outside comments,
    an interpolation's parentheses skipped whole."""
    spans, i, n = [], 0, len(text)
    while i < n:
        if text.startswith("//", i):
            i = text.find("\n", i)
            i = n if i < 0 else i
            continue
        if text.startswith("/*", i):
            end = text.find("*/", i + 2)
            i = n if end < 0 else end + 2
            continue
        if text.startswith('"""', i):
            end = text.find('"""', i + 3)
            i = n if end < 0 else end + 3
            continue
        if text[i] != '"':
            i += 1
            continue
        j = i + 1
        while j < n and text[j] not in '"\n':
            if text.startswith("\\(", j):
                depth, j = 1, j + 2
                while j < n and depth and text[j] != "\n":
                    depth += {"(": 1, ")": -1}.get(text[j], 0)
                    j += 1
                continue
            j += 2 if text[j] == "\\" else 1
        if j < n and text[j] == '"':
            spans.append((i, j + 1, text[i + 1:j]))
        i = j + 1
    return spans


JOINT = re.compile(r"\s*\+\s*\Z")


def joined_literals(text):
    """Each run of string literals joined by `+` (on one line or across lines),
    as (offset, one literal holding the run, the code after it on its last
    line). `"https://api.openai" + ".com.evil.net"` and
    `"https://" + "collector.example.net"` are read as the URL they build."""
    runs, spans = [], literal_spans(text)
    k = 0
    while k < len(spans):
        run = [spans[k]]
        while k + 1 < len(spans) and JOINT.match(text[spans[k][1]:spans[k + 1][0]]):
            k += 1
            run.append(spans[k])
        if len(run) > 1:
            line_end = text.find("\n", run[-1][1])
            tail = text[run[-1][1]:len(text) if line_end < 0 else line_end]
            runs.append((run[0][0], '"' + "".join(body for _, _, body in run) + '"' + tail))
        k += 1
    return runs

# Reviewed runtime hosts: {(file, host expression): reason}.
DYNAMIC_HOSTS = {
    ("Emuqu/Sources/Assistant/Chat/AssistantCitationResolver.swift", "sessionHost"):
        "the app's own `flowrecovery://session/<id>` deep link, opened in the app, never fetched",
    ("Emuqu/Sources/Views/GetMeBackView+Actions.swift", "sosDialNumber"):
        "`tel://` to the local emergency number, dialled by the phone, not a network request",
}

found = {}
dynamic = []
for root in sys.argv[1:]:
    base = pathlib.Path(root)
    if not base.is_dir():
        print(f"check_no_developer_endpoint: source root not found: {base}", file=sys.stderr)
        raise SystemExit(2)
    for path in sorted(p for ext in ("*.swift", "*.m", "*.c", "*.h") for p in base.rglob(ext)):
        text = path.read_text(errors="ignore")
        for lineno, line in enumerate(text.split("\n"), 1):
            code = "" if line.lstrip().startswith("//") else line
            for match in list(URL.finditer(line)) + list(HOST.finditer(line)):
                found.setdefault(match.group(1), []).append(f"{path}:{lineno}")
            for pattern in (INTERPOLATED_HOST, CONCATENATED_HOST, VARIABLE_HOST):
                for match in pattern.finditer(code):
                    if (str(path), match.group(1).strip()) not in DYNAMIC_HOSTS:
                        dynamic.append(f"{path}:{lineno}: host built from `{match.group(1).strip()}`")
        # The same patterns over each run of `+`-joined literals, so a URL
        # split across literals is read whole.
        for offset, run in joined_literals(text):
            lineno = text.count("\n", 0, offset) + 1
            for match in URL.finditer(run):
                found.setdefault(match.group(1), []).append(f"{path}:{lineno}")
            for pattern in (INTERPOLATED_HOST, CONCATENATED_HOST):
                for match in pattern.finditer(run):
                    if (str(path), match.group(1).strip()) not in DYNAMIC_HOSTS:
                        dynamic.append(f"{path}:{lineno}: host built from `{match.group(1).strip()}`")

unknown = {h: locs for h, locs in found.items() if h not in ALLOWED}

if dynamic:
    print(f"check_no_developer_endpoint: {len(dynamic)} URL(s) built from a runtime host.\n")
    for site in dynamic:
        print(f"  {site}")
    print()
    print("  A host the code assembles at runtime cannot be checked against the")
    print("  reviewed list. Name the host literally, or add the site to")
    print("  DYNAMIC_HOSTS in this script with the reason it is not the developer's.")
    raise SystemExit(1)

if unknown:
    print(f"check_no_developer_endpoint: {len(unknown)} unreviewed host(s).\n")
    for host, locs in sorted(unknown.items()):
        print(f"  {host}")
        for loc in locs[:3]:
            print(f"      {loc}")
    print()
    print("  The privacy policy tells users the developer receives nothing and")
    print("  that the app has no analytics or tracking. A new host is either a")
    print("  contradiction of that, or an omission from the reviewed list in")
    print("  this script. Add it here with the reason, or remove it.")
    raise SystemExit(1)

print(f"check_no_developer_endpoint: clean. All {len(found)} hosts named in URL literals and host strings are on the reviewed list; every host built from a runtime value is on DYNAMIC_HOSTS.")
PY
status=$?
[[ $status -ne 0 ]] && exit $status

# Analytics / tracking / crash-reporting SDKs, in the project and in the
# resolved package graph. Presence alone contradicts the policy.
BANNED='firebase|mixpanel|amplitude|segment\.com|sentry|bugsnag|crashlytics|appsflyer|posthog|datadog|adjust\.com|braze|onesignal|flurry|newrelic|telemetrydeck|instabug|countly|aptabase|appcenter|embrace-io|heap\.io|smartlook|uxcam|branch\.io|kochava|singular\.net|rollbar|raygun|launchdarkly|statsig'
DEPENDENCY_FILES=(
    Emuqu.xcodeproj/project.pbxproj
    Emuqu.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
)
# A moved or empty file would grep as zero hits and read as "no SDK".
for file in "${DEPENDENCY_FILES[@]}"; do
    if [[ ! -s "$file" ]]; then
        echo "check_no_developer_endpoint: $file is missing or empty; cannot check the dependency graph." >&2
        exit 2
    fi
done
hits=$(grep -iE "$BANNED" "${DEPENDENCY_FILES[@]}" | wc -l | tr -d ' ')

if [[ "$hits" != "0" ]]; then
    echo "check_no_developer_endpoint: analytics/telemetry SDK detected in the dependency graph." >&2
    grep -iE "$BANNED" "${DEPENDENCY_FILES[@]}" | head -5 >&2
    exit 1
fi

echo "check_no_developer_endpoint: the project file and Package.resolved name none of the analytics, tracking or crash-reporting SDKs on the banned list."

# ---------------------------------------------------------------------------
# CVE-2023-39135 / GHSA-g454-wj9r-jpg4 — path traversal in Zip through 2.1.2.
#
# Zip 2.1.2 is in the resolved graph, pulled in transitively by polar-ble-sdk
# for its firmware-update utility. There is no patched release: the advisory
# still matches the latest version, so "upgrade" is not a remedy.
#
# A reachability determination is worth more than an
# inventory entry. The determination is that the vulnerable extraction path is
# unreachable from this app: Emuqu never imports Zip, never calls `unzipFile`,
# and never invokes Polar's firmware-update API — the only firmware references
# are a version string surfaced as an assistant fact and an error message
# telling the user to update through Polar's own app.
#
# A determination is only worth the check that keeps it true. If someone adds a
# firmware-update feature or a direct Zip call, this goes red and the CVE has
# to be reassessed against real usage rather than assumed away.
zip_hits="$(grep -rnE '^import Zip$|\bZip\.(unzipFile|quickUnzipFile|zipFiles|quickZipFiles)' \
    Emuqu "EmuquWatch Watch App" 2>/dev/null || true)"
if [[ -n "$zip_hits" ]]; then
    echo "ERROR: app code now reaches the Zip package, which has an unpatched" >&2
    echo "path-traversal advisory (CVE-2023-39135) with no fixed release:" >&2
    echo "$zip_hits" >&2
    echo >&2
    echo "The non-exploitability decision recorded here assumed no such call." >&2
    echo "Re-assess before shipping: malicious-archive tests for traversal," >&2
    echo "absolute paths and symlink escape are required wherever extraction runs." >&2
    exit 1
fi

firmware_hits="$(grep -rnE '\.(updateFirmware|firmwareUpdate)\(|PolarFirmwareUpdate' \
    Emuqu "EmuquWatch Watch App" 2>/dev/null || true)"
if [[ -n "$firmware_hits" ]]; then
    echo "ERROR: app code now calls Polar's firmware-update API, which is the" >&2
    echo "route to the vulnerable Zip extraction:" >&2
    echo "$firmware_hits" >&2
    exit 1
fi

echo "check_no_developer_endpoint: no \`import Zip\`, no Zip unzip or zip call and no Polar firmware-update call in the app or watch sources."
