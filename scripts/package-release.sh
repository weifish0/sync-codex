#!/bin/bash

set -euo pipefail
export LC_ALL=C
export LANG=C
export COPYFILE_DISABLE=1

SCRIPT_DIRECTORY=$(cd "$(dirname "$0")" && pwd)
REPOSITORY_ROOT=$(cd "$SCRIPT_DIRECTORY/.." && pwd)
OUTPUT_DIRECTORY="$REPOSITORY_ROOT/dist"
SKIP_BUILD=false
FORCE=false
RESOURCE_BUNDLE_NAME=sync-codex_SyncCodexCore.bundle

usage() {
    /bin/cat <<'EOF'
Usage: scripts/package-release.sh [options]

Build and package a CPU-specific macOS release for transfer to another Mac.

Options:
  --output DIRECTORY   Archive output directory (default: ./dist)
  --skip-build         Package the existing SwiftPM release output
  --force              Replace an archive with the same version and architecture
  -h, --help           Show this help
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --output)
            [[ $# -ge 2 ]] || { echo "error: missing value for --output" >&2; exit 1; }
            OUTPUT_DIRECTORY=$2
            shift 2
            ;;
        --skip-build)
            SKIP_BUILD=true
            shift
            ;;
        --force)
            FORCE=true
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "error: unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

cd "$REPOSITORY_ROOT"
if [[ "$SKIP_BUILD" != true ]]; then
    swift build -c release
fi
RELEASE_DIRECTORY=$(swift build -c release --show-bin-path)
BINARY_PATH="$RELEASE_DIRECTORY/sync-codex"
RESOURCE_BUNDLE="$RELEASE_DIRECTORY/$RESOURCE_BUNDLE_NAME"

if [[ ! -x "$BINARY_PATH" ]]; then
    echo "error: release binary is missing or not executable: $BINARY_PATH" >&2
    exit 1
fi
if [[ ! -d "$RESOURCE_BUNDLE" ]]; then
    echo "error: release resource bundle is missing: $RESOURCE_BUNDLE" >&2
    exit 1
fi
/usr/bin/codesign --verify --strict "$BINARY_PATH"

VERSION_OUTPUT=$($BINARY_PATH --version)
VERSION=${VERSION_OUTPUT#sync-codex }
if [[ "$VERSION" == "$VERSION_OUTPUT" || ! "$VERSION" =~ ^[0-9A-Za-z._-]+$ ]]; then
    echo "error: unexpected version output: $VERSION_OUTPUT" >&2
    exit 1
fi

FILE_DESCRIPTION=$(/usr/bin/file "$BINARY_PATH")
if [[ "$FILE_DESCRIPTION" == *"universal binary"* ]]; then
    ARCHITECTURE=universal
elif [[ "$FILE_DESCRIPTION" == *"arm64"* ]]; then
    ARCHITECTURE=arm64
elif [[ "$FILE_DESCRIPTION" == *"x86_64"* ]]; then
    ARCHITECTURE=x86_64
else
    echo "error: could not determine binary architecture: $FILE_DESCRIPTION" >&2
    exit 1
fi

PACKAGE_NAME="sync-codex-$VERSION-macos-$ARCHITECTURE"
ARCHIVE_PATH="$OUTPUT_DIRECTORY/$PACKAGE_NAME.tar.gz"
ARCHIVE_CHECKSUM_PATH="$ARCHIVE_PATH.sha256"
if [[ "$FORCE" != true && ( -e "$ARCHIVE_PATH" || -e "$ARCHIVE_CHECKSUM_PATH" ) ]]; then
    echo "error: release archive already exists; pass --force to replace it: $ARCHIVE_PATH" >&2
    exit 1
fi

TEMPORARY_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/sync-codex-package.XXXXXX")
TEMPORARY_ARCHIVE="$TEMPORARY_ROOT/$PACKAGE_NAME.tar.gz"
TEMPORARY_CHECKSUM="$TEMPORARY_ROOT/$PACKAGE_NAME.tar.gz.sha256"
PACKAGE_DIRECTORY="$TEMPORARY_ROOT/$PACKAGE_NAME"
cleanup() {
    if [[ -d "$TEMPORARY_ROOT" ]]; then /bin/rm -R "$TEMPORARY_ROOT"; fi
}
trap cleanup EXIT

/bin/mkdir -p "$PACKAGE_DIRECTORY/$RESOURCE_BUNDLE_NAME"
/usr/bin/install -m 755 "$BINARY_PATH" "$PACKAGE_DIRECTORY/sync-codex"
for RESOURCE_FILE in index.html styles.css app.js; do
    if [[ ! -f "$RESOURCE_BUNDLE/$RESOURCE_FILE" || -L "$RESOURCE_BUNDLE/$RESOURCE_FILE" ]]; then
        echo "error: dashboard resource is missing or is a symlink: $RESOURCE_BUNDLE/$RESOURCE_FILE" >&2
        exit 1
    fi
    /usr/bin/install -m 644 \
        "$RESOURCE_BUNDLE/$RESOURCE_FILE" \
        "$PACKAGE_DIRECTORY/$RESOURCE_BUNDLE_NAME/$RESOURCE_FILE"
done
/usr/bin/install -m 755 "$SCRIPT_DIRECTORY/install.sh" "$PACKAGE_DIRECTORY/install.sh"
/usr/bin/install -m 755 "$SCRIPT_DIRECTORY/install-prebuilt.sh" "$PACKAGE_DIRECTORY/install-prebuilt.sh"
/usr/bin/install -m 644 "$SCRIPT_DIRECTORY/README-prebuilt.md" "$PACKAGE_DIRECTORY/README.md"
"$SCRIPT_DIRECTORY/checksum.sh" \
    "$PACKAGE_DIRECTORY/sync-codex" \
    "$PACKAGE_DIRECTORY/sync-codex.sha256" \
    "$PACKAGE_DIRECTORY/$RESOURCE_BUNDLE_NAME" >/dev/null

/usr/bin/tar -C "$TEMPORARY_ROOT" -czf "$TEMPORARY_ARCHIVE" "$PACKAGE_NAME"
ARCHIVE_CHECKSUM=$(/usr/bin/shasum -a 256 "$TEMPORARY_ARCHIVE" | /usr/bin/awk '{print $1}')
/usr/bin/printf '%s  %s\n' "$ARCHIVE_CHECKSUM" "$(basename "$ARCHIVE_PATH")" > "$TEMPORARY_CHECKSUM"
/bin/chmod 644 "$TEMPORARY_ARCHIVE" "$TEMPORARY_CHECKSUM"

/bin/mkdir -p "$OUTPUT_DIRECTORY"
/bin/mv -f "$TEMPORARY_ARCHIVE" "$ARCHIVE_PATH"
/bin/mv -f "$TEMPORARY_CHECKSUM" "$ARCHIVE_CHECKSUM_PATH"
trap - EXIT
/bin/rm -R "$TEMPORARY_ROOT"

echo "Packaged $VERSION_OUTPUT"
echo "Architecture: $ARCHITECTURE"
echo "Archive:      $ARCHIVE_PATH"
echo "SHA-256:     $ARCHIVE_CHECKSUM"
echo "Sidecar:     $ARCHIVE_CHECKSUM_PATH"
