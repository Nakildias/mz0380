#!/bin/bash
# Copyright (c) 2025-2026 Nakildias <nakildiaspro@gmail.com>
# Shared DKMS helpers for mz0380 packaging, CLI, and installer scripts.

MZ0380_DRV_NAME="${MZ0380_DRV_NAME:-mz0380}"

# Convert version file format (YYYY.MM.DD-REV) to DKMS format (YYYY.MM.DD.REV).
mz0380_version_to_dkms() {
    local ver="${1//[[:space:]]/}"
    if [[ "$ver" == *-* ]]; then
        printf '%s.%s' "${ver%-*}" "${ver##*-}"
    else
        printf '%s' "$ver"
    fi
}

# Remove every DKMS registration, source tree and installed copy of mz0380.ko.
# Only touches mz0380 — never sc0710 or any other module.
mz0380_dkms_cleanup() {
    local ver_item drv="${MZ0380_DRV_NAME}"

    if lsmod | grep -q "^${drv} "; then
        rmmod "$drv" 2>/dev/null || true
    fi

    if command -v dkms >/dev/null 2>&1; then
        for ver_item in $(dkms status 2>/dev/null | awk -F'[:,]' "/^${drv}[\\/,]/ {print \$1}" | tr -d ' '); do
            dkms remove "$ver_item" --all >/dev/null 2>&1 || \
                rm -rf "/var/lib/dkms/$(echo "$ver_item" | tr ',' '/')" 2>/dev/null
        done
    fi
    rm -rf "/var/lib/dkms/${drv:?}" 2>/dev/null || true
    rm -rf "/usr/src/${drv:?}-"*

    find /usr/lib/modules -path "*/updates/dkms/${drv}.ko*" -delete 2>/dev/null || true
    find /usr/lib/modules -path "*/kernel/drivers/media/pci/${drv}.ko*" -delete 2>/dev/null || true
    depmod -a >/dev/null 2>&1 || true
}

mz0380_dkms_installed_src_version() {
    local dir drv="${MZ0380_DRV_NAME}"

    for dir in /usr/src/${drv}-*; do
        [[ -d "$dir" ]] || continue
        basename "$dir"
        return 0
    done
    return 1
}

mz0380_dkms_ensure_installed() {
    local src_name dkms_ver kver dir drv="${MZ0380_DRV_NAME}"

    src_name=$(mz0380_dkms_installed_src_version) || return 0
    dkms_ver="${src_name#${drv}-}"

    for dir in /usr/lib/modules/*/; do
        [[ -d "$dir" ]] || continue
        kver=$(basename "$dir")
        [[ -f "${dir}build/Makefile" ]] || continue

        if ! dkms status "${drv}/${dkms_ver}" 2>/dev/null | grep -q ", ${kver}, .*installed"; then
            dkms install -m "$drv" -v "$dkms_ver" -k "$kver" --force >/dev/null 2>&1 || true
        fi
    done

    depmod -a >/dev/null 2>&1 || true
}
