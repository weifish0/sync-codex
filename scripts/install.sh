#!/bin/bash

set -euo pipefail
export LC_ALL=C
export LANG=C

SCRIPT_DIRECTORY=$(cd "$(dirname "$0")" && pwd)
REPOSITORY_ROOT=$(cd "$SCRIPT_DIRECTORY/.." && pwd)
INSTALL_DIRECTORY=${HOME}/bin
PREBUILT_BINARY=
PREBUILT_RESOURCES=
EXPECTED_CHECKSUM_FILE=
SKIP_TESTS=false
RESOURCE_BUNDLE_NAME=sync-codex_SyncCodexCore.bundle
RESOURCE_FILES=(index.html styles.css app.js)

usage() {
    cat <<'EOF'
Usage: scripts/install.sh [options]

Build and atomically install sync-codex, or install a verified prebuilt binary.

Options:
  --prefix DIRECTORY       Install directory (default: ~/bin)
  --binary PATH           Install a prebuilt binary instead of building
  --resources DIRECTORY   Resource bundle for a prebuilt binary
  --checksum PATH         Verify binary and resources against a SHA-256 sidecar
  --skip-tests            Skip swift test before a source build
  -h, --help              Show this help
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --prefix)
            [[ $# -ge 2 ]] || { echo "error: missing value for --prefix" >&2; exit 1; }
            INSTALL_DIRECTORY=$2
            shift 2
            ;;
        --binary)
            [[ $# -ge 2 ]] || { echo "error: missing value for --binary" >&2; exit 1; }
            PREBUILT_BINARY=$2
            shift 2
            ;;
        --resources)
            [[ $# -ge 2 ]] || { echo "error: missing value for --resources" >&2; exit 1; }
            PREBUILT_RESOURCES=$2
            shift 2
            ;;
        --checksum)
            [[ $# -ge 2 ]] || { echo "error: missing value for --checksum" >&2; exit 1; }
            EXPECTED_CHECKSUM_FILE=$2
            shift 2
            ;;
        --skip-tests)
            SKIP_TESTS=true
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

if [[ -n "$EXPECTED_CHECKSUM_FILE" && -z "$PREBUILT_BINARY" ]]; then
    echo "error: --checksum is only valid with --binary" >&2
    exit 1
fi
if [[ -n "$PREBUILT_RESOURCES" && -z "$PREBUILT_BINARY" ]]; then
    echo "error: --resources is only valid with --binary" >&2
    exit 1
fi

if [[ -z "$PREBUILT_BINARY" ]]; then
    cd "$REPOSITORY_ROOT"
    if [[ "$SKIP_TESTS" != true ]]; then
        swift test
    fi
    swift build -c release
    RELEASE_DIRECTORY=$(swift build -c release --show-bin-path)
    SOURCE_BINARY="$RELEASE_DIRECTORY/sync-codex"
    SOURCE_RESOURCE_BUNDLE="$RELEASE_DIRECTORY/$RESOURCE_BUNDLE_NAME"
else
    SOURCE_BINARY=$PREBUILT_BINARY
    SOURCE_RESOURCE_BUNDLE=${PREBUILT_RESOURCES:-"$(dirname "$PREBUILT_BINARY")/$RESOURCE_BUNDLE_NAME"}
fi

if [[ ! -f "$SOURCE_BINARY" || ! -r "$SOURCE_BINARY" ]]; then
    echo "error: binary is not readable: $SOURCE_BINARY" >&2
    exit 1
fi
if [[ ! -d "$SOURCE_RESOURCE_BUNDLE" ]]; then
    echo "error: resource bundle not found: $SOURCE_RESOURCE_BUNDLE" >&2
    echo "pass --resources DIRECTORY when installing a prebuilt binary" >&2
    exit 1
fi
for RESOURCE_FILE in "${RESOURCE_FILES[@]}"; do
    if [[ ! -f "$SOURCE_RESOURCE_BUNDLE/$RESOURCE_FILE" || -L "$SOURCE_RESOURCE_BUNDLE/$RESOURCE_FILE" ]]; then
        echo "error: dashboard resource is missing or is a symlink: $SOURCE_RESOURCE_BUNDLE/$RESOURCE_FILE" >&2
        exit 1
    fi
done

ACTUAL_CHECKSUM=$(/usr/bin/shasum -a 256 "$SOURCE_BINARY" | /usr/bin/awk '{print $1}')
if [[ -n "$EXPECTED_CHECKSUM_FILE" ]]; then
    if [[ ! -f "$EXPECTED_CHECKSUM_FILE" ]]; then
        echo "error: checksum file not found: $EXPECTED_CHECKSUM_FILE" >&2
        exit 1
    fi
    EXPECTED_CHECKSUM=$(/usr/bin/awk 'NR == 1 { print $1 }' "$EXPECTED_CHECKSUM_FILE" | /usr/bin/tr '[:upper:]' '[:lower:]')
    if [[ ! "$EXPECTED_CHECKSUM" =~ ^[0-9a-f]{64}$ ]]; then
        echo "error: checksum file does not begin with a valid SHA-256 digest" >&2
        exit 1
    fi
    if [[ "$ACTUAL_CHECKSUM" != "$EXPECTED_CHECKSUM" ]]; then
        echo "error: binary checksum mismatch" >&2
        echo "expected: $EXPECTED_CHECKSUM" >&2
        echo "actual:   $ACTUAL_CHECKSUM" >&2
        exit 1
    fi
    for RESOURCE_FILE in "${RESOURCE_FILES[@]}"; do
        MANIFEST_PATH="$RESOURCE_BUNDLE_NAME/$RESOURCE_FILE"
        EXPECTED_RESOURCE_CHECKSUM=$(/usr/bin/awk -v path="$MANIFEST_PATH" '$2 == path { print $1; exit }' "$EXPECTED_CHECKSUM_FILE" | /usr/bin/tr '[:upper:]' '[:lower:]')
        if [[ ! "$EXPECTED_RESOURCE_CHECKSUM" =~ ^[0-9a-f]{64}$ ]]; then
            echo "error: checksum file is missing a valid digest for $MANIFEST_PATH" >&2
            exit 1
        fi
        ACTUAL_RESOURCE_CHECKSUM=$(/usr/bin/shasum -a 256 "$SOURCE_RESOURCE_BUNDLE/$RESOURCE_FILE" | /usr/bin/awk '{print $1}')
        if [[ "$ACTUAL_RESOURCE_CHECKSUM" != "$EXPECTED_RESOURCE_CHECKSUM" ]]; then
            echo "error: resource checksum mismatch: $MANIFEST_PATH" >&2
            echo "expected: $EXPECTED_RESOURCE_CHECKSUM" >&2
            echo "actual:   $ACTUAL_RESOURCE_CHECKSUM" >&2
            exit 1
        fi
    done
fi

/bin/mkdir -p "$INSTALL_DIRECTORY"
DESTINATION="$INSTALL_DIRECTORY/sync-codex"
DESTINATION_CHECKSUM="$DESTINATION.sha256"
DESTINATION_RESOURCE_BUNDLE="$INSTALL_DIRECTORY/$RESOURCE_BUNDLE_NAME"
TEMPORARY_BINARY=$(mktemp "$INSTALL_DIRECTORY/.sync-codex.install.XXXXXX")
TEMPORARY_CHECKSUM=$(mktemp "$INSTALL_DIRECTORY/.sync-codex.sha256.XXXXXX")
TEMPORARY_RESOURCE_BUNDLE=$(mktemp -d "$INSTALL_DIRECTORY/.sync-codex.resources.XXXXXX")
RESOURCE_BACKUP="$INSTALL_DIRECTORY/.sync-codex.resources.previous.$$"
RESOURCE_REPLACED=false

cleanup() {
    /bin/rm -f "$TEMPORARY_BINARY" "$TEMPORARY_CHECKSUM"
    if [[ -d "$TEMPORARY_RESOURCE_BUNDLE" ]]; then
        /bin/rm -R "$TEMPORARY_RESOURCE_BUNDLE"
    fi
    if [[ "$RESOURCE_REPLACED" == true ]]; then
        if [[ -e "$DESTINATION_RESOURCE_BUNDLE" || -L "$DESTINATION_RESOURCE_BUNDLE" ]]; then
            /bin/rm -R "$DESTINATION_RESOURCE_BUNDLE"
        fi
        if [[ -e "$RESOURCE_BACKUP" || -L "$RESOURCE_BACKUP" ]]; then
            /bin/mv "$RESOURCE_BACKUP" "$DESTINATION_RESOURCE_BUNDLE"
        fi
    fi
}
trap cleanup EXIT

/usr/bin/install -m 755 "$SOURCE_BINARY" "$TEMPORARY_BINARY"
for RESOURCE_FILE in "${RESOURCE_FILES[@]}"; do
    /usr/bin/install -m 644 "$SOURCE_RESOURCE_BUNDLE/$RESOURCE_FILE" "$TEMPORARY_RESOURCE_BUNDLE/$RESOURCE_FILE"
done
INSTALLED_CHECKSUM=$(/usr/bin/shasum -a 256 "$TEMPORARY_BINARY" | /usr/bin/awk '{print $1}')
if [[ "$INSTALLED_CHECKSUM" != "$ACTUAL_CHECKSUM" ]]; then
    echo "error: checksum changed while staging the install" >&2
    exit 1
fi
/usr/bin/printf '%s  %s\n' "$INSTALLED_CHECKSUM" "sync-codex" > "$TEMPORARY_CHECKSUM"
for RESOURCE_FILE in "${RESOURCE_FILES[@]}"; do
    INSTALLED_RESOURCE_CHECKSUM=$(/usr/bin/shasum -a 256 "$TEMPORARY_RESOURCE_BUNDLE/$RESOURCE_FILE" | /usr/bin/awk '{print $1}')
    /usr/bin/printf '%s  %s/%s\n' \
        "$INSTALLED_RESOURCE_CHECKSUM" \
        "$RESOURCE_BUNDLE_NAME" \
        "$RESOURCE_FILE" >> "$TEMPORARY_CHECKSUM"
done
/bin/chmod 644 "$TEMPORARY_CHECKSUM"

if [[ -e "$RESOURCE_BACKUP" || -L "$RESOURCE_BACKUP" ]]; then
    echo "error: temporary resource backup already exists: $RESOURCE_BACKUP" >&2
    exit 1
fi
if [[ -e "$DESTINATION_RESOURCE_BUNDLE" || -L "$DESTINATION_RESOURCE_BUNDLE" ]]; then
    /bin/mv "$DESTINATION_RESOURCE_BUNDLE" "$RESOURCE_BACKUP"
fi
/bin/mv "$TEMPORARY_RESOURCE_BUNDLE" "$DESTINATION_RESOURCE_BUNDLE"
RESOURCE_REPLACED=true
/bin/mv -f "$TEMPORARY_CHECKSUM" "$DESTINATION_CHECKSUM"
/bin/mv -f "$TEMPORARY_BINARY" "$DESTINATION"
RESOURCE_REPLACED=false
trap - EXIT
if [[ -e "$RESOURCE_BACKUP" || -L "$RESOURCE_BACKUP" ]]; then
    /bin/rm -R "$RESOURCE_BACKUP"
fi

VERSION=$($DESTINATION --version)
echo "Installed $VERSION"
echo "Binary:   $DESTINATION"
echo "Resources: $DESTINATION_RESOURCE_BUNDLE"
echo "SHA-256:  $INSTALLED_CHECKSUM"
echo "Sidecar:  $DESTINATION_CHECKSUM"
