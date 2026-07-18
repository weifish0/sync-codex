#!/bin/bash

set -euo pipefail

PACKAGE_DIRECTORY=$(cd "$(dirname "$0")" && pwd)
exec "$PACKAGE_DIRECTORY/install.sh" \
    --binary "$PACKAGE_DIRECTORY/sync-codex" \
    --resources "$PACKAGE_DIRECTORY/sync-codex_SyncCodexCore.bundle" \
    --checksum "$PACKAGE_DIRECTORY/sync-codex.sha256" \
    "$@"
