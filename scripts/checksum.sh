#!/bin/bash

set -euo pipefail
export LC_ALL=C
export LANG=C

SCRIPT_DIRECTORY=$(cd "$(dirname "$0")" && pwd)
REPOSITORY_ROOT=$(cd "$SCRIPT_DIRECTORY/.." && pwd)
BINARY_PATH=${1:-"$REPOSITORY_ROOT/.build/release/sync-codex"}
OUTPUT_PATH=${2:-}
RESOURCE_BUNDLE=${3:-"$(dirname "$BINARY_PATH")/sync-codex_SyncCodexCore.bundle"}
RESOURCE_FILES=(index.html styles.css app.js)

if [[ ! -f "$BINARY_PATH" ]]; then
    echo "error: binary not found: $BINARY_PATH" >&2
    echo "build it first with: swift build -c release" >&2
    exit 1
fi

if [[ ! -d "$RESOURCE_BUNDLE" ]]; then
    echo "error: resource bundle not found: $RESOURCE_BUNDLE" >&2
    exit 1
fi
for RESOURCE_FILE in "${RESOURCE_FILES[@]}"; do
    if [[ ! -f "$RESOURCE_BUNDLE/$RESOURCE_FILE" || -L "$RESOURCE_BUNDLE/$RESOURCE_FILE" ]]; then
        echo "error: dashboard resource is missing or is a symlink: $RESOURCE_BUNDLE/$RESOURCE_FILE" >&2
        exit 1
    fi
done

CHECKSUM=$(/usr/bin/shasum -a 256 "$BINARY_PATH" | /usr/bin/awk '{print $1}')
MANIFEST=$(mktemp "${TMPDIR:-/tmp}/sync-codex-checksum.XXXXXX")
TEMPORARY_OUTPUT=
cleanup() {
    /bin/rm -f "$MANIFEST"
    if [[ -n "$TEMPORARY_OUTPUT" ]]; then /bin/rm -f "$TEMPORARY_OUTPUT"; fi
}
trap cleanup EXIT
/usr/bin/printf '%s  %s\n' "$CHECKSUM" "$(basename "$BINARY_PATH")" > "$MANIFEST"
for RESOURCE_FILE in "${RESOURCE_FILES[@]}"; do
    RESOURCE_CHECKSUM=$(/usr/bin/shasum -a 256 "$RESOURCE_BUNDLE/$RESOURCE_FILE" | /usr/bin/awk '{print $1}')
    /usr/bin/printf '%s  %s/%s\n' \
        "$RESOURCE_CHECKSUM" \
        "$(basename "$RESOURCE_BUNDLE")" \
        "$RESOURCE_FILE" >> "$MANIFEST"
done

if [[ -n "$OUTPUT_PATH" ]]; then
    TEMPORARY_OUTPUT="${OUTPUT_PATH}.tmp.$$"
    /bin/mkdir -p "$(dirname "$OUTPUT_PATH")"
    /bin/cp "$MANIFEST" "$TEMPORARY_OUTPUT"
    /bin/chmod 644 "$TEMPORARY_OUTPUT"
    /bin/mv -f "$TEMPORARY_OUTPUT" "$OUTPUT_PATH"
    echo "Wrote $OUTPUT_PATH"
else
    /bin/cat "$MANIFEST"
fi
