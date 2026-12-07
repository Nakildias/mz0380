#!/bin/bash
# Copyright (c) 2025-2026 Nakildias <nakildiaspro@gmail.com>
# SPDX-License-Identifier: GPL-2.0-only
#
# MZ0380 Boot-time Build and Load Script (atomic distros and SteamOS)
# Called by mz0380-build.service on every boot to compile the driver against
# the running kernel and load it when an Elgato 4K60 Pro MK.1 is present.
#

set -eo pipefail
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH"

DRV_NAME="mz0380"
SRC_DIR="/var/lib/mz0380"
KERNEL_VER="$(uname -r)"
LOG_FILE="/var/log/mz0380/build_$(date '+%Y%m%d_%H%M%S').log"

mkdir -p /var/log/mz0380

log() { echo "$*" >> "$LOG_FILE"; echo "$*"; }

log "=== MZ0380 boot-time build started ==="
log "Kernel: $KERNEL_VER"
log "Timestamp: $(date)"

# --- SteamOS self-healing ---------------------------------------------------
# A SteamOS A/B update swaps in a fresh rootfs: the kernel headers, anything
# under /usr/local, files in /etc and the /var/lib/mz0380 symlink can all be
# gone. The persistent tree in /home/mz0380 survives, so put the system back
# together from it before building. See scripts/mz0380-steamos-lib.sh.
IS_STEAMOS=false
STEAMOS_LIB=""
for _cand in /home/mz0380/scripts/mz0380-steamos-lib.sh \
             /home/mz0380/mz0380-steamos-lib.sh \
             "${SRC_DIR}/scripts/mz0380-steamos-lib.sh"; do
    if [[ -f "$_cand" ]]; then
        STEAMOS_LIB="$_cand"
        break
    fi
done

if [[ -n "$STEAMOS_LIB" ]]; then
    # shellcheck source=/dev/null
    MZ0380_STEAMOS_LOG_FILE="$LOG_FILE" source "$STEAMOS_LIB"
    if mz0380_is_steamos; then
        IS_STEAMOS=true
    fi
fi

steamos_needs_unlock() {
    mz0380_steamos_have_headers "$KERNEL_VER" || return 0
    mz0380_steamos_tools_missing && return 0
    mz0380_steamos_audio_config_missing && return 0
    return 1
}

if [[ "$IS_STEAMOS" == "true" ]]; then
    log "SteamOS detected — persistent source tree: ${MZ0380_STEAMOS_HOME}"
    mz0380_steamos_ensure_layout || log "WARNING: could not repair ${SRC_DIR} -> ${MZ0380_STEAMOS_HOME}"

    if steamos_needs_unlock; then
        log "Unlocking the read-only rootfs to restore the driver environment..."
        trap 'mz0380_steamos_relock' EXIT
        if ! mz0380_steamos_unlock; then
            log "ERROR: could not unlock the rootfs; cannot restore headers or tools."
            exit 1
        fi

        if ! mz0380_steamos_have_headers "$KERNEL_VER"; then
            log "Waiting for the network (kernel headers must be downloaded)..."
            if mz0380_steamos_wait_online 90; then
                mz0380_steamos_ensure_build_tools || true
                if ! mz0380_steamos_ensure_headers "$KERNEL_VER"; then
                    log "ERROR: kernel headers unavailable — the driver cannot be rebuilt this boot."
                    log "Fix it once online with: sudo mz0380-cli --rebuild"
                    exit 1
                fi
            else
                log "ERROR: no network connection; cannot install kernel headers for $KERNEL_VER."
                log "Connect to the network and run: sudo mz0380-cli --rebuild"
                exit 1
            fi
        fi

        # /usr/local is emptied by an OS update — put the CLI and GUI back.
        if mz0380_steamos_tools_missing; then
            log "Reinstalling mz0380-cli and mz0380-gui into /usr/local/bin..."
            mz0380_steamos_install_tools "${MZ0380_STEAMOS_HOME}" || \
                log "WARNING: could not reinstall the mz0380 userspace tools."
        fi

        # The udev rule and audio profile live on the rootfs and are lost with it.
        if mz0380_steamos_audio_config_missing; then
            log "Restoring the udev rule and audio profile..."
            mz0380_steamos_install_audio_config "${MZ0380_STEAMOS_HOME}" || \
                log "WARNING: could not restore the audio configuration."
        fi
    fi
fi

if [[ ! -d "$SRC_DIR" || ! -f "$SRC_DIR/Makefile" ]]; then
    log "ERROR: Source directory $SRC_DIR is missing or incomplete."
    exit 1
fi

if [[ ! -d "/lib/modules/${KERNEL_VER}/build" ]]; then
    log "ERROR: Kernel headers for $KERNEL_VER are missing."
    if [[ "$IS_STEAMOS" == "true" ]]; then
        log "Install them with: sudo steamos-readonly disable && sudo pacman -Sy $(mz0380_steamos_headers_pkg "$KERNEL_VER")"
    else
        log "Run: sudo rpm-ostree install kernel-devel"
    fi
    exit 1
fi

BUILT_MOD="$SRC_DIR/build/${DRV_NAME}.ko"
STAMP_FILE="$SRC_DIR/.built-for-kernel"

cd "$SRC_DIR"

if [[ -f "$BUILT_MOD" && -f "$STAMP_FILE" ]]; then
    LAST_KERNEL=$(cat "$STAMP_FILE")
    if [[ "$LAST_KERNEL" == "$KERNEL_VER" ]]; then
        log "Module already built for kernel $KERNEL_VER, skipping rebuild."
    else
        log "Kernel changed ($LAST_KERNEL -> $KERNEL_VER), rebuilding..."
        make clean 2>/dev/null || true
        make KVERSION="$KERNEL_VER" >> "$LOG_FILE" 2>&1
        echo "$KERNEL_VER" > "$STAMP_FILE"
    fi
else
    log "Building module for kernel $KERNEL_VER..."
    make clean 2>/dev/null || true
    make KVERSION="$KERNEL_VER" >> "$LOG_FILE" 2>&1
    echo "$KERNEL_VER" > "$STAMP_FILE"
fi

chcon -t modules_object_t "$BUILT_MOD" 2>/dev/null || true
log "Module built at $BUILT_MOD"

# --- Load only when it can actually bind ------------------------------------
# The module is not under /lib/modules on atomic systems, so PCI modalias
# autoloading does not apply: this service is what loads it.
CARD_LIB=""
for _cand in "${SRC_DIR}/mz0380-card-lib.sh" "${SRC_DIR}/scripts/mz0380-card-lib.sh" \
             /usr/lib/mz0380/mz0380-card-lib.sh; do
    if [[ -f "$_cand" ]]; then
        CARD_LIB="$_cand"
        break
    fi
done
if [[ -z "$CARD_LIB" ]]; then
    log "ERROR: mz0380-card-lib.sh not found in ${SRC_DIR}/scripts — re-run the installer."
    exit 1
fi
# shellcheck source=/dev/null
source "$CARD_LIB"

if ! mz0380_card_present; then
    log "No Elgato 4K60 Pro MK.1 (12ab:0371) found — module built but not loaded."
    log "=== MZ0380 boot-time build completed ==="
    exit 0
fi

if ! mz0380_iommu_ok; then
    log "ERROR: IOMMU DMA translation is not active (type: $(mz0380_iommu_type)); not loading mz0380."
    mz0380_iommu_hint | while IFS= read -r line; do log "  $line"; done
    exit 1
fi

for dep in videodev videobuf2-common videobuf2-v4l2 videobuf2-vmalloc snd-pcm; do
    modprobe "$dep" 2>/dev/null || log "WARNING: Failed to load dependency: $dep"
done

# insmod ignores modprobe.d, so pass the options mz0380-cli persists there
# (e.g. `options mz0380 dyndbg=+p` from --debug) by hand.
PARAMS_FILE="/etc/modprobe.d/mz0380-params.conf"
MOD_ARGS=()
if [[ -f "$PARAMS_FILE" ]]; then
    while read -r _kw _mod _rest; do
        [[ "$_kw" == "options" && "$_mod" == "$DRV_NAME" && -n "$_rest" ]] || continue
        read -r -a _opts <<< "$_rest"
        MOD_ARGS+=("${_opts[@]}")
    done < "$PARAMS_FILE"
    [[ ${#MOD_ARGS[@]} -gt 0 ]] && log "Module options from $PARAMS_FILE: ${MOD_ARGS[*]}"
fi

LOADED=false
for attempt in 1 2 3; do
    if lsmod | grep -q "^${DRV_NAME}[[:space:]]"; then
        LOADED=true
        break
    fi
    if insmod_err=$(insmod "$BUILT_MOD" "${MOD_ARGS[@]}" 2>&1); then
        LOADED=true
        break
    fi
    [[ -n "$insmod_err" ]] && log "insmod error: $insmod_err"
    log "insmod attempt $attempt failed, retrying in ${attempt}s..."
    sleep "$attempt"
done

if [[ "$LOADED" == "true" ]]; then
    log "Driver loaded successfully."
    dmesg 2>/dev/null | grep "mz0380" | tail -n 8 >> "$LOG_FILE" || true
else
    log "ERROR: Failed to load driver module after 3 attempts."
    log "Recent kernel messages:"
    dmesg | tail -15 >> "$LOG_FILE"
    exit 1
fi

log "=== MZ0380 boot-time build completed ==="
