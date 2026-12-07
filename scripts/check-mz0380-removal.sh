#!/usr/bin/env bash
# Copyright (c) 2025-2026 Nakildias <nakildiaspro@gmail.com>
# SPDX-License-Identifier: GPL-2.0-only
#
# MZ0380 Removal Verification Script
#
# Checks whether the driver, CLI, GUI, services, audio configuration and
# related install artifacts are still present on the system. Does not require
# cloning the repository or root.
#
# Usage:
#   bash check-mz0380-removal.sh
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/Nakildias/mz0380/main/scripts/check-mz0380-removal.sh)"

set -uo pipefail

DRV_NAME="mz0380"
KERNEL_VER="$(uname -r)"

GREEN='\033[0;32m'
RED='\033[0;31m'
BLUE='\033[1;34m'
BOLD='\033[1m'
NC='\033[0m'

TRACE_COUNT=0

trace_found() {
    local label="$1"
    local detail="${2:-}"
    TRACE_COUNT=$((TRACE_COUNT + 1))
    echo -e "  ${RED}●${NC} ${label}"
    [[ -n "$detail" ]] && echo -e "    ${detail}"
}

trace_clear() {
    local label="$1"
    echo -e "  ${GREEN}●${NC} ${label}"
}

section() {
    echo ""
    echo -e "${BLUE}::${NC} ${BOLD}$1${NC}"
}

check_path() {
    local label="$1" path="$2"
    if [[ -e "$path" || -L "$path" ]]; then
        trace_found "$label" "$path"
    else
        trace_clear "Not present: $path"
    fi
}

echo -e "${BOLD}MZ0380 Removal Check${NC}"
echo -e "Kernel: ${KERNEL_VER}"
echo -e "Date:   $(date)"

# --- Runtime state ---
section "Kernel module"

if lsmod 2>/dev/null | grep -q "^${DRV_NAME}[[:space:]]"; then
    refs=$(awk -v m="$DRV_NAME" '$1 == m {print $3}' /proc/modules 2>/dev/null || echo "?")
    trace_found "Module is loaded in kernel" "Reference count: ${refs}"
else
    trace_clear "Module is not loaded"
fi

if [[ -d "/sys/module/${DRV_NAME}" ]]; then
    trace_found "Sysfs module directory exists" "/sys/module/${DRV_NAME}"
else
    trace_clear "No /sys/module/${DRV_NAME}"
fi

if modinfo "$DRV_NAME" &>/dev/null; then
    modpath=$(modinfo -n "$DRV_NAME" 2>/dev/null || echo unknown)
    trace_found "Module is registered with the kernel" "$modpath"
else
    trace_clear "modinfo ${DRV_NAME} not available"
fi

# --- Module files on disk ---
section "Module files"

found_ko=false
while IFS= read -r ko; do
    found_ko=true
    trace_found "Kernel module file on disk" "$ko"
done < <(find "/lib/modules/${KERNEL_VER}" \( -name "${DRV_NAME}.ko" -o -name "${DRV_NAME}.ko.*" \) 2>/dev/null || true)

if [[ "$found_ko" == "false" ]]; then
    trace_clear "No ${DRV_NAME}.ko under /lib/modules/${KERNEL_VER}"
fi

# --- DKMS / source trees ---
section "DKMS and source"

if command -v dkms &>/dev/null && dkms status 2>/dev/null | grep -q "^${DRV_NAME}[/,]"; then
    while IFS= read -r line; do
        [[ -n "$line" ]] && trace_found "DKMS registration" "$line"
    done < <(dkms status 2>/dev/null | grep "^${DRV_NAME}[/,]" || true)
else
    trace_clear "No DKMS registration for ${DRV_NAME}"
fi

if compgen -G "/usr/src/${DRV_NAME}-*" >/dev/null; then
    for src in /usr/src/${DRV_NAME}-*; do
        [[ -e "$src" ]] && trace_found "Driver source tree" "$src"
    done
else
    trace_clear "No /usr/src/${DRV_NAME}-*"
fi

if [[ -d "/var/lib/dkms/${DRV_NAME}" ]]; then
    trace_found "DKMS state directory" "/var/lib/dkms/${DRV_NAME}"
else
    trace_clear "No /var/lib/dkms/${DRV_NAME}"
fi

# --- CLI, GUI and install files ---
section "CLI, GUI and install files"

for bin_path in /usr/bin/mz0380-cli /usr/local/bin/mz0380-cli \
                /usr/bin/mz0380-gui /usr/local/bin/mz0380-gui; do
    if [[ -e "$bin_path" ]]; then
        trace_found "Utility installed" "$bin_path"
    fi
done
if ! command -v mz0380-cli &>/dev/null && ! command -v mz0380-gui &>/dev/null; then
    trace_clear "mz0380-cli / mz0380-gui not installed"
fi

# Aliases are shared with sc0710: only report the ones that point at mz0380.
alias_traces=false
for alias_path in /usr/bin/capture-card-cli /usr/local/bin/capture-card-cli \
                  /usr/bin/capture-card-gui /usr/local/bin/capture-card-gui; do
    if [[ -L "$alias_path" ]] && [[ "$(basename "$(readlink "$alias_path")")" == mz0380-* ]]; then
        alias_traces=true
        trace_found "Alias still points to mz0380" "$alias_path -> $(readlink "$alias_path")"
    fi
done
[[ "$alias_traces" == "false" ]] && trace_clear "No capture-card-* alias pointing to mz0380"

desktop_traces=false
for user_home in /home/* /root; do
    desktop_file="${user_home}/.local/share/applications/mz0380-gui.desktop"
    if [[ -f "$desktop_file" ]]; then
        desktop_traces=true
        trace_found "Desktop launcher present" "$desktop_file"
    fi
done
[[ "$desktop_traces" == "false" ]] && trace_clear "No mz0380-gui.desktop launcher found"

if command -v pacman &>/dev/null; then
    aur_pkg_found=false
    for pkg in mz0380-dkms-git mz0380-dkms; do
        if pacman -Q "$pkg" &>/dev/null; then
            aur_pkg_found=true
            trace_found "AUR package still installed" "$(pacman -Q "$pkg")"
        fi
    done
    [[ "$aur_pkg_found" == "false" ]] && trace_clear "No mz0380 AUR package installed"
fi

if [[ -d "/usr/lib/mz0380" ]]; then
    trace_found "Helper script directory" "/usr/lib/mz0380"
else
    trace_clear "No /usr/lib/mz0380"
fi

if [[ -L "/var/lib/mz0380" ]]; then
    trace_found "Install directory symlink (SteamOS)" "/var/lib/mz0380 -> $(readlink /var/lib/mz0380)"
elif [[ -d "/var/lib/mz0380" ]]; then
    trace_found "Atomic install directory" "/var/lib/mz0380"
else
    trace_clear "No /var/lib/mz0380"
fi

# SteamOS keeps the driver tree on /home so it survives A/B system updates.
if [[ -d "/home/mz0380" ]]; then
    trace_found "SteamOS persistent driver tree" "/home/mz0380"
else
    trace_clear "No /home/mz0380"
fi

# --- Audio configuration ---
section "Audio configuration"

check_path "udev rule present" /etc/udev/rules.d/90-mz0380.rules
check_path "Lib udev rule present (package)" /usr/lib/udev/rules.d/90-mz0380.rules
check_path "PipeWire profile set present" /usr/share/alsa-card-profile/mixer/profile-sets/mz0380-hdmi.conf
check_path "PipeWire profile set present (atomic/SteamOS)" /etc/alsa-card-profile/mixer/profile-sets/mz0380-hdmi.conf
check_path "PulseAudio profile set present" /usr/share/pulseaudio/alsa-mixer/profile-sets/mz0380-hdmi.conf

# --- systemd services ---
section "systemd services"

unit="mz0380-build.service"
if [[ -f "/etc/systemd/system/${unit}" ]]; then
    trace_found "Unit file present" "/etc/systemd/system/${unit}"
elif systemctl list-unit-files --no-legend "${unit}" 2>/dev/null | grep -q "^${unit}"; then
    state=$(systemctl is-enabled "${unit}" 2>/dev/null || echo "not-found")
    trace_found "systemd unit registered" "${unit} (${state})"
else
    trace_clear "No mz0380 systemd units found"
fi

# --- boot / modprobe config ---
section "Boot configuration"

for conf in \
    "/etc/modules-load.d/${DRV_NAME}.conf" \
    "/etc/modprobe.d/${DRV_NAME}.conf" \
    "/etc/modprobe.d/${DRV_NAME}-params.conf"; do
    check_path "Configuration file present" "$conf"
done

# --- logs ---
section "Logs"

check_path "Install log present" /var/log/mz0380-install.log
if [[ -d "/var/log/mz0380" ]]; then
    log_count=$(find /var/log/mz0380 -type f 2>/dev/null | wc -l)
    trace_found "Log directory present" "/var/log/mz0380 (${log_count} file(s))"
else
    trace_clear "No /var/log/mz0380"
fi

# --- Summary ---
echo ""
echo -e "${BOLD}Summary${NC}"

if [[ "$TRACE_COUNT" -eq 0 ]]; then
    echo -e "${GREEN}[CLEAN]${NC} No driver, CLI, GUI, service, audio, or install traces detected."
    exit 0
fi

echo -e "${RED}[TRACES FOUND]${NC} ${TRACE_COUNT} remnant(s) detected."
echo ""
echo -e "If removal was intentional, try:"
echo -e "  ${BOLD}sudo mz0380-cli --remove${NC}   (if the CLI is still installed)"
echo -e "  ${BOLD}yay -R mz0380-dkms-git${NC}     (AUR package)"
echo -e "  Or remove any paths listed above manually, then run this script again."
exit 1
