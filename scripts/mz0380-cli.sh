#!/usr/bin/env bash
# Copyright (c) 2025-2026 Nakildias <nakildiaspro@gmail.com>
# SPDX-License-Identifier: GPL-2.0-or-later
#
# MZ0380 Control Utility (Elgato 4K60 Pro MK.1) - Unified for Atomic and
# Non-Atomic distros. Detects distro type at runtime and branches accordingly.
# Also installed as capture-card-cli (symlink).

# --- Configuration ---
VERSION_URL="https://raw.githubusercontent.com/Nakildias/mz0380/main/version"
TARBALL_URL="https://github.com/Nakildias/mz0380/archive/refs/heads/main.tar.gz"
INSTALL_URL="https://raw.githubusercontent.com/Nakildias/mz0380/main/scripts/install-mz0380.sh"
REMOVAL_CHECK_URL="https://raw.githubusercontent.com/Nakildias/mz0380/main/scripts/check-mz0380-removal.sh"
DRV_NAME="mz0380"
CLI_NAME="mz0380-cli"
CARD_LABEL="Elgato 4K60 Pro MK.1"
PARAMS_CONF="/etc/modprobe.d/${DRV_NAME}-params.conf"
# Modules mz0380 depends on (modinfo -F depends); insmod does not pull them in.
MZ0380_DEPS=(videodev videobuf2-common videobuf2-v4l2 videobuf2-vmalloc snd snd-pcm)

# --- Colors ---
GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
BLUE='\033[1;34m'
BOLD='\033[1m'
NC='\033[0m'

MZ0380_CLI_SELF="$(readlink -f "${BASH_SOURCE[0]:-$0}" 2>/dev/null || echo "$0")"
MZ0380_CLI_DIR="$(dirname "$MZ0380_CLI_SELF")"

# --- Driver Manager GUI (run as the invoking user, NOT root) ---
# Handled before auto-elevation: Qt needs the user's display session.
if [[ "$1" == "-g" || "$1" == "--gui" ]]; then
    _gui_name="mz0380-gui"
    _gui_label="Driver Manager"
    # A .desktop launch has no controlling terminal, so a plain "echo; exit 1"
    # is invisible. Surface every early failure as a desktop notification too.
    _gui_notify_fail() {
        command -v notify-send >/dev/null 2>&1 && \
            notify-send -u critical "MZ0380 ${_gui_label}" "$1" 2>/dev/null
        return 0
    }

    _GUI=""
    for _p in \
        "$MZ0380_CLI_DIR/${_gui_name}" \
        "$MZ0380_CLI_DIR/../scripts/${_gui_name}" \
        "/usr/local/bin/${_gui_name}" \
        "/usr/lib/mz0380/${_gui_name}" \
        "/usr/bin/${_gui_name}"; do
        [[ -f "$_p" ]] && { _GUI="$(readlink -f "$_p")"; break; }
    done
    if [[ -z "$_GUI" ]]; then
        echo -e "${RED}[ERROR]${NC} ${_gui_name} not found. Reinstall the driver package."
        _gui_notify_fail "${_gui_name} not found. Reinstall the driver package."
        exit 1
    fi
    if ! lsmod | grep -q "^${DRV_NAME} "; then
        echo -e "${YELLOW}[WARN]${NC} Driver not loaded — run ${BOLD}${CLI_NAME} --load${NC} first, or the GUI will show no card."
    fi
    if ! python3 -c 'import PySide6' 2>/dev/null && ! python3 -c 'import PyQt6' 2>/dev/null; then
        echo -e "${YELLOW}[INFO]${NC} The ${_gui_label} GUI needs a Qt binding (PySide6). Install it with:"
        echo -e "    Arch/SteamOS: ${BOLD}sudo pacman -S pyside6${NC}"
        echo -e "    Fedora:       ${BOLD}sudo dnf install python3-pyside6${NC} (or rpm-ostree install, then reboot)"
        echo -e "    Debian:       ${BOLD}sudo apt install python3-pyside6.qtcore python3-pyside6.qtgui python3-pyside6.qtwidgets${NC}"
        _gui_notify_fail "Needs a Qt binding (PySide6). Run: sudo pacman -S pyside6 (see terminal / ${CLI_NAME} --gui for other distros)."
        exit 1
    fi
    # Privileged actions elevate per-action via pkexec, so the desktop's polkit
    # agent prompts as needed. Only without pkexec do we prime a sudo ticket,
    # which needs a terminal to prompt in.
    if [[ $EUID -ne 0 ]] && ! command -v pkexec >/dev/null 2>&1; then
        if ! sudo -v; then
            echo -e "${RED}[ERROR]${NC} sudo authentication required for ${_gui_label}."
            _gui_notify_fail "sudo authentication required, and no terminal is attached to prompt in."
            exit 1
        fi
    fi
    exec python3 "$_GUI"
fi

# --- Auto-elevate to root ---
if [[ $EUID -ne 0 ]]; then
    exec sudo MZ0380_INVOKE_USER="$USER" "$0" "$@"
fi
# The GUI runs us through pkexec, which sets PKEXEC_UID instead of SUDO_USER.
if [[ -z "${MZ0380_INVOKE_USER:-}" && -z "${SUDO_USER:-}" && -n "${PKEXEC_UID:-}" ]]; then
    MZ0380_INVOKE_USER="$(id -nu "$PKEXEC_UID" 2>/dev/null || true)"
fi
DUMP_USER="${MZ0380_INVOKE_USER:-${SUDO_USER:-root}}"

# No terminal (GUI via pkexec, .desktop launch): never wait for input.
INTERACTIVE=false
[[ -t 0 ]] && INTERACTIVE=true

# --- Helper library lookup ---
# Same file can live in $MZ0380_LIB_DIR (set by the Nix wrapper), next to the
# CLI (repo checkout), in /usr/lib/mz0380 (DKMS installs and AUR), in the
# atomic source tree, or in a DKMS source dir.
mz0380_find_lib() {
    local name="$1" p d
    for p in \
        ${MZ0380_LIB_DIR:+"$MZ0380_LIB_DIR/$name"} \
        "$MZ0380_CLI_DIR/$name" \
        "$MZ0380_CLI_DIR/../scripts/$name" \
        "/usr/lib/mz0380/$name" \
        "/var/lib/mz0380/$name" \
        "/var/lib/mz0380/scripts/$name" \
        "/home/mz0380/$name" \
        "/home/mz0380/scripts/$name"; do
        [[ -f "$p" ]] && { printf '%s\n' "$p"; return 0; }
    done
    for d in /usr/src/${DRV_NAME}-*; do
        [[ -f "$d/scripts/$name" ]] && { printf '%s\n' "$d/scripts/$name"; return 0; }
    done
    return 1
}

CARD_LIB_OK=false
if _card_lib=$(mz0380_find_lib mz0380-card-lib.sh); then
    # shellcheck source=/dev/null
    source "$_card_lib" && CARD_LIB_OK=true
fi

require_card_lib() {
    [[ "$CARD_LIB_OK" == "true" ]] && return 0
    echo -e "${RED}[ERROR]${NC} mz0380-card-lib.sh not found. Reinstall the driver:"
    echo -e "  sudo bash -c \"\$(curl -fsSL ${INSTALL_URL})\""
    exit 1
}

# --- SteamOS support ---
# SteamOS is immutable like Bazzite but locks / behind `steamos-readonly`, so
# every write to /etc, /usr/local or /lib/modules needs an unlock first. The
# helper library also knows where the persistent source tree lives.
IS_STEAMOS=false
for _steamos_lib in ${MZ0380_LIB_DIR:+"$MZ0380_LIB_DIR/mz0380-steamos-lib.sh"} \
                    /home/mz0380/mz0380-steamos-lib.sh \
                    /var/lib/mz0380/mz0380-steamos-lib.sh \
                    /usr/lib/mz0380/mz0380-steamos-lib.sh \
                    "$MZ0380_CLI_DIR/mz0380-steamos-lib.sh"; do
    if [[ -f "$_steamos_lib" ]]; then
        # shellcheck source=/dev/null
        source "$_steamos_lib"
        mz0380_is_steamos && IS_STEAMOS=true
        break
    fi
done

is_steamos() {
    [[ "$IS_STEAMOS" == "true" ]]
}

# Banner suffix: "SteamOS Edition" / "Atomic Edition" / "".
mz0380_edition_label() {
    if is_steamos; then
        printf ' (SteamOS Edition)'
    elif [[ -f /run/ostree-booted ]] || command -v rpm-ostree &>/dev/null; then
        printf ' (Atomic Edition)'
    fi
}

# Unlock the rootfs for the current command and re-lock it on exit. Idempotent
# and a no-op off SteamOS, so write sites can just call it.
STEAMOS_RW_ACTIVE=false
steamos_rw() {
    is_steamos || return 0
    [[ "$STEAMOS_RW_ACTIVE" == "true" ]] && return 0
    if ! mz0380_steamos_unlock; then
        echo -e "${RED}[ERROR]${NC} Could not unlock the SteamOS rootfs."
        echo -e "  Run ${BOLD}sudo steamos-readonly disable${NC} and try again."
        return 1
    fi
    STEAMOS_RW_ACTIVE=true
    trap 'mz0380_steamos_relock' EXIT
    return 0
}

# --- Detect atomic distro ---
# SteamOS counts as atomic here: same immutable layout (source tree rebuilt at
# boot, module insmod'ed from it) even though the package manager differs.
is_atomic() {
    [[ -f /run/ostree-booted ]] && return 0
    command -v rpm-ostree &>/dev/null && return 0
    is_steamos
}

# --- Resolve version and paths ---
if is_atomic; then
    IS_ATOMIC=true
    SRC_DIR="/var/lib/mz0380"
    DKMS_SRC=""
    # SteamOS: /var is an A/B partition, so the compat symlink can be missing
    # after an OS update even though the source tree in /home survived.
    if is_steamos && [[ ! -e "$SRC_DIR" && -d "$MZ0380_STEAMOS_HOME" ]]; then
        mz0380_steamos_ensure_layout 2>/dev/null || SRC_DIR="$MZ0380_STEAMOS_HOME"
    fi
    if [[ -f "$SRC_DIR/version" ]]; then
        CURRENT_VERSION="$(tr -d '[:space:]' < "$SRC_DIR/version")"
    else
        CURRENT_VERSION="$(curl -fsSL "$VERSION_URL" 2>/dev/null | tr -d '[:space:]')"
    fi
else
    IS_ATOMIC=false
    SRC_DIR=""
    DKMS_SRC=""
    for d in /usr/src/${DRV_NAME}-*; do
        [[ -d "$d" ]] && DKMS_SRC="$d" && break
    done
    if [[ -n "$DKMS_SRC" && -f "$DKMS_SRC/version" ]]; then
        CURRENT_VERSION="$(tr -d '[:space:]' < "$DKMS_SRC/version")"
    else
        CURRENT_VERSION="$(curl -fsSL "$VERSION_URL" 2>/dev/null | tr -d '[:space:]')"
    fi
fi

# --- Module / device helpers ---
mz0380_module_loaded() {
    lsmod | grep -q "^${DRV_NAME}[[:space:]]"
}

# The card's V4L2 node, by the name the driver registers.
mz0380_video_node() {
    local n name
    for n in /sys/class/video4linux/video*; do
        [[ -f "$n/name" ]] || continue
        name=$(tr -d '\0' < "$n/name" 2>/dev/null || true)
        if [[ "$name" == "$CARD_LABEL" ]]; then
            printf '/dev/%s\n' "$(basename "$n")"
            return 0
        fi
    done
    return 1
}

# The card's ALSA card number, from /proc/asound/cards.
mz0380_alsa_card() {
    awk -v label="$CARD_LABEL" '$1 ~ /^[0-9]+$/ && index($0, label) {print $1; exit}' /proc/asound/cards 2>/dev/null
}

# Device nodes that belong to THIS driver only (never other webcams or sound
# cards: their holders are unrelated apps / the desktop's audio stack).
mz0380_device_nodes() {
    local v n
    for v in /sys/class/video4linux/video*; do
        [[ -e "$v" ]] || continue
        if [[ "$(readlink "$v/device/driver" 2>/dev/null)" == */"$DRV_NAME" ]]; then
            printf '/dev/%s\n' "$(basename "$v")"
        fi
    done
    n=$(mz0380_alsa_card)
    if [[ -n "$n" ]]; then
        for v in /dev/snd/pcmC"$n"D* /dev/snd/controlC"$n"; do
            [[ -e "$v" ]] && printf '%s\n' "$v"
        done
    fi
}

# Kernel log helpers. The card initialises in a worker after probe, so the
# outcome of a load only shows up in the log a second or two later.
mz0380_kmsg_mark() {
    dmesg 2>/dev/null | wc -l
}

mz0380_kmsg_since() {
    local mark="$1"
    dmesg 2>/dev/null | tail -n +"$(( mark + 1 ))" | grep -E "${DRV_NAME}" || true
}

mz0380_last_signal_line() {
    dmesg 2>/dev/null | grep -E "${DRV_NAME} .*(signal: |signal changed)" | tail -1
}

# Options persisted by --debug, also applied to insmod on atomic installs
# (insmod does not read /etc/modprobe.d).
mz0380_cli_load_args() {
    sed -n "s/^options ${DRV_NAME} //p" "$PARAMS_CONF" 2>/dev/null | tr '\n' ' '
}

mz0380_load_deps() {
    local dep
    for dep in "${MZ0380_DEPS[@]}"; do
        modprobe "$dep" 2>/dev/null || true
    done
}

# Load the module: modprobe on DKMS/AUR installs, insmod from the source tree
# on atomic installs.
mz0380_cli_load_module() {
    local ko err
    local -a load_args=()

    mz0380_load_deps
    if [[ "$IS_ATOMIC" == "true" ]]; then
        ko="$SRC_DIR/build/${DRV_NAME}.ko"
        if [[ ! -f "$ko" ]]; then
            echo -e "${RED}[ERROR]${NC} Module not found. Run ${BOLD}${CLI_NAME} --rebuild${NC} first."
            return 1
        fi
        chcon -t modules_object_t "$ko" 2>/dev/null || true
        read -r -a load_args <<< "$(mz0380_cli_load_args)"
        err=$(insmod "$ko" "${load_args[@]}" 2>&1) || {
            [[ -n "$err" ]] && echo "$err" >&2
            echo -e "${RED}[ERROR]${NC} Failed to load driver. Run ${BOLD}${CLI_NAME} --rebuild${NC} if the kernel was updated."
            echo -e "  Check: ${BOLD}journalctl -u mz0380-build.service -b${NC}"
            return 1
        }
        return 0
    fi
    if ! modprobe "$DRV_NAME"; then
        echo -e "${RED}[ERROR]${NC} Failed to load driver."
        return 1
    fi
    return 0
}

# Wait for the card init worker to report, then explain the outcome.
# Returns 0 when the card is ready.
mz0380_cli_report_load() {
    local mark="$1" log="" i node

    for i in $(seq 1 24); do
        log=$(mz0380_kmsg_since "$mark")
        if grep -qE 'ready: |giving up|does not respond|initialisation failed|Refusing to load|no main function|V4L2: ' <<< "$log"; then
            break
        fi
        sleep 0.5
    done

    if [[ -n "$log" ]]; then
        echo -e "${BLUE}::${NC} Kernel log:"
        printf '%s\n' "$log" | sed 's/^/   /'
    fi

    if grep -q 'ready: ' <<< "$log"; then
        node=$(mz0380_video_node || true)
        echo -e "${GREEN}[OK]${NC} Driver loaded, card ready${node:+ (${BOLD}${node}${NC})}."
        return 0
    fi
    if grep -q 'card does not respond (command 1)' <<< "$log"; then
        echo -e "${RED}[ERROR]${NC} The card does not answer."
        echo -e "  The MK.1 does not survive a PCI reset, power state D3 or use by a VM (VFIO)."
        echo -e "  ${BOLD}Shut the PC down completely${NC} (not a reboot), wait a few seconds, then start it again."
        return 1
    fi
    if grep -q 'unsupported firmware' <<< "$log"; then
        echo -e "${RED}[ERROR]${NC} Unsupported card firmware."
        echo -e "  Only firmware ${BOLD}30.85${NC} is supported (installed by Elgato's Windows driver 1.1.0.194)."
        echo -e "  The driver never flashes the card. Update the card's firmware from Windows, then try again."
        return 1
    fi
    if grep -q 'Refusing to load' <<< "$log"; then
        echo -e "${RED}[ERROR]${NC} No IOMMU DMA translation — the driver refused to bind."
        mz0380_iommu_hint | sed 's/^/  /'
        return 1
    fi
    if grep -q 'no main function' <<< "$log"; then
        echo -e "${RED}[ERROR]${NC} Only part of the card was found (no main function, subsystem 1cfa:000b)."
        echo -e "  Found ${BOLD}$(mz0380_function_count)${NC} of 4 PCI functions. Reseat the card and power cycle."
        return 1
    fi
    if grep -qE 'initialisation failed|V4L2: ' <<< "$log"; then
        echo -e "${RED}[ERROR]${NC} Card initialisation failed. Run ${BOLD}${CLI_NAME} --dump${NC} and open an issue."
        return 1
    fi
    if ! mz0380_card_present; then
        echo -e "${YELLOW}[WARNING]${NC} Driver loaded, but no ${CARD_LABEL} (12ab:0371) was found."
        return 1
    fi
    echo -e "${YELLOW}[WARNING]${NC} Driver loaded, but the card has not reported ready yet."
    echo -e "  Check: ${BOLD}sudo dmesg | grep ${DRV_NAME}${NC}"
    return 1
}

# Full load sequence used by --load and --update.
mz0380_cli_load() {
    local mark

    require_card_lib
    if mz0380_card_present && ! mz0380_iommu_ok; then
        echo -e "${RED}[ERROR]${NC} IOMMU DMA translation is not active (type: ${BOLD}$(mz0380_iommu_type)${NC})."
        mz0380_iommu_hint | sed 's/^/  /'
        return 1
    fi
    mark=$(mz0380_kmsg_mark)
    mz0380_cli_load_module || return 1
    mz0380_cli_report_load "$mark"
}

# --- Install method / AUR helpers ---
mz0380_cli_path() {
    printf '%s' "$MZ0380_CLI_SELF"
}

mz0380_dkms_lib_path() {
    mz0380_find_lib mz0380-dkms-lib.sh
}

mz0380_version_to_dkms() {
    local ver="${1//[[:space:]]/}"
    if [[ "$ver" == *-* ]]; then
        printf '%s.%s' "${ver%-*}" "${ver##*-}"
    else
        printf '%s' "$ver"
    fi
}

mz0380_dkms_run_cleanup() {
    local ver_item dkms_lib

    if dkms_lib=$(mz0380_dkms_lib_path); then
        # shellcheck source=/dev/null
        if source "$dkms_lib" && declare -F mz0380_dkms_cleanup >/dev/null 2>&1; then
            mz0380_dkms_cleanup
            return 0
        fi
    fi

    mz0380_module_loaded && rmmod "$DRV_NAME" 2>/dev/null || true
    for ver_item in $(dkms status 2>/dev/null | awk -F'[:,]' "/^${DRV_NAME}/ {print \$1}" | tr -d ' '); do
        dkms remove "$ver_item" --all >/dev/null 2>&1 || \
            rm -rf "/var/lib/dkms/$(echo "$ver_item" | tr ',' '/')" 2>/dev/null
    done
    rmdir "/var/lib/dkms/${DRV_NAME}" 2>/dev/null || true
    rm -rf "/usr/src/${DRV_NAME:?}-"*
    find /usr/lib/modules -path "*/updates/dkms/${DRV_NAME}.ko*" -delete 2>/dev/null || true
    find /usr/lib/modules -path "*/kernel/drivers/media/pci/${DRV_NAME}.ko*" -delete 2>/dev/null || true
    depmod -a >/dev/null 2>&1 || true
}

mz0380_installed_aur_package() {
    local pkg owner

    command -v pacman &>/dev/null || return 1
    for pkg in mz0380-dkms-git mz0380-dkms; do
        pacman -Q "$pkg" &>/dev/null && {
            printf '%s' "$pkg"
            return 0
        }
    done

    if [[ -x /usr/bin/mz0380-cli ]]; then
        owner=$(pacman -Qo /usr/bin/mz0380-cli 2>/dev/null | awk '{print $NF}' || true)
        case "$owner" in
            mz0380-dkms-git|mz0380-dkms)
                printf '%s' "$owner"
                return 0
                ;;
        esac
    fi

    return 1
}

mz0380_detect_aur_helper() {
    local helper

    for helper in yay paru trizen pikaur aura; do
        command -v "$helper" &>/dev/null && {
            printf '%s' "$helper"
            return 0
        }
    done
    command -v pacman &>/dev/null && {
        printf '%s' "pacman"
        return 0
    }
    return 1
}

mz0380_run_as_invoke_user() {
    local user="${MZ0380_INVOKE_USER:-${SUDO_USER:-root}}"

    if [[ -z "$user" || "$user" == root ]]; then
        "$@"
    else
        sudo -u "$user" -H "$@"
    fi
}

mz0380_cli_remove_desktop_launchers() {
    local user home
    for user in $(awk -F: '$3 >= 1000 && $3 < 65000 {print $1}' /etc/passwd); do
        id "$user" >/dev/null 2>&1 || continue
        home=$(getent passwd "$user" | cut -d: -f6)
        [[ -n "$home" ]] || continue
        rm -f "${home}/.local/share/applications/mz0380-gui.desktop" 2>/dev/null || true
    done
}

# State the CLI itself creates (not owned by the AUR package).
mz0380_cli_remove_user_state() {
    rm -f "$PARAMS_CONF"
    rm -rf /var/log/mz0380
    rm -f /var/log/mz0380-install.log
    mz0380_cli_remove_desktop_launchers
}

mz0380_cli_remove_aur_install() {
    local pkg="$1" helper

    helper=$(mz0380_detect_aur_helper) || {
        echo -e "${RED}[ERROR]${NC} No AUR helper or pacman found."
        return 1
    }

    echo -e "${BLUE}[INFO]${NC} AUR install detected. Removing ${BOLD}${pkg}${NC} via ${BOLD}${helper} -R ${pkg}${NC}..."
    mz0380_cli_remove_user_state

    # Without a terminal (GUI) the package manager cannot ask; confirm for it.
    local -a confirm=()
    [[ "$INTERACTIVE" == "true" ]] || confirm=(--noconfirm)

    if [[ "$helper" == pacman || "$INTERACTIVE" != "true" || \
          "$(mz0380_run_as_invoke_user id -u 2>/dev/null)" == 0 ]]; then
        # AUR helpers refuse to run as root and need a terminal for their own
        # sudo prompt; pacman (already root here) does the removal itself.
        pacman -R "${confirm[@]}" "$pkg" || return 1
    else
        mz0380_run_as_invoke_user "$helper" -R "${confirm[@]}" "$pkg" || return 1
    fi

    echo -e "${GREEN}[OK]${NC} ${pkg} removed via ${helper}."
}

mz0380_detect_install_method() {
    local pkg cli_path

    if pkg=$(mz0380_installed_aur_package); then
        printf 'AUR (%s %s)' "$pkg" "$(pacman -Q "$pkg" | awk '{print $2}')"
        return 0
    fi

    if [[ "$IS_ATOMIC" == "true" && -d /var/lib/mz0380 ]]; then
        is_steamos && printf 'GitHub (SteamOS installer)' || printf 'GitHub (atomic installer)'
        return 0
    fi

    if [[ -x /usr/local/bin/mz0380-cli ]]; then
        printf 'GitHub (install-mz0380.sh)'
        return 0
    fi

    cli_path=$(mz0380_cli_path)
    case "$cli_path" in
        /usr/bin/mz0380-cli)
            printf 'AUR (mz0380-dkms-git, package database not found)'
            return 0
            ;;
        /nix/store/*)
            printf 'NixOS module'
            return 0
            ;;
    esac

    printf 'Development (local script: %s)' "$cli_path"
}

# Refresh the installed tools and helper libraries from a new source tree.
# Only files that were installed before are replaced.
mz0380_refresh_installed_tools() {
    local src="$1" f

    for f in mz0380-dkms-lib.sh mz0380-dkms-ensure.sh mz0380-dkms-make.sh \
             mz0380-card-lib.sh mz0380-uninstall-lib.sh mz0380-steamos-lib.sh; do
        if [[ -f "/usr/lib/mz0380/$f" && -f "$src/scripts/$f" ]]; then
            install -m755 "$src/scripts/$f" "/usr/lib/mz0380/$f"
        fi
    done
    if [[ -f /usr/local/bin/mz0380-cli && -f "$src/scripts/mz0380-cli.sh" ]]; then
        install -m755 "$src/scripts/mz0380-cli.sh" /usr/local/bin/mz0380-cli
    fi
    if [[ -f /usr/local/bin/mz0380-gui && -f "$src/scripts/mz0380-gui" ]]; then
        install -m755 "$src/scripts/mz0380-gui" /usr/local/bin/mz0380-gui
    fi
    if [[ -f /etc/udev/rules.d/90-mz0380.rules && -f "$src/config/90-mz0380.rules" ]]; then
        install -m644 "$src/config/90-mz0380.rules" /etc/udev/rules.d/90-mz0380.rules
        udevadm control --reload 2>/dev/null || true
    fi
    for f in /usr/share/alsa-card-profile/mixer/profile-sets/mz0380-hdmi.conf \
             /etc/alsa-card-profile/mixer/profile-sets/mz0380-hdmi.conf \
             /usr/share/pulseaudio/alsa-mixer/profile-sets/mz0380-hdmi.conf; do
        if [[ -f "$f" && -f "$src/config/mz0380-hdmi.conf" ]]; then
            install -m644 "$src/config/mz0380-hdmi.conf" "$f" 2>/dev/null || true
        fi
    done
}

# --- Version Check Function ---
MZ0380_BOX_WIDTH=59
MZ0380_BOX_RULE='═══════════════════════════════════════════════════════════'

mz0380_box_border() {
    local frame="$1" type="$2"
    local left right

    case "$type" in
        top) left='╔'; right='╗' ;;
        mid) left='╠'; right='╣' ;;
        bot) left='╚'; right='╝' ;;
    esac
    printf '%b%s%s%s%b\n' "$frame" "$left" "$MZ0380_BOX_RULE" "$right" "$NC"
}

mz0380_box_line() {
    local frame="$1" plain="$2" rendered="${3:-$2}"
    local pad=$(( MZ0380_BOX_WIDTH - ${#plain} ))

    (( pad < 0 )) && pad=0
    printf '%b║%b%*s%b║%b\n' "$frame" "$rendered" "$pad" "" "$frame" "$NC"
}

mz0380_version_state() {
    local local_ver="$1" remote_ver="$2"

    [[ -z "$local_ver" || -z "$remote_ver" ]] && { echo "unknown"; return; }
    [[ "$local_ver" == "$remote_ver" ]] && { echo "current"; return; }
    if [[ "$(printf '%s\n' "$local_ver" "$remote_ver" | sort -V | head -1)" == "$local_ver" ]]; then
        echo "behind"
    else
        echo "ahead"
    fi
}

check_version() {
    local REMOTE_VERSION state
    REMOTE_VERSION=$(curl -fsSL "$VERSION_URL" 2>/dev/null | tr -d '[:space:]')
    [[ -z "$REMOTE_VERSION" ]] && return 0

    state=$(mz0380_version_state "$CURRENT_VERSION" "$REMOTE_VERSION")

    case "$state" in
        behind)
            echo ""
            mz0380_box_border "$YELLOW" top
            mz0380_box_line "$YELLOW" "   UPDATE AVAILABLE"
            mz0380_box_border "$YELLOW" mid
            mz0380_box_line "$YELLOW" "  Current: ${CURRENT_VERSION}" "  Current: ${RED}${CURRENT_VERSION}${NC}"
            mz0380_box_line "$YELLOW" "  Latest:  ${REMOTE_VERSION}" "  Latest:  ${GREEN}${REMOTE_VERSION}${NC}"
            mz0380_box_border "$YELLOW" mid
            mz0380_box_line "$YELLOW" "  Run mz0380-cli -U or mz0380-cli --update to update" "  Run ${BOLD}mz0380-cli -U${NC} or ${BOLD}mz0380-cli --update${NC} to update"
            mz0380_box_border "$YELLOW" bot
            echo ""
            ;;
        ahead)
            echo ""
            mz0380_box_border "$BLUE" top
            mz0380_box_line "$BLUE" "   PRE-RELEASE"
            mz0380_box_border "$BLUE" mid
            mz0380_box_line "$BLUE" "  Installed: ${CURRENT_VERSION} (newer than published)" "  Installed: ${GREEN}${CURRENT_VERSION}${NC} (newer than published)"
            mz0380_box_line "$BLUE" "  Published: ${REMOTE_VERSION}" "  Published: ${BOLD}${REMOTE_VERSION}${NC}"
            mz0380_box_border "$BLUE" mid
            mz0380_box_line "$BLUE" "  You are running a pre-release build. No update needed."
            mz0380_box_border "$BLUE" bot
            echo ""
            ;;
    esac
}

# --- Debug Dump Helpers ---
resolve_dump_desktop() {
    local home uid desktop
    if [[ "$DUMP_USER" == "root" ]]; then
        DUMP_DESKTOP="/root/Desktop"
    else
        home=$(getent passwd "$DUMP_USER" 2>/dev/null | cut -d: -f6)
        uid=$(id -u "$DUMP_USER" 2>/dev/null || echo "")
        if [[ -n "$uid" && -d "/run/user/$uid" ]]; then
            desktop=$(sudo -u "$DUMP_USER" XDG_RUNTIME_DIR="/run/user/$uid" xdg-user-dir DESKTOP 2>/dev/null || true)
        fi
        [[ -z "$desktop" && -n "$home" ]] && desktop="${home}/Desktop"
        [[ -z "$desktop" && -n "$home" ]] && desktop="$home"
        DUMP_DESKTOP="${desktop:-/root/Desktop}"
    fi
    mkdir -p "$DUMP_DESKTOP"
}

dump_section() {
    printf '\n=== %s ===\n' "$1" >> "$DUMP_FILE"
}

dump_cmd() {
    local label="$1"
    shift
    printf '\n--- %s ---\n' "$label" >> "$DUMP_FILE"
    if command -v "${1%% *}" &>/dev/null || [[ "$1" == cat ]] || [[ "$1" == ls ]]; then
        "$@" >> "$DUMP_FILE" 2>&1 || printf '(command failed: %s)\n' "$*" >> "$DUMP_FILE"
    else
        printf '(not available)\n' >> "$DUMP_FILE"
    fi
}

dump_file_if_exists() {
    local path="$1"
    if [[ -f "$path" ]]; then
        printf '\n--- %s ---\n' "$path" >> "$DUMP_FILE"
        cat "$path" >> "$DUMP_FILE" 2>&1
    else
        printf '%s: (not present)\n' "$path" >> "$DUMP_FILE"
    fi
}

get_hostname() {
    local name=""
    if [[ -f /etc/hostname ]]; then
        name=$(tr -d '[:space:]' < /etc/hostname)
    fi
    if [[ -z "$name" ]]; then
        name=$(hostname -s 2>/dev/null || hostname 2>/dev/null || uname -n 2>/dev/null || true)
    fi
    printf '%s' "${name:-unknown}"
}

# Short summary at the top of the dump: what a maintainer needs first.
mz0380_dump_summary() {
    local count fw node sig
    count=$(mz0380_function_count)
    printf 'Card:          %s PCI function(s) 12ab:0371 found (a complete MK.1 has 4)\n' "$count"
    printf 'IOMMU:         %s\n' "$(mz0380_iommu_type)"
    mz0380_iommu_ok || printf '               ** NOT OK: the driver refuses to load without DMA translation **\n'
    fw=$(mz0380_firmware_version)
    printf 'Firmware:      %s\n' "${fw:-unknown (driver not loaded since boot?)}"
    [[ -n "$fw" && "$fw" != "30.85" ]] && printf '               ** UNSUPPORTED: only 30.85 is accepted **\n'
    printf 'Module:        %s\n' "$(mz0380_module_loaded && echo "loaded ($(cat /sys/module/${DRV_NAME}/version 2>/dev/null || echo 'version unknown'))" || echo 'not loaded')"
    node=$(mz0380_video_node || true)
    printf 'Video node:    %s\n' "${node:-none}"
    printf 'ALSA card:     %s\n' "$(mz0380_alsa_card || true)"
    sig=$(mz0380_last_signal_line)
    printf 'Last signal:   %s\n' "${sig:-none logged}"
    if dmesg 2>/dev/null | grep -q "${DRV_NAME}.*does not respond"; then
        printf 'NOTE:          "card does not respond" logged: a full power cycle is needed.\n'
    fi
}

write_debug_dump() {
    local dump_date dump_stamp dev node uid
    dump_date=$(date '+%d-%m-%Y')
    dump_stamp=$(date '+%Y-%m-%d %H:%M:%S %Z')
    resolve_dump_desktop
    DUMP_FILE="${DUMP_DESKTOP}/mz0380-dump-${dump_date}.txt"

    {
        printf 'MZ0380 (Elgato 4K60 Pro MK.1) Debug Dump\n'
        printf 'Generated: %s\n' "$dump_stamp"
        printf 'Collected by: %s\n' "$DUMP_USER"
    } > "$DUMP_FILE"

    dump_section "Summary"
    mz0380_dump_summary >> "$DUMP_FILE" 2>&1

    dump_section "System"
    {
        if [[ -f /etc/os-release ]]; then
            # shellcheck disable=SC1091
            . /etc/os-release
            printf 'Linux Distro: %s\n' "${PRETTY_NAME:-$NAME}"
            printf 'ID: %s\n' "${ID:-unknown}"
            printf 'Version: %s\n' "${VERSION_ID:-unknown}"
        else
            printf 'Linux Distro: unknown\n'
        fi
        printf 'Kernel Version: %s\n' "$(uname -r)"
        printf 'Kernel Command Line: %s\n' "$(cat /proc/cmdline 2>/dev/null)"
        printf 'CPU: %s (%s)\n' \
            "$(awk -F': ' '/^model name/ {print $2; exit}' /proc/cpuinfo 2>/dev/null)" \
            "$(awk -F': ' '/^vendor_id/ {print $2; exit}' /proc/cpuinfo 2>/dev/null)"
        printf 'Mainboard: %s %s\n' \
            "$(cat /sys/class/dmi/id/board_vendor 2>/dev/null)" "$(cat /sys/class/dmi/id/board_name 2>/dev/null)"
        printf 'BIOS: %s\n' "$(cat /sys/class/dmi/id/bios_version 2>/dev/null)"
        printf 'System Type: %s\n' "$(is_steamos && echo SteamOS || { [[ "$IS_ATOMIC" == "true" ]] && echo Atomic || echo Standard; })"
        printf 'Architecture: %s\n' "$(uname -m)"
        printf 'Hostname: %s\n' "$(get_hostname)"
        printf 'Uptime: %s\n' "$(uptime -p 2>/dev/null || uptime 2>/dev/null || echo unknown)"
        printf 'Secure Boot: %s\n' "$(mokutil --sb-state 2>/dev/null || echo unknown)"
        if is_steamos; then
            printf 'SteamOS Rootfs: %s\n' "$(mz0380_steamos_rootfs_locked && echo 'read-only' || echo writable)"
            printf 'Persistent Source: %s\n' "$MZ0380_STEAMOS_HOME"
            printf 'Kernel Headers Package: %s\n' "$(mz0380_steamos_headers_pkg)"
            printf 'Kernel Headers Present: %s\n' "$(mz0380_steamos_have_headers && echo yes || echo no)"
        elif [[ "$IS_ATOMIC" == "true" ]]; then
            printf 'Ostree Booted: %s\n' "$([[ -f /run/ostree-booted ]] && echo yes || echo no)"
            command -v rpm-ostree &>/dev/null && printf 'rpm-ostree: available\n' || printf 'rpm-ostree: not found\n'
        fi
    } >> "$DUMP_FILE"

    dump_section "Driver"
    {
        printf 'Driver Version (installed source): %s\n' "${CURRENT_VERSION:-unknown}"
        printf 'Install Method: %s\n' "$(mz0380_detect_install_method)"
        printf 'CLI: %s\n' "$(mz0380_cli_path)"
        if mz0380_module_loaded; then
            printf 'Module Loaded: yes (version %s)\n' "$(cat /sys/module/${DRV_NAME}/version 2>/dev/null || echo unknown)"
            lsmod | awk -v m="$DRV_NAME" '$1 == m {printf "Module Size: %s bytes\nModule Reference Count: %s\n", $2, $3}'
        else
            printf 'Module Loaded: no\n'
        fi
        if [[ "$IS_ATOMIC" == "true" ]]; then
            printf 'Source Directory: %s\n' "$SRC_DIR"
        elif [[ -n "$DKMS_SRC" ]]; then
            printf 'DKMS Source Directory: %s\n' "$DKMS_SRC"
        else
            printf 'Installed Source: not found\n'
        fi
    } >> "$DUMP_FILE"

    dump_section "Install State"
    if [[ "$IS_ATOMIC" == "true" ]]; then
        if is_steamos; then
            dump_cmd "Rootfs state" bash -c "btrfs property get -ts / ro 2>/dev/null || echo '(not btrfs)'"
        else
            dump_cmd "rpm-ostree status" bash -c "rpm-ostree status 2>/dev/null || echo '(rpm-ostree unavailable)'"
        fi
        dump_cmd "Atomic build service" systemctl status mz0380-build.service --no-pager
        dump_cmd "mz0380-build.service journal (last 50 lines)" bash -c "journalctl -u mz0380-build.service -n 50 --no-pager 2>/dev/null || echo '(no journal entries)'"
        dump_file_if_exists "$SRC_DIR/.built-for-kernel"
        if [[ -f "$SRC_DIR/build/${DRV_NAME}.ko" ]]; then
            printf 'Built module: %s (%s bytes)\n' "$SRC_DIR/build/${DRV_NAME}.ko" "$(stat -c %s "$SRC_DIR/build/${DRV_NAME}.ko" 2>/dev/null || echo unknown)" >> "$DUMP_FILE"
        else
            printf 'Built module: not found\n' >> "$DUMP_FILE"
        fi
    else
        dump_cmd "DKMS status (mz0380 only)" bash -c "dkms status 2>/dev/null | grep -i ${DRV_NAME} || echo '(no mz0380 DKMS entries)'"
        for d in /usr/src/${DRV_NAME}-*; do
            [[ -d "$d" ]] && printf 'DKMS source present: %s\n' "$d" >> "$DUMP_FILE"
        done
    fi
    dump_cmd "Helper directory" bash -c "ls -la /usr/lib/mz0380 2>/dev/null || echo '(no /usr/lib/mz0380)'"

    dump_section "IOMMU"
    {
        printf 'Card domain type: %s\n' "$(mz0380_iommu_type)"
        printf 'IOMMU units: %s\n' "$(ls /sys/class/iommu 2>/dev/null | tr '\n' ' ')"
        printf 'Group types (count):\n'
        cat /sys/kernel/iommu_groups/*/type 2>/dev/null | sort | uniq -c
        for dev in $(mz0380_pci_functions); do
            printf '%s: group %s, type %s\n' "$(basename "$dev")" \
                "$(basename "$(readlink "$dev/iommu_group" 2>/dev/null)" 2>/dev/null)" \
                "$(cat "$dev/iommu_group/type" 2>/dev/null || echo none)"
        done
    } >> "$DUMP_FILE" 2>&1
    dump_cmd "IOMMU kernel messages" bash -c "dmesg 2>/dev/null | grep -iE 'iommu|AMD-Vi|DMAR|IO_PAGE_FAULT' | tail -60 || echo '(none)'"

    dump_section "PCI Devices"
    {
        printf 'MK.1 functions (sysfs):\n'
        for dev in $(mz0380_pci_functions); do
            printf '  %s subsystem %s:%s driver %s link %s x%s path %s\n' "$(basename "$dev")" \
                "$(sed 's/0x//' "$dev/subsystem_vendor" 2>/dev/null)" "$(sed 's/0x//' "$dev/subsystem_device" 2>/dev/null)" \
                "$(basename "$(readlink "$dev/driver" 2>/dev/null)" 2>/dev/null || echo none)" \
                "$(cat "$dev/current_link_speed" 2>/dev/null || echo '?')" "$(cat "$dev/current_link_width" 2>/dev/null || echo '?')" \
                "$(readlink -f "$dev" 2>/dev/null | tr '/' '\n' | grep -E '^0000:' | tr '\n' ' ')"
        done
    } >> "$DUMP_FILE" 2>&1
    dump_cmd "lspci (Elgato / YUAN related)" bash -c "lspci -nn 2>/dev/null | grep -iE '12ab:|1cfa:|pericom|12d8:' || echo '(no matching PCI devices)'"
    dump_cmd "lspci -vvv -nn -d 12ab:0371" bash -c "lspci -vvv -nn -d 12ab:0371 2>/dev/null || echo '(lspci not available)'"
    dump_cmd "lspci -tv" bash -c "lspci -tv 2>/dev/null || echo '(lspci not available)'"

    dump_section "Video Devices"
    dump_cmd "Video device nodes" bash -c "ls -la /dev/video* 2>/dev/null || echo '(no /dev/video* nodes)'"
    dump_cmd "v4l2 device list" bash -c "v4l2-ctl --list-devices 2>/dev/null || echo '(v4l2-ctl not installed)'"
    node=$(mz0380_video_node || true)
    if [[ -n "$node" ]]; then
        dump_cmd "v4l2-ctl --all ($node)" bash -c "v4l2-ctl -d '$node' --all 2>&1 || echo '(v4l2-ctl not installed)'"
        dump_cmd "v4l2-ctl --query-dv-timings ($node)" bash -c "v4l2-ctl -d '$node' --query-dv-timings 2>&1 || true"
    else
        printf '\nNo %s video node registered.\n' "$CARD_LABEL" >> "$DUMP_FILE"
    fi

    dump_section "Audio Devices"
    dump_file_if_exists /proc/asound/cards
    dump_cmd "arecord -l" bash -c "arecord -l 2>&1 || echo '(arecord not installed)'"
    dump_file_if_exists /etc/udev/rules.d/90-mz0380.rules
    dump_file_if_exists /usr/lib/udev/rules.d/90-mz0380.rules
    dump_cmd "Audio profile sets" bash -c "ls -la /usr/share/alsa-card-profile/mixer/profile-sets/mz0380-hdmi.conf /etc/alsa-card-profile/mixer/profile-sets/mz0380-hdmi.conf /usr/share/pulseaudio/alsa-mixer/profile-sets/mz0380-hdmi.conf 2>&1"
    if [[ "$DUMP_USER" != "root" ]]; then
        uid=$(id -u "$DUMP_USER" 2>/dev/null || echo "")
        if [[ -n "$uid" ]]; then
            dump_cmd "PipeWire sources ($DUMP_USER)" bash -c "sudo -u '#$uid' XDG_RUNTIME_DIR='/run/user/$uid' pactl list sources short 2>&1 || echo '(pactl not available)'"
            dump_cmd "PipeWire user services ($DUMP_USER)" bash -c "sudo -u '#$uid' XDG_RUNTIME_DIR='/run/user/$uid' systemctl --user status pipewire.socket pipewire.service wireplumber.service --no-pager 2>&1"
        fi
    fi

    dump_section "Device Usage"
    dump_cmd "Processes using the card's devices (fuser)" bash -c "fuser -v $(mz0380_device_nodes | tr '\n' ' ') 2>&1 || echo '(none or fuser unavailable)'"

    dump_section "Configuration"
    dump_file_if_exists "$PARAMS_CONF"
    dump_file_if_exists "/etc/modprobe.d/${DRV_NAME}.conf"
    dump_file_if_exists "/etc/systemd/system/mz0380-build.service"
    if [[ "$DUMP_USER" != "root" ]]; then
        printf '\n--- User groups (%s) ---\n' "$DUMP_USER" >> "$DUMP_FILE"
        groups "$DUMP_USER" >> "$DUMP_FILE" 2>&1 || true
    fi

    dump_section "Module Details"
    if modinfo "$DRV_NAME" &>/dev/null; then
        dump_cmd "modinfo" modinfo "$DRV_NAME"
    elif [[ "$IS_ATOMIC" == "true" && -f "$SRC_DIR/build/${DRV_NAME}.ko" ]]; then
        dump_cmd "modinfo (built module)" modinfo "$SRC_DIR/build/${DRV_NAME}.ko"
    else
        printf 'modinfo: module not available in kernel tree\n' >> "$DUMP_FILE"
    fi
    if mz0380_module_loaded; then
        dump_cmd "Module parameters" bash -c "for p in /sys/module/${DRV_NAME}/parameters/*; do printf '%s=%s\n' \"\$(basename \"\$p\")\" \"\$(cat \"\$p\" 2>/dev/null)\"; done"
    fi

    dump_section "Kernel Log (mz0380)"
    dump_cmd "dmesg (mz0380, last 200 lines)" bash -c "dmesg 2>/dev/null | grep -i ${DRV_NAME} | tail -200 || echo '(no mz0380 messages in dmesg)'"
    dump_cmd "Previous boot (mz0380, last 100 lines)" bash -c "journalctl -k -b -1 --no-pager 2>/dev/null | grep -i ${DRV_NAME} | tail -100 || echo '(no previous boot journal)'"

    dump_section "Install Logs"
    if [[ -f /var/log/mz0380-install.log ]]; then
        dump_cmd "mz0380-install.log (last 120 lines)" tail -120 /var/log/mz0380-install.log
    else
        printf '/var/log/mz0380-install.log: (not present)\n' >> "$DUMP_FILE"
    fi
    if [[ -d /var/log/mz0380 ]]; then
        for log in /var/log/mz0380/*; do
            [[ -f "$log" ]] && dump_cmd "$(basename "$log") (last 80 lines)" tail -80 "$log"
        done
    fi

    if [[ "$DUMP_USER" != "root" ]]; then
        chown "$DUMP_USER:$DUMP_USER" "$DUMP_FILE" 2>/dev/null || true
    fi
    chmod 0644 "$DUMP_FILE" 2>/dev/null || true

    echo -e "${GREEN}[OK]${NC} Debug dump written to ${BOLD}${DUMP_FILE}${NC}"
    echo -e "${BLUE}[INFO]${NC} Attach this file when reporting issues on GitHub."
}

# --- Dynamic debug ---
# mz0380 logs its extra detail with dev_dbg (MCU readout during card init),
# switched by the kernel's dynamic debug facility.
mz0380_dyndbg_control() {
    local p
    for p in /proc/dynamic_debug/control /sys/kernel/debug/dynamic_debug/control; do
        [[ -w "$p" ]] && { printf '%s\n' "$p"; return 0; }
    done
    if [[ -d /sys/kernel/debug ]] && ! mountpoint -q /sys/kernel/debug 2>/dev/null; then
        mount -t debugfs none /sys/kernel/debug 2>/dev/null || true
        [[ -w /sys/kernel/debug/dynamic_debug/control ]] && {
            printf '%s\n' /sys/kernel/debug/dynamic_debug/control
            return 0
        }
    fi
    return 1
}

mz0380_debug_persisted() {
    grep -q "^options ${DRV_NAME} .*dyndbg=+p" "$PARAMS_CONF" 2>/dev/null
}

# --- Help Function ---
show_help() {
    if [[ "$IS_ATOMIC" == "true" ]]; then
        echo -e "${BOLD}MZ0380${NC} Driver Control Utility v${CURRENT_VERSION}$(mz0380_edition_label)"
    else
        echo -e "${BOLD}MZ0380${NC} Driver Control Utility v${CURRENT_VERSION}"
    fi
    echo -e "Elgato 4K60 Pro MK.1 (12ab:0371)"
    echo ""
    echo -e "${BOLD}USAGE:${NC}"
    echo -e "    mz0380-cli [OPTION]"
    echo -e "    (also available as ${BOLD}capture-card-cli${NC})"
    echo ""
    echo -e "${BOLD}OPTIONS:${NC}"
    echo -e "    ${BOLD}-l, --load${NC}       Load the driver module"
    echo -e "    ${BOLD}-u, --unload${NC}     Unload the driver module"
    echo -e "    ${BOLD}--restart${NC}        Restart the driver module"
    echo -e "    ${BOLD}-s, --status${NC}     Show module, card, IOMMU and build status"
    echo -e "    ${BOLD}-d, --debug${NC}      Toggle verbose kernel logging (dynamic debug)"
    echo -e "    ${BOLD}-g, --gui${NC}        Open the driver manager GUI (also: capture-card-gui)"
    echo -e "    ${BOLD}-U, --update${NC}     Check for updates and reinstall"
    echo -e "    ${BOLD}-r, -R, --remove${NC} Completely uninstall driver and CLI (AUR: uses yay/paru)"
    echo -e "    ${BOLD}--dump${NC}           Save a debug report to the Desktop"
    if [[ "$IS_ATOMIC" == "true" ]]; then
        echo -e "    ${BOLD}--rebuild${NC}        Force rebuild the module for current kernel"
    fi
    echo -e "    ${BOLD}-v, --version${NC}    Show version information"
    echo -e "    ${BOLD}-h, --help${NC}       Show this help message"
    echo ""
    echo -e "  ${BOLD}Requirements${NC}"
    echo -e "    IOMMU with DMA translation (AMD-Vi / Intel VT-d) and card firmware 30.85."
    echo -e "    System suspend is blocked while the driver is loaded (the card does not survive it)."
    if is_steamos; then
        echo ""
        echo -e "  ${BOLD}SteamOS notes${NC}"
        echo -e "    The driver source lives in ${BOLD}${MZ0380_STEAMOS_HOME}${NC} — /home is the only"
        echo -e "    partition a SteamOS update leaves alone. ${BOLD}mz0380-build.service${NC} rebuilds"
        echo -e "    the module and reinstalls the kernel headers on the first boot after one."
        echo -e "    These commands unlock the read-only rootfs and re-lock it when they finish."
        echo -e "    If an update removes the boot service: ${BOLD}sudo bash ${MZ0380_STEAMOS_HOME}/steamos-restore.sh${NC}"
    fi
    echo ""
}

# --- No Arguments Handler ---
if [[ $# -eq 0 ]]; then
    if [[ "$IS_ATOMIC" == "true" ]]; then
        echo -e "${BOLD}MZ0380${NC} Driver Control Utility$(mz0380_edition_label)"
    else
        echo -e "${BOLD}MZ0380${NC} Driver Control Utility"
    fi
    echo -e "Use ${BOLD}-h${NC} or ${BOLD}--help${NC} for usage information."
    exit 0
fi

# --- CachyOS Easy Anti-Cheat kernel ---
# linux-cachyos-eac only loads modules signed by CachyOS (Easy Anti-Cheat Linux
# v2 checks the whole boot chain), so this driver can never load on it. Say so
# instead of failing with a build or modprobe error. Same check in sc0710-cli.
is_eac_kernel() {
    [[ "$(uname -r)" =~ (^|-)eac(-|$) ]]
}

eac_kernel_notice() {
    echo -e "${YELLOW}[WARNING]${NC} ${BOLD}CachyOS Easy Anti-Cheat kernel detected ($(uname -r)).${NC}"
    echo -e "    This kernel only loads modules signed by CachyOS, so the ${DRV_NAME} driver cannot"
    echo -e "    be built or loaded on it: the capture card does not work while it is booted."
    echo -e "    To use the card, reboot and pick the regular ${BOLD}linux-cachyos${NC} kernel in the boot menu."
    echo -e "    Details: https://wiki.cachyos.org/configuration/easy_anti_cheat/"
}

if is_eac_kernel; then
    case "$1" in
        -l|--load|--restart|-U|--update|--rebuild)
            eac_kernel_notice
            exit 1
            ;;
        -s|--status)
            eac_kernel_notice
            echo ""
            ;;
    esac
fi

# --- Command Handler ---
# SteamOS: these commands write to /etc, /usr/local or /lib/modules, all on the
# read-only rootfs. Unlock once here; the trap in steamos_rw re-locks on exit.
case "$1" in
    -l|--load|-u|--unload|--restart|-d|--debug|-U|--update|--rebuild|-r|-R|--remove)
        steamos_rw || exit 1
        ;;
esac

case "$1" in
    -l|--load)
        if mz0380_module_loaded; then
            if mz0380_video_node >/dev/null; then
                echo -e "${GREEN}[OK]${NC} Driver is already loaded ($(mz0380_video_node))."
            else
                echo -e "${YELLOW}[WARNING]${NC} Driver is loaded, but no ${CARD_LABEL} video device exists."
                echo -e "  Check: ${BOLD}sudo dmesg | grep ${DRV_NAME}${NC}, then ${BOLD}${CLI_NAME} --restart${NC}"
            fi
            exit 0
        fi
        echo -e "${BLUE}::${NC} Loading driver..."
        mz0380_cli_load || exit 1
        ;;
    -u|--unload)
        if ! mz0380_module_loaded; then
            echo -e "${GREEN}[OK]${NC} Driver is not loaded."
            exit 0
        fi
        echo -e "${BLUE}::${NC} Unloading driver..."

        if rmmod "$DRV_NAME" 2>/dev/null; then
            echo -e "${GREEN}[OK]${NC} Driver unloaded successfully."
            exit 0
        fi

        echo -e "${YELLOW}[BUSY]${NC} Module is in use. Stopping PipeWire and consumers..."
        # A plain kill is not enough: systemd restarts the session manager
        # within a second and it re-grabs the card's nodes before the rmmod
        # retry. Stop the user services first - BOTH sockets, or any client
        # touching the pulse socket resurrects the whole stack (wireplumber
        # is WantedBy=pipewire.service) - and restart them once unloaded.
        PW_UIDS=()
        while read -r pid; do
            uid=$(stat -c %u "/proc/$pid" 2>/dev/null) || continue
            PW_UIDS+=("$uid")
        done < <(pgrep -x pipewire 2>/dev/null || true)
        for uid in $(printf '%s\n' "${PW_UIDS[@]}" | sort -u); do
            sudo -u "#$uid" XDG_RUNTIME_DIR="/run/user/$uid" \
                DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" \
                systemctl --user stop pipewire.socket pipewire-pulse.socket \
                    pipewire.service pipewire-pulse.service wireplumber.service || true
        done

        # Only THIS card's video and sound nodes.
        mapfile -t CARD_NODES < <(mz0380_device_nodes)
        if [[ ${#CARD_NODES[@]} -gt 0 ]]; then
            fuser -k "${CARD_NODES[@]}" >/dev/null 2>&1 || true
        fi
        sleep 1

        if ! rmmod "$DRV_NAME" 2>/dev/null; then
            sleep 2
            if ! rmmod "$DRV_NAME" 2>/dev/null; then
                # Never rmmod -f: force-unloading under an open capture fd
                # is a guaranteed kernel panic, not a recovery.
                echo -e "${RED}[ERROR]${NC} Module is still in use; close these and retry:"
                [[ ${#CARD_NODES[@]} -gt 0 ]] && fuser -v "${CARD_NODES[@]}" 2>&1 || true
                for uid in $(printf '%s\n' "${PW_UIDS[@]}" | sort -u); do
                    sudo -u "#$uid" XDG_RUNTIME_DIR="/run/user/$uid" \
                        DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" \
                        systemctl --user start pipewire.socket pipewire-pulse.socket 2>/dev/null || true
                done
                exit 1
            fi
        fi
        echo -e "${GREEN}[OK]${NC} Driver unloaded successfully."
        if [[ ${#PW_UIDS[@]} -gt 0 ]]; then
            echo -e "${BLUE}[INFO]${NC} Restarting PipeWire..."
            for uid in $(printf '%s\n' "${PW_UIDS[@]}" | sort -u); do
                sudo -u "#$uid" XDG_RUNTIME_DIR="/run/user/$uid" \
                    DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" \
                    systemctl --user start pipewire.socket pipewire-pulse.socket 2>/dev/null || true
            done
        fi
        ;;
    --restart)
        # Always a real unload+load: the driver re-initialises the card on
        # every load (the MK.1 survives rmmod/modprobe, not a PCI reset).
        "$0" --unload || exit 1
        sleep 1
        exec "$0" --load
        ;;
    -s|--status)
        require_card_lib
        check_version
        echo -e "${BLUE}::${NC} ${BOLD}Install Method${NC}"
        INSTALL_METHOD="$(mz0380_detect_install_method)"
        case "$INSTALL_METHOD" in
            AUR*|GitHub*|NixOS*)
                echo -e "   ${GREEN}●${NC} ${INSTALL_METHOD}"
                ;;
            Development*)
                echo -e "   ${YELLOW}●${NC} ${INSTALL_METHOD}"
                ;;
            *)
                echo -e "   ${YELLOW}○${NC} ${INSTALL_METHOD}"
                ;;
        esac
        echo ""
        if [[ "$IS_ATOMIC" == "true" ]]; then
            echo -e "${BLUE}::${NC} ${BOLD}System Type${NC}"
            is_steamos && echo -e "   SteamOS (boot-time build, source in ${MZ0380_STEAMOS_HOME})" \
                       || echo -e "   Atomic/Immutable (boot-time build)"
            if [[ -f "$SRC_DIR/.built-for-kernel" ]]; then
                echo -e "   Last built for: ${BOLD}$(cat "$SRC_DIR/.built-for-kernel")${NC}"
            fi
            echo -e "   Running kernel:  ${BOLD}$(uname -r)${NC}"
            echo ""
            echo -e "${BLUE}::${NC} ${BOLD}Systemd Service${NC}"
            if systemctl is-enabled mz0380-build.service >/dev/null 2>&1; then
                echo -e "   ${GREEN}●${NC} mz0380-build.service is enabled"
            else
                echo -e "   ${RED}○${NC} mz0380-build.service is disabled"
            fi
            if systemctl is-active mz0380-build.service >/dev/null 2>&1; then
                echo -e "   ${GREEN}●${NC} Last boot build: succeeded"
            else
                echo -e "   ${YELLOW}○${NC} Last boot build: not run or failed"
            fi
        else
            echo -e "${BLUE}::${NC} ${BOLD}DKMS Status${NC}"
            DKMS_OUT=$(dkms status "$DRV_NAME" 2>/dev/null)
            [[ -n "$DKMS_OUT" ]] && echo "$DKMS_OUT" | sed 's/^/   /' || echo "   DKMS not configured for this driver."
        fi
        echo ""
        echo -e "${BLUE}::${NC} ${BOLD}Kernel Module${NC}"
        if mz0380_module_loaded; then
            echo -e "   ${GREEN}●${NC} Module is loaded (version ${BOLD}$(cat /sys/module/${DRV_NAME}/version 2>/dev/null || echo unknown)${NC})"
            MOD_INFO=$(lsmod | grep "^${DRV_NAME}[[:space:]]" | head -1)
            MOD_SIZE=$(echo "$MOD_INFO" | awk '{print $2}')
            MOD_USED=$(echo "$MOD_INFO" | awk '{print $3}')
            echo "   Size: $MOD_SIZE bytes, Reference count: $MOD_USED"
            if [[ "$MOD_USED" -gt 0 ]]; then
                mapfile -t CARD_NODES < <(mz0380_device_nodes)
                PIDS=""
                for node in "${CARD_NODES[@]}"; do
                    DEVPIDS=$(fuser "$node" 2>/dev/null | tr -s ' ')
                    [[ -n "$DEVPIDS" ]] && PIDS="$PIDS $DEVPIDS"
                done
                if [[ -n "$PIDS" ]]; then
                    echo -e "   ${YELLOW}Processes holding the card open:${NC}"
                    echo "$PIDS" | tr ' ' '\n' | sort -un | while read -r pid; do
                        [[ -n "$pid" && -f "/proc/$pid/comm" ]] && echo -e "     PID ${BOLD}$pid${NC} - $(cat "/proc/$pid/comm" 2>/dev/null)"
                    done
                fi
            fi
        else
            echo -e "   ${RED}○${NC} Module is not loaded"
        fi
        echo ""
        echo -e "${BLUE}::${NC} ${BOLD}Card Information${NC}"
        FN_COUNT=$(mz0380_function_count)
        if [[ "$FN_COUNT" -eq 0 ]]; then
            echo -e "   ${RED}○${NC} No ${CARD_LABEL} found (no 12ab:0371 PCI functions)"
        else
            if [[ "$FN_COUNT" -eq 4 ]]; then
                echo -e "   ${GREEN}●${NC} ${CARD_LABEL}: ${BOLD}4${NC} of 4 PCI functions"
            else
                echo -e "   ${YELLOW}●${NC} ${CARD_LABEL}: ${BOLD}${FN_COUNT}${NC} of 4 PCI functions ${YELLOW}(incomplete — reseat the card and power cycle)${NC}"
            fi
            for dev in $(mz0380_pci_functions); do
                SUBDEV=$(sed 's/0x//' "$dev/subsystem_device" 2>/dev/null)
                ROLE="secondary"
                [[ "$SUBDEV" == "000b" ]] && ROLE="main"
                BOUND=$(basename "$(readlink "$dev/driver" 2>/dev/null)" 2>/dev/null)
                echo -e "     $(basename "$dev")  ${ROLE} (1cfa:${SUBDEV})  driver: ${BOUND:-none}"
            done
            FW=$(mz0380_firmware_version)
            if [[ -z "$FW" ]]; then
                echo -e "   ${YELLOW}○${NC} Card firmware: unknown (load the driver to read it)"
            elif [[ "$FW" == "30.85" ]]; then
                echo -e "   ${GREEN}●${NC} Card firmware: ${BOLD}${FW}${NC}"
            else
                echo -e "   ${RED}○${NC} Card firmware: ${BOLD}${FW}${NC} — unsupported, only 30.85 is accepted"
            fi
            if dmesg 2>/dev/null | grep -q "${DRV_NAME}.*does not respond"; then
                echo -e "   ${RED}○${NC} The card stopped answering. A full power cycle (shut down, not reboot) is needed."
            fi
        fi
        VNODE=$(mz0380_video_node || true)
        ACARD=$(mz0380_alsa_card || true)
        echo -e "   Video device: ${BOLD}${VNODE:-none}${NC}"
        echo -e "   ALSA card:    ${BOLD}${ACARD:-none}${NC}"
        echo ""
        echo -e "${BLUE}::${NC} ${BOLD}IOMMU${NC}"
        IOMMU_TYPE=$(mz0380_iommu_type)
        if mz0380_iommu_ok; then
            echo -e "   ${GREEN}●${NC} DMA translation active (${IOMMU_TYPE})"
        else
            echo -e "   ${RED}○${NC} Not usable for the MK.1 (${IOMMU_TYPE})"
            mz0380_iommu_hint | sed 's/^/     /'
        fi
        echo ""
        echo -e "${BLUE}::${NC} ${BOLD}Signal Status${NC}"
        SIG_DONE=false
        if [[ -n "$VNODE" ]] && command -v v4l2-ctl >/dev/null 2>&1; then
            if DV=$(v4l2-ctl -d "$VNODE" --query-dv-timings 2>/dev/null); then
                W=$(awk -F: '/Active width/ {gsub(/ /,"",$2); print $2; exit}' <<< "$DV")
                H=$(awk -F: '/Active height/ {gsub(/ /,"",$2); print $2; exit}' <<< "$DV")
                FPS=$(awk -F: '/Frames per second/ {gsub(/^ +/,"",$2); print $2; exit}' <<< "$DV")
                echo -e "   ${GREEN}●${NC} Signal locked"
                echo -e "   Resolution: ${BOLD}${W}x${H}${NC}${FPS:+ @ ${FPS%% *} Hz}"
            else
                echo -e "   ${YELLOW}○${NC} No signal detected"
            fi
            SIG_DONE=true
        fi
        if [[ "$SIG_DONE" == "false" ]]; then
            LAST_SIG=$(mz0380_last_signal_line)
            if [[ -n "$LAST_SIG" ]]; then
                echo -e "   Last logged: $(echo "$LAST_SIG" | sed "s/.*${DRV_NAME} [^:]*: //")"
            else
                echo -e "   ${RED}○${NC} No signal info available (check dmesg)"
            fi
        fi
        echo ""
        echo -e "${BLUE}::${NC} ${BOLD}Audio Profile${NC}"
        PROFILE_FOUND=""
        for p in /usr/share/alsa-card-profile/mixer/profile-sets/mz0380-hdmi.conf \
                 /etc/alsa-card-profile/mixer/profile-sets/mz0380-hdmi.conf; do
            [[ -f "$p" ]] && PROFILE_FOUND="$p" && break
        done
        if [[ -n "$PROFILE_FOUND" ]]; then
            echo -e "   ${GREEN}●${NC} PipeWire profile: ${PROFILE_FOUND}"
        else
            echo -e "   ${YELLOW}○${NC} PipeWire profile not installed (audio shows only Off / Pro Audio)"
        fi
        if [[ -f /etc/udev/rules.d/90-mz0380.rules || -f /usr/lib/udev/rules.d/90-mz0380.rules ]]; then
            echo -e "   ${GREEN}●${NC} udev rule installed"
        else
            echo -e "   ${YELLOW}○${NC} udev rule (90-mz0380.rules) not installed"
        fi
        echo ""
        echo -e "${BLUE}::${NC} ${BOLD}Debug Mode${NC}"
        if mz0380_debug_persisted; then
            echo -e "   ${YELLOW}●${NC} Debug logging enabled (${PARAMS_CONF})"
        else
            echo -e "   ${GREEN}○${NC} Debug logging disabled"
        fi
        echo ""
        ;;
    -d|--debug)
        # The dev_dbg messages are printed while the card initialises, so the
        # setting is persisted and applied at the next load; a running module
        # is switched too, for anything it logs later.
        mkdir -p /etc/modprobe.d
        if mz0380_debug_persisted; then
            sed -i "/^options ${DRV_NAME} .*dyndbg=+p/d" "$PARAMS_CONF"
            [[ -s "$PARAMS_CONF" ]] || rm -f "$PARAMS_CONF"
            if CTRL=$(mz0380_dyndbg_control) && mz0380_module_loaded; then
                echo "module ${DRV_NAME} -p" > "$CTRL" 2>/dev/null || true
            fi
            echo -e "${GREEN}[OK]${NC} Debug logging disabled"
        else
            if ! grep -q 'CONFIG_DYNAMIC_DEBUG=y\|CONFIG_DYNAMIC_DEBUG_CORE=y' "/lib/modules/$(uname -r)/build/.config" 2>/dev/null && \
               ! mz0380_dyndbg_control >/dev/null; then
                echo -e "${RED}[ERROR]${NC} This kernel has no dynamic debug support (CONFIG_DYNAMIC_DEBUG)."
                echo -e "  Debug messages of ${DRV_NAME} cannot be enabled on this kernel."
                exit 1
            fi
            echo "options ${DRV_NAME} dyndbg=+p" >> "$PARAMS_CONF"
            if CTRL=$(mz0380_dyndbg_control) && mz0380_module_loaded; then
                echo "module ${DRV_NAME} +p" > "$CTRL" 2>/dev/null || true
            fi
            echo -e "${YELLOW}[OK]${NC} Debug logging enabled"
            echo -e "${BLUE}[NOTE]${NC} Card initialisation is logged at load time: run ${BOLD}${CLI_NAME} --restart${NC} to see it."
        fi
        echo -e "${BLUE}[PERSIST]${NC} ${PARAMS_CONF}"
        ;;
    -U|--update)
        if AUR_PKG=$(mz0380_installed_aur_package); then
            echo -e "${BLUE}[INFO]${NC} Installed from the AUR (${AUR_PKG}). Update with your AUR helper:"
            echo -e "  ${BOLD}yay -S ${AUR_PKG}${NC}  (or paru)"
            exit 0
        fi
        echo -e "${BLUE}::${NC} Checking for updates..."
        if [[ "$IS_ATOMIC" == "true" ]]; then
            [[ ! -d "$SRC_DIR" ]] && { echo -e "${RED}[ERROR]${NC} Source directory missing."; exit 1; }
            TEMP_TAR=$(mktemp /tmp/mz0380-update.XXXXXX.tar.gz)
            curl -fsSL "$TARBALL_URL" -o "$TEMP_TAR" || { echo -e "${RED}[ERROR]${NC} Download failed."; rm -f "$TEMP_TAR"; exit 1; }
            tar -xzf "$TEMP_TAR" --strip-components=1 -C "$SRC_DIR" || { rm -f "$TEMP_TAR"; exit 1; }
            rm -f "$TEMP_TAR"
            # The boot service runs these out of the tree root, so they have to
            # be refreshed alongside the source.
            for f in build-and-load.sh mz0380-steamos-lib.sh mz0380-card-lib.sh; do
                [[ -f "$SRC_DIR/scripts/$f" ]] && install -m755 "$SRC_DIR/scripts/$f" "$SRC_DIR/$f"
            done
            if is_steamos; then
                mz0380_steamos_install_tools "$SRC_DIR" || \
                    echo -e "${YELLOW}[WARNING]${NC} Could not refresh the mz0380 tools in /usr/local/bin."
            fi
            mz0380_refresh_installed_tools "$SRC_DIR"
            NEW_VER="$CURRENT_VERSION"
            [[ -f "$SRC_DIR/version" ]] && NEW_VER=$(tr -d '[:space:]' < "$SRC_DIR/version")
            if mz0380_module_loaded; then
                "$0" --unload || exit 1
            fi
            rm -f "$SRC_DIR/.built-for-kernel"
            cd "$SRC_DIR" || exit 1
            make clean 2>/dev/null || true
            if make KVERSION="$(uname -r)" 2>&1; then
                uname -r > "$SRC_DIR/.built-for-kernel"
                chcon -t modules_object_t "$SRC_DIR/build/${DRV_NAME}.ko" 2>/dev/null || true
                if mz0380_cli_load; then
                    echo -e "${GREEN}[OK]${NC} Driver updated (v${NEW_VER})."
                else
                    echo -e "${YELLOW}[WARNING]${NC} Driver updated (v${NEW_VER}) but the card is not ready. See above."
                fi
            else
                echo -e "${RED}[ERROR]${NC} Build failed."
                exit 1
            fi
        else
            # Stage in a temporary directory instead of extracting over the old source.
            TEMP_DIR=$(mktemp -d /tmp/mz0380-update.XXXXXX)
            TEMP_TAR="$TEMP_DIR/main.tar.gz"

            curl -fsSL "$TARBALL_URL" -o "$TEMP_TAR" || { echo -e "${RED}[ERROR]${NC} Download failed."; rm -rf "$TEMP_DIR"; exit 1; }
            tar -xzf "$TEMP_TAR" --strip-components=1 -C "$TEMP_DIR" || { rm -rf "$TEMP_DIR"; exit 1; }
            rm -f "$TEMP_TAR"

            REAL_NEW_VER=$(tr -d '[:space:]' < "$TEMP_DIR/version")
            NEW_DKMS_VER=$(mz0380_version_to_dkms "$REAL_NEW_VER")

            if mz0380_module_loaded; then
                "$0" --unload || { rm -rf "$TEMP_DIR"; exit 1; }
            fi
            # dkms.conf's MAKE[0] runs /usr/lib/mz0380/mz0380-dkms-make.sh, so
            # the helpers must be current before the rebuild.
            install -d /usr/lib/mz0380
            for f in mz0380-dkms-make.sh mz0380-dkms-lib.sh mz0380-dkms-ensure.sh; do
                [[ -f "$TEMP_DIR/scripts/$f" ]] && install -m755 "$TEMP_DIR/scripts/$f" "/usr/lib/mz0380/$f"
            done
            mz0380_refresh_installed_tools "$TEMP_DIR"

            mz0380_dkms_run_cleanup
            NEW_DKMS_SRC="/usr/src/${DRV_NAME}-${NEW_DKMS_VER}"
            mv "$TEMP_DIR" "$NEW_DKMS_SRC"
            chmod 755 "$NEW_DKMS_SRC"

            dkms add -m "$DRV_NAME" -v "$NEW_DKMS_VER" >/dev/null 2>&1
            if dkms install -m "$DRV_NAME" -v "$NEW_DKMS_VER" -k "$(uname -r)" --force 2>&1; then
                echo -e "${GREEN}[OK]${NC} Driver updated (v${REAL_NEW_VER})."
            else
                echo -e "${RED}[ERROR]${NC} DKMS rebuild failed."
                exit 1
            fi
            mz0380_cli_load || echo -e "${YELLOW}[WARNING]${NC} Try: ${CLI_NAME} --load"
        fi
        ;;
    --rebuild)
        if [[ "$IS_ATOMIC" != "true" ]]; then
            echo -e "${RED}[ERROR]${NC} --rebuild is only supported on Atomic/SteamOS installs. Use --update instead."
            exit 1
        fi
        echo -e "${BLUE}::${NC} Forcing module rebuild..."
        mz0380_module_loaded && { rmmod "$DRV_NAME" 2>/dev/null || { echo -e "${RED}[ERROR]${NC} Module is in use. Run ${BOLD}${CLI_NAME} --unload${NC} first."; exit 1; }; }
        rm -f "$SRC_DIR/.built-for-kernel"
        BUILD_SCRIPT="$SRC_DIR/build-and-load.sh"
        [[ -f "$BUILD_SCRIPT" ]] || BUILD_SCRIPT="$SRC_DIR/scripts/build-and-load.sh"
        (cd "$SRC_DIR" && bash "$BUILD_SCRIPT") && echo -e "${GREEN}[OK]${NC} Module rebuilt." || { echo -e "${RED}[ERROR]${NC} Rebuild failed."; exit 1; }
        ;;
    -r|-R|--remove)
        echo -e "${BLUE}::${NC} Uninstalling driver and utility..."
        UNLOAD_RESP=""
        if [[ "$INTERACTIVE" == "true" ]]; then
            read -r -p "Do you want to unload the driver? [Y/n] " UNLOAD_RESP
        fi
        [[ -z "$UNLOAD_RESP" || "$UNLOAD_RESP" =~ ^[yY] ]] && "$0" --unload

        if AUR_PKG=$(mz0380_installed_aur_package); then
            mz0380_cli_remove_aur_install "$AUR_PKG"
            RC=$?
            echo -e "  Verify: ${BOLD}bash -c \"\$(curl -fsSL ${REMOVAL_CHECK_URL})\"${NC}"
            exit $RC
        fi

        if ! UNINSTALL_LIB=$(mz0380_find_lib mz0380-uninstall-lib.sh); then
            echo -e "${RED}[ERROR]${NC} mz0380-uninstall-lib.sh not found; cannot remove the installation safely."
            echo -e "  Reinstall with ${BOLD}sudo bash -c \"\$(curl -fsSL ${INSTALL_URL})\"${NC}, then run ${BOLD}${CLI_NAME} --remove${NC} again."
            exit 1
        fi
        # Copy the library first: it removes the directories it may live in.
        UNINSTALL_COPY=$(mktemp /tmp/mz0380-uninstall-lib.XXXXXX.sh)
        cp "$UNINSTALL_LIB" "$UNINSTALL_COPY"
        # shellcheck source=/dev/null
        source "$UNINSTALL_COPY"
        rm -f "$UNINSTALL_COPY"
        if ! declare -F mz0380_remove_all >/dev/null 2>&1; then
            echo -e "${RED}[ERROR]${NC} ${UNINSTALL_LIB} does not provide mz0380_remove_all."
            exit 1
        fi
        if ! mz0380_remove_all; then
            echo -e "${RED}[ERROR]${NC} Removal did not complete. See the messages above."
            exit 1
        fi
        mz0380_cli_remove_user_state

        if [[ -x /usr/bin/mz0380-cli ]] || mz0380_installed_aur_package >/dev/null; then
            echo -e "${YELLOW}[WARNING]${NC} AUR package files are still installed."
            echo -e "  Run: ${BOLD}yay -R mz0380-dkms-git${NC} or ${BOLD}sudo pacman -R mz0380-dkms-git${NC}"
            exit 1
        fi

        echo -e "${GREEN}[OK]${NC} Driver, CLI, GUI, services and configuration removed."
        echo -e "  Verify: ${BOLD}bash -c \"\$(curl -fsSL ${REMOVAL_CHECK_URL})\"${NC}"
        ;;
    --dump)
        require_card_lib
        write_debug_dump
        ;;
    -v|--version)
        echo -e "${BOLD}MZ0380${NC} Driver Control Utility$(mz0380_edition_label)"
        echo -e "Version: ${BOLD}${CURRENT_VERSION}${NC}"
        if mz0380_module_loaded; then
            echo -e "Loaded module: ${BOLD}$(cat /sys/module/${DRV_NAME}/version 2>/dev/null || echo unknown)${NC}"
        fi
        check_version
        ;;
    -h|--help)
        show_help
        ;;
    *)
        echo -e "${RED}error:${NC} Unknown option '$1'"
        echo -e "Use ${BOLD}-h${NC} or ${BOLD}--help${NC} for usage information."
        exit 1
        ;;
esac
