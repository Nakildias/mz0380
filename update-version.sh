#!/bin/bash
# update-version.sh — Bump the mz0380 driver version to today's date.
#
# Version format: YYYY.MM.DD-REV
#   - If no version exists for today, starts at revision 1.
#   - If a version for today already exists, increments the revision.
#
# Files updated:
#   ./version                  — canonical version string (YYYY.MM.DD-REV)
#   ./dkms.conf                — PACKAGE_VERSION="YYYY.MM.DD.REV"
#   ./lib/mz0380-version.h     — C header consumed by the kernel module
#
# The kernel module reads the version from lib/mz0380-version.h (modinfo, dmesg).
# Rebuild after bumping: make, dkms build, or mz0380-cli --update

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERSION_FILE="${SCRIPT_DIR}/version"
DKMS_FILE="${SCRIPT_DIR}/dkms.conf"
SYNC_HEADER="${SCRIPT_DIR}/scripts/sync-version-header.sh"

TODAY=$(date +%Y.%m.%d)

if [[ ! -f "$VERSION_FILE" ]]; then
    echo "Error: ${VERSION_FILE} not found." >&2
    exit 1
fi

CURRENT=$(head -n 1 "$VERSION_FILE" | tr -d '[:space:]')
echo "Current version: ${CURRENT}"

# Format: YYYY.MM.DD-REV
CURRENT_DATE="${CURRENT%-*}"
CURRENT_REV="${CURRENT##*-}"

if [[ "$CURRENT_DATE" == "$TODAY" ]]; then
    NEW_REV=$(( CURRENT_REV + 1 ))
else
    NEW_REV=1
fi

NEW_VERSION="${TODAY}-${NEW_REV}"
# dkms.conf uses dots instead of a dash before the revision
NEW_DKMS_VERSION="${TODAY}.${NEW_REV}"

echo "New version:     ${NEW_VERSION}"

echo "$NEW_VERSION" > "$VERSION_FILE"
sed -i "s/^PACKAGE_VERSION=.*/PACKAGE_VERSION=\"${NEW_DKMS_VERSION}\"/" "$DKMS_FILE"
bash "$SYNC_HEADER"

echo ""
echo "Updated:"
echo "  ${VERSION_FILE}           -> ${NEW_VERSION}"
echo "  ${DKMS_FILE}              -> PACKAGE_VERSION=\"${NEW_DKMS_VERSION}\""
echo "  lib/mz0380-version.h      -> ${NEW_VERSION}"
echo ""
echo "Rebuild the module for modinfo/dmesg to show the new version:"
echo "  make"
echo "  sudo mz0380-cli --update   # installed systems"
