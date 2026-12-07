#!/bin/bash
# Copyright (c) 2025-2026 Nakildias <nakildiaspro@gmail.com>
# Post-transaction safety net: force-install mz0380 if the stock DKMS hook left it at "built".
set -euo pipefail

LIB="/usr/lib/mz0380/mz0380-dkms-lib.sh"
[[ -f "$LIB" ]] || exit 0

# shellcheck source=/dev/null
source "$LIB"
mz0380_dkms_ensure_installed
