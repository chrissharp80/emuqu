#!/usr/bin/env bash
set -euo pipefail

source "$(dirname "$0")/lib/xcodebuild.sh"

SCHEME="${1:-Emuqu}"
PROJECT="${2:-Emuqu.xcodeproj}"

# The snapshot references were recorded on this simulator. A machine lists
# several iPhones and iOS versions, and the first one listed may be neither, so
# it is asked for by name. There is no fallback: a render on another model or
# iOS version can differ from the references, and a run there would report
# those differences as snapshot failures.
SNAPSHOT_SIMULATOR_NAME="iPhone 17e"
SNAPSHOT_SIMULATOR_OS="27.2"
SNAPSHOT_SIMULATOR="OS:${SNAPSHOT_SIMULATOR_OS}, name:${SNAPSHOT_SIMULATOR_NAME} }"

LISTED=""

# On a freshly started runner the simulator service can still be coming up,
# and `-showdestinations` then lists only placeholders. Ask again a few times
# before calling the machine unusable.
list_simulators() {
    {
        xcodebuild "$XCODEBUILD_PINNED" -project "$PROJECT" -scheme "$SCHEME" -showdestinations 2>/dev/null || true
    } | awk '/platform:iOS Simulator/ && $0 !~ /placeholder/'
}

find_destination() {
    printf '%s\n' "$LISTED" | awk -v preferred="$SNAPSHOT_SIMULATOR" '
        index($0, preferred) && match($0, /id:[^,]*/) {
            id = substr($0, RSTART + 3, RLENGTH - 3)
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", id)
            print id
            exit
        }
    '
}

for attempt in 1 2 3 4 5; do
    LISTED="$(list_simulators)"
    [[ -n "$LISTED" || $attempt -eq 5 ]] && break
    echo "No simulator listed yet (attempt $attempt of 5); retrying in 20 s." >&2
    sleep 20
done

if [[ -z "$LISTED" ]]; then
    echo "No usable iOS Simulator destination found for scheme '$SCHEME'." >&2
    exit 1
fi

DESTINATION_ID="$(find_destination)"
if [[ -z "$DESTINATION_ID" ]]; then
    {
        echo "No ${SNAPSHOT_SIMULATOR_NAME} simulator on iOS ${SNAPSHOT_SIMULATOR_OS} found for scheme '$SCHEME'."
        echo "The snapshot references are recorded on that simulator, and a run on another model"
        echo "or iOS version would compare against renders it cannot reproduce. Simulators listed:"
        printf '%s\n' "$LISTED"
    } >&2
    exit 1
fi

echo "id=${DESTINATION_ID}"
