#!/bin/bash
# Copyright (c) 2025-2026 Nakildias <nakildiaspro@gmail.com>
# SPDX-License-Identifier: GPL-2.0-only
#
# Complete removal of everything install-mz0380.sh can install, on standard
# distros (DKMS or manual build), Fedora Atomic and SteamOS.
#
# Usage (as root):
#   source mz0380-uninstall-lib.sh
#   mz0380_remove_all
#
# Called by `mz0380-cli --remove` for non-AUR installs. Idempotent and quiet:
# missing files are not errors. Files owned by a pacman package (AUR install)
# are left alone; remove those with pacman.
#
# The caller should unload the module first (PipeWire-aware); this only tries
# a plain rmmod and never forces it.

MZ0380_UNINSTALL_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)"

# Source a sibling helper from this file's directory, /usr/lib/mz0380 or the
# atomic/SteamOS source tree.
_mz0380_uninstall_source() {
    local name="$1" cand
    for cand in "${MZ0380_UNINSTALL_LIB_DIR}/${name}" \
                "/usr/lib/mz0380/${name}" \
                "/var/lib/mz0380/${name}" \
                "/var/lib/mz0380/scripts/${name}" \
                "/home/mz0380/${name}" \
                "/home/mz0380/scripts/${name}"; do
        if [[ -f "$cand" ]]; then
            # shellcheck source=/dev/null
            source "$cand"
            return 0
        fi
    done
    return 1
}

# True when a pacman package owns the path (AUR install): leave it alone.
_mz0380_package_owned() {
    command -v pacman >/dev/null 2>&1 || return 1
    pacman -Qqo "$1" >/dev/null 2>&1
}

_mz0380_remove_file() {
    local path="$1"
    [[ -e "$path" || -L "$path" ]] || return 0
    _mz0380_package_owned "$path" && return 0
    rm -f "$path" 2>/dev/null || true
}

# Remove an alias symlink only when it points at an mz0380 binary (or at
# nothing that exists any more and was ours). Aliases owned by sc0710 stay.
_mz0380_remove_alias() {
    local alias_path="$1" target
    [[ -L "$alias_path" ]] || return 0
    target="$(readlink "$alias_path")"
    [[ "$(basename "$target")" == mz0380-* ]] || return 0
    _mz0380_remove_file "$alias_path"
}

mz0380_remove_all() {
    local steamos=false home

    # --- SteamOS: the rootfs must be writable for /etc and /usr/local -------
    if _mz0380_uninstall_source mz0380-steamos-lib.sh && mz0380_is_steamos; then
        steamos=true
        mz0380_steamos_unlock || true
    fi

    # --- Module ---------------------------------------------------------------
    if lsmod 2>/dev/null | grep -q "^mz0380[[:space:]]"; then
        rmmod mz0380 2>/dev/null || true
    fi

    # --- Boot-time build service (atomic / SteamOS) ---------------------------
    if [[ -f /etc/systemd/system/mz0380-build.service ]] || \
       systemctl list-unit-files --no-legend mz0380-build.service 2>/dev/null | grep -q "^mz0380-build.service"; then
        systemctl stop mz0380-build.service >/dev/null 2>&1 || true
        systemctl disable mz0380-build.service >/dev/null 2>&1 || true
    fi
    rm -f /etc/systemd/system/mz0380-build.service
    systemctl daemon-reload >/dev/null 2>&1 || true

    # --- DKMS and installed module files (standard distros) -------------------
    if ! _mz0380_package_owned /usr/lib/mz0380/mz0380-dkms-lib.sh; then
        if _mz0380_uninstall_source mz0380-dkms-lib.sh && declare -F mz0380_dkms_cleanup >/dev/null; then
            mz0380_dkms_cleanup
        else
            if command -v dkms >/dev/null 2>&1; then
                local ver_item
                for ver_item in $(dkms status 2>/dev/null | awk -F'[:,]' '/^mz0380[\/,]/ {print $1}' | tr -d ' '); do
                    dkms remove "$ver_item" --all >/dev/null 2>&1 || true
                done
            fi
            rm -rf /var/lib/dkms/mz0380 /usr/src/mz0380-*
            find /usr/lib/modules -path "*/updates/dkms/mz0380.ko*" -delete 2>/dev/null || true
            find /usr/lib/modules -path "*/kernel/drivers/media/pci/mz0380.ko*" -delete 2>/dev/null || true
        fi
    fi

    # --- Source trees (atomic: /var/lib/mz0380, SteamOS: /home/mz0380) --------
    if [[ -L /var/lib/mz0380 ]]; then
        rm -f /var/lib/mz0380
    elif [[ -d /var/lib/mz0380 ]]; then
        rm -rf /var/lib/mz0380
    fi
    if [[ -d /home/mz0380 ]]; then
        rm -rf /home/mz0380
    fi

    # --- Helper directory -----------------------------------------------------
    local helper
    for helper in mz0380-card-lib.sh mz0380-dkms-lib.sh mz0380-dkms-make.sh \
                  mz0380-dkms-ensure.sh mz0380-uninstall-lib.sh mz0380-steamos-lib.sh; do
        _mz0380_remove_file "/usr/lib/mz0380/${helper}"
    done
    rmdir /usr/lib/mz0380 2>/dev/null || true

    # --- CLI, GUI, aliases, desktop launchers ---------------------------------
    _mz0380_remove_alias /usr/local/bin/capture-card-cli
    _mz0380_remove_alias /usr/local/bin/capture-card-gui
    _mz0380_remove_file /usr/local/bin/mz0380-cli
    _mz0380_remove_file /usr/local/bin/mz0380-gui

    for home in /home/* /root; do
        [[ -d "$home" ]] || continue
        rm -f "${home}/.local/share/applications/mz0380-gui.desktop" 2>/dev/null || true
    done

    # --- udev rule and audio profiles -----------------------------------------
    _mz0380_remove_file /etc/udev/rules.d/90-mz0380.rules
    _mz0380_remove_file /usr/share/alsa-card-profile/mixer/profile-sets/mz0380-hdmi.conf
    _mz0380_remove_file /usr/share/pulseaudio/alsa-mixer/profile-sets/mz0380-hdmi.conf
    _mz0380_remove_file /etc/alsa-card-profile/mixer/profile-sets/mz0380-hdmi.conf
    rmdir /etc/alsa-card-profile/mixer/profile-sets /etc/alsa-card-profile/mixer \
          /etc/alsa-card-profile 2>/dev/null || true

    # --- Boot config: mz0380-cli --debug writes mz0380-params.conf; the others
    #     only exist from manual setups (the installer writes none) -----------
    rm -f /etc/modules-load.d/mz0380.conf /etc/modprobe.d/mz0380.conf \
          /etc/modprobe.d/mz0380-params.conf

    # --- Logs -----------------------------------------------------------------
    rm -f /var/log/mz0380-install.log
    rm -rf /var/log/mz0380

    depmod -a >/dev/null 2>&1 || true
    udevadm control --reload >/dev/null 2>&1 || true

    if [[ "$steamos" == "true" ]]; then
        mz0380_steamos_relock || true
    fi
    return 0
}
