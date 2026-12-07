#!/usr/bin/env bash
# Copyright (c) 2025-2026 Nakildias <nakildiaspro@gmail.com>
# SPDX-License-Identifier: GPL-2.0-only
#
# MZ0380 Driver Installer (Elgato 4K60 Pro MK.1) - Unified for Atomic and Non-Atomic distros
#
# Auto-detects distro type and runs the appropriate installation flow.
# - Atomic (Bazzite, Silverblue, Bluefin, etc.): rpm-ostree, /var/lib/mz0380, boot-time build
# - SteamOS: pacman + Neptune headers, /home/mz0380, boot-time build (see
#   scripts/mz0380-steamos-lib.sh for why the source cannot live in /var)
# - Non-atomic (Arch, Fedora, Debian, etc.): apt/pacman/dnf, DKMS or manual build
#
# Usage: sudo bash install-mz0380.sh [--force] [--noconfirm] [--driver mz0380|sc0710|both]
#
# The 4K60 Pro MK.2, 4K Pro and Cam Link Pro (12ab:0710) use the separate sc0710
# driver; this installer detects them and hands over to the sc0710 installer
# (see select_driver).

# --- Auto-elevate to root ---
if [[ $EUID -ne 0 ]]; then
    if [[ -f "$0" ]]; then
        exec sudo bash "$(realpath "$0")" "$@"
    else
        echo "Please run with: sudo bash -c \"\$(curl -fsSL https://raw.githubusercontent.com/Nakildias/mz0380/main/scripts/install-mz0380.sh)\""
        exit 1
    fi
fi

# --- Ensure sbin paths are in PATH ---
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH"

# --- Safety & Strict Mode ---
set -euo pipefail
IFS=$'\n\t'

# --- Project root (for local source when run from scripts/) ---
SCRIPT_PATH="${BASH_SOURCE[0]:-$0}"
if [[ -n "$SCRIPT_PATH" && -f "$SCRIPT_PATH" ]]; then
    SCRIPT_DIR="$(cd "$(dirname "$SCRIPT_PATH")" 2>/dev/null && pwd)" || SCRIPT_DIR=""
    if [[ -n "$SCRIPT_DIR" && "$(basename "$SCRIPT_DIR")" == "scripts" ]]; then
        PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
    else
        PROJECT_ROOT="$(pwd)"
    fi
else
    PROJECT_ROOT="$(pwd)"
fi

RAW_BASE="https://raw.githubusercontent.com/Nakildias/mz0380/main"

# Temp files created before the main temp dir exists (libraries fetched when
# the installer is piped from curl). Removed by cleanup().
FETCHED_FILES=()

# Source a helper library: local checkout first, then installed copies, then
# a download from the repository (the installer is usually piped from curl).
source_helper_lib() {
    local name="$1" cand tmp
    for cand in "${PROJECT_ROOT}/scripts/${name}" \
                "/usr/lib/mz0380/${name}" \
                "/var/lib/mz0380/scripts/${name}" \
                "/home/mz0380/scripts/${name}"; do
        if [[ -f "$cand" ]]; then
            # shellcheck source=/dev/null
            source "$cand"
            return 0
        fi
    done

    tmp="$(mktemp -t "mz0380-lib.XXXXXX.sh")" || return 1
    FETCHED_FILES+=("$tmp")
    if curl -fsSL "${RAW_BASE}/scripts/${name}" -o "$tmp" 2>/dev/null && [[ -s "$tmp" ]]; then
        # shellcheck source=/dev/null
        source "$tmp"
        return 0
    fi
    return 1
}

if ! source_helper_lib mz0380-card-lib.sh; then
    echo "error: scripts/mz0380-card-lib.sh could not be loaded (no local copy, download failed)."
    echo "       Clone the repo and run it locally:"
    echo "         git clone https://github.com/Nakildias/mz0380.git"
    echo "         sudo bash mz0380/scripts/install-mz0380.sh"
    exit 1
fi

source_helper_lib mz0380-dkms-lib.sh || true

if ! declare -F mz0380_version_to_dkms >/dev/null; then
    mz0380_version_to_dkms() {
        local ver="${1//[[:space:]]/}"
        if [[ "$ver" == *-* ]]; then
            printf '%s.%s' "${ver%-*}" "${ver##*-}"
        else
            printf '%s' "$ver"
        fi
    }
fi

if ! declare -F mz0380_dkms_cleanup >/dev/null; then
    mz0380_dkms_cleanup() {
        local ver_item
        lsmod | grep -q "^mz0380 " && rmmod mz0380 2>/dev/null || true
        if command -v dkms >/dev/null 2>&1; then
            for ver_item in $(dkms status 2>/dev/null | awk -F'[:,]' '/^mz0380[\/,]/ {print $1}' | tr -d ' '); do
                dkms remove "$ver_item" --all >/dev/null 2>&1 || true
            done
        fi
        rm -rf /var/lib/dkms/mz0380 /usr/src/mz0380-*
        find /usr/lib/modules -path "*/updates/dkms/mz0380.ko*" -delete 2>/dev/null || true
        find /usr/lib/modules -path "*/kernel/drivers/media/pci/mz0380.ko*" -delete 2>/dev/null || true
        depmod -a >/dev/null 2>&1 || true
    }
fi

# --- SteamOS support ---
# Detection has to work before anything is staged on disk (this script is
# normally piped straight from curl), so keep the probe self-contained and
# only pull in the helper library when it is actually needed.
looks_like_steamos() {
    local id id_like variant
    if [[ -r /etc/os-release ]]; then
        id=$(. /etc/os-release 2>/dev/null; printf '%s' "${ID:-}")
        id_like=$(. /etc/os-release 2>/dev/null; printf '%s' "${ID_LIKE:-}")
        variant=$(. /etc/os-release 2>/dev/null; printf '%s' "${VARIANT_ID:-}")
        [[ "$id" == "steamos" ]] && return 0
        [[ "$id_like" == *steamos* ]] && return 0
        [[ "$variant" == "steamdeck" ]] && return 0
    fi
    command -v steamos-readonly >/dev/null 2>&1 && return 0
    return 1
}

IS_STEAMOS=false
if looks_like_steamos; then
    if source_helper_lib mz0380-steamos-lib.sh; then
        IS_STEAMOS=true
    else
        echo "error: SteamOS detected but scripts/mz0380-steamos-lib.sh could not be loaded."
        echo "       Clone the repo and run it locally:"
        echo "         git clone https://github.com/Nakildias/mz0380.git"
        echo "         sudo bash mz0380/scripts/install-mz0380.sh"
        exit 1
    fi
fi

is_steamos() {
    [[ "$IS_STEAMOS" == "true" ]]
}

# --- Configuration ---
REPO_URL="https://github.com/Nakildias/mz0380.git"
VERSION_URL="${RAW_BASE}/version"
GIT_BRANCH="main"
DRV_NAME="mz0380"

if [[ -f "${PROJECT_ROOT}/version" && -f "${PROJECT_ROOT}/lib/mz0380.c" ]]; then
    DRV_VERSION="$(tr -d '[:space:]' < "${PROJECT_ROOT}/version")"
else
    DRV_VERSION="$(curl -fsSL "$VERSION_URL" 2>/dev/null | tr -d '[:space:]' || true)"
fi
DKMS_VERSION="$(mz0380_version_to_dkms "$DRV_VERSION")"

SRC_DIR="/var/lib/mz0380"
KERNEL_VER="$(uname -r)"
SERVICE_NAME="mz0380-build"
SERVICE_FILE="/etc/systemd/system/${SERVICE_NAME}.service"

# --- Logging ---
LOG_FILE="/var/log/mz0380-install.log"
touch "$LOG_FILE"

# --- Visual Definition ---
BOLD='\033[1m'
BLUE='\033[1;34m'
GREEN='\033[1;32m'
RED='\033[1;31m'
YELLOW='\033[1;33m'
NC='\033[0m'

# --- State Variables ---
NOCONFIRM=false
FORCE_INSTALL=false
TEMP_DIR=""
VIDEO_GROUP_CHANGED=false
IS_ATOMIC=false

# --- Essential Files (for verification) ---
ESSENTIAL_FILES=("Makefile" "version" "lib/mz0380.c" "config/90-mz0380.rules"
                 "config/mz0380-hdmi.conf" "scripts/mz0380-card-lib.sh")

# Helper scripts shipped in /usr/lib/mz0380 on standard distros (dkms.conf's
# MAKE[0] calls mz0380-dkms-make.sh from there; the CLI sources the rest).
HELPER_LIBS=("mz0380-card-lib.sh" "mz0380-dkms-lib.sh" "mz0380-dkms-make.sh"
             "mz0380-dkms-ensure.sh" "mz0380-uninstall-lib.sh")

# --- Helper Functions ---

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" >> "$LOG_FILE"
}

msg() {
    printf "${BLUE}::${NC} ${BOLD}%s${NC}\n" "$1"
    log "INFO: $1"
}

msg2() {
    printf " ${BLUE}->${NC} ${BOLD}%s${NC}\n" "$1"
    log "INFO: $1"
}

warning() {
    printf "${YELLOW}warning:${NC} %s\n" "$1"
    log "WARNING: $1"
}

error() {
    printf "${RED}error:${NC} %s\n" "$1"
    log "ERROR: $1"
}

die() {
    error "$1"
    exit 1
}

cleanup() {
    local f
    if [[ -n "$TEMP_DIR" && -d "$TEMP_DIR" ]]; then
        rm -rf "$TEMP_DIR"
        log "Cleaned up temp directory: $TEMP_DIR"
    fi
    for f in "${FETCHED_FILES[@]}"; do
        rm -f "$f"
    done
    # SteamOS: always hand the rootfs back in the state we found it in, even
    # when the install aborts halfway through.
    if [[ "${IS_STEAMOS:-false}" == "true" ]] && declare -F mz0380_steamos_relock >/dev/null; then
        mz0380_steamos_relock
    fi
}

verify_essential_files() {
    local src_dir="$1"
    local missing=()

    for file in "${ESSENTIAL_FILES[@]}"; do
        if [[ ! -f "$src_dir/$file" ]]; then
            missing+=("$file")
        fi
    done

    if [[ ${#missing[@]} -gt 0 ]]; then
        error "Missing essential files: ${missing[*]}"
        return 1
    fi
    return 0
}

confirm() {
    local prompt_text="$1"
    local default_ans="$2"

    # --noconfirm accepts the prompt default (Y or N), not an unconditional yes.
    if [[ "$NOCONFIRM" == "true" ]]; then
        [[ "$default_ans" =~ ^[yY]$ ]]
        return $?
    fi

    local brackets
    if [[ "$default_ans" == "Y" ]]; then brackets="[Y/n]"; else brackets="[y/N]"; fi

    printf "${BLUE}::${NC} ${BOLD}%s %s${NC} " "$prompt_text" "$brackets"
    read -r -n 1 response
    echo ""

    if [[ -z "$response" ]]; then response="$default_ans"; fi
    if [[ ! "$response" =~ ^[yY]$ ]]; then return 1; fi
    return 0
}

# Card presence and the IOMMU requirement. Runs before anything is built.
# Without IOMMU DMA translation the card's firmware writes into real memory at
# bus address 0x60000000, so the driver refuses to load; never work around it.
check_card_and_iommu() {
    local count iommu

    msg "Looking for the ${MZ0380_CARD_NAME}..."
    if mz0380_card_present; then
        count="$(mz0380_function_count)"
        if [[ "$count" -eq 4 ]]; then
            msg2 "Found ${MZ0380_CARD_NAME} (4 PCI functions 12ab:0371)."
        else
            warning "Found ${count} of 4 PCI functions 12ab:0371 — the card may be seated badly or reset."
        fi
        log "MK.1 functions: $(mz0380_pci_functions | tr '\n' ' ')"
    else
        warning "No ${MZ0380_CARD_NAME} (12ab:0371) found. Installing anyway;"
        warning "the driver loads once the card is installed."
        log "No MK.1 present at install time"
    fi

    msg "Checking IOMMU DMA translation..."
    iommu="$(mz0380_iommu_type)"
    log "IOMMU type: ${iommu}"
    if mz0380_iommu_ok; then
        msg2 "IOMMU active (domain type ${iommu})."
        return 0
    fi

    echo ""
    error "IOMMU DMA translation is not active (domain type: ${iommu})."
    mz0380_iommu_hint | sed 's/^/  /'
    echo ""
    if [[ "$NOCONFIRM" == "true" || ! -t 0 ]]; then
        die "Aborting: enable the IOMMU first, then run the installer again."
    fi
    if ! confirm "Install anyway? (the driver will refuse to load until the IOMMU is enabled)" "N"; then
        msg2 "Installation cancelled. Enable the IOMMU, reboot, then run the installer again."
        exit 1
    fi
    warning "Continuing without IOMMU DMA translation: mz0380 will not load until it is enabled."
}

# Unload $DRV_NAME if loaded. Plain rmmod first, then PipeWire/WirePlumber-aware
# unload. Restarts PipeWire when it was stopped. Returns 0 on success, 1 if still loaded.
try_unload_module() {
    local pw_uids=()
    local uid pid

    lsmod | grep -q "^${DRV_NAME}[[:space:]]" || return 0

    if rmmod "$DRV_NAME" 2>/dev/null; then
        msg2 "Module unloaded."
        log "Module unloaded normally"
        return 0
    fi

    msg2 "Module is in use. Stopping PipeWire and consumers..."
    log "Module in use, attempting PipeWire-aware unload"

    while read -r pid; do
        uid=$(stat -c %u "/proc/$pid" 2>/dev/null) || continue
        pw_uids+=("$uid")
    done < <(pgrep -x pipewire 2>/dev/null || true)

    for uid in $(printf '%s\n' "${pw_uids[@]}" | sort -u); do
        sudo -u "#$uid" XDG_RUNTIME_DIR="/run/user/$uid" \
            systemctl --user stop pipewire.socket pipewire.service wireplumber.service 2>/dev/null || true
    done

    for vdev in /dev/video*; do
        [[ -e "$vdev" ]] && fuser -k "$vdev" >/dev/null 2>&1 || true
    done
    for sdev in /dev/snd/*; do
        [[ -e "$sdev" ]] && fuser -k "$sdev" >/dev/null 2>&1 || true
    done
    sleep 1

    if rmmod "$DRV_NAME" 2>/dev/null; then
        msg2 "Module unloaded successfully."
        log "Module unloaded after stopping PipeWire"
    else
        sleep 2
        if rmmod "$DRV_NAME" 2>/dev/null; then
            msg2 "Module unloaded successfully."
            log "Module unloaded on third attempt"
        else
            error "Could not unload the module."
            echo -e "  Current reference count: $(awk -v m="$DRV_NAME" '$1 == m {print $3}' /proc/modules 2>/dev/null || echo unknown)"
            lsof /dev/video* /dev/snd/* 2>/dev/null | grep -v "^COMMAND" | sed 's/^/  /' || true
            for uid in $(printf '%s\n' "${pw_uids[@]}" | sort -u); do
                sudo -u "#$uid" XDG_RUNTIME_DIR="/run/user/$uid" \
                    systemctl --user start pipewire.socket 2>/dev/null || true
            done
            return 1
        fi
    fi

    if [[ ${#pw_uids[@]} -gt 0 ]]; then
        msg2 "Restarting PipeWire..."
        for uid in $(printf '%s\n' "${pw_uids[@]}" | sort -u); do
            sudo -u "#$uid" XDG_RUNTIME_DIR="/run/user/$uid" \
                systemctl --user start pipewire.socket 2>/dev/null || true
        done
    fi
    return 0
}

prompt_git_branch() {
    GIT_BRANCH="main"

    if [[ "$NOCONFIRM" == "true" ]]; then
        msg2 "Using git branch: ${GIT_BRANCH}"
        log "Git branch (default): ${GIT_BRANCH}"
        return 0
    fi

    printf "${BLUE}::${NC} ${BOLD}Git branch to install [main]:${NC} "
    read -r response
    if [[ -n "$response" ]]; then
        GIT_BRANCH="$response"
    fi
    msg2 "Using git branch: ${GIT_BRANCH}"
    log "Selected git branch: ${GIT_BRANCH}"
}

clone_mz0380_repo() {
    local dest="$1"

    prompt_git_branch
    msg2 "Cloning ${REPO_URL} (branch: ${GIT_BRANCH})..."
    if ! git clone --depth 1 --branch "$GIT_BRANCH" "$REPO_URL" "$dest" >/dev/null 2>&1; then
        die "Git clone failed for branch '${GIT_BRANCH}'. Check your internet connection and branch name."
    fi
    log "Git clone successful (branch: ${GIT_BRANCH})"
}

check_video_group() {
    local users
    users=$(awk -F: '$3 >= 1000 && $3 < 65000 {print $1}' /etc/passwd)

    for user in $users; do
        if id "$user" >/dev/null 2>&1; then
            if ! groups "$user" | grep -q "\bvideo\b"; then
                msg2 "Adding user '$user' to the 'video' group..."
                if usermod -aG video "$user"; then
                    log "Added user $user to video group"
                    VIDEO_GROUP_CHANGED=true
                else
                    warning "Failed to add '$user' to video group. Run: sudo usermod -aG video $user"
                fi
            else
                log "User '$user' is already in video group"
            fi
        fi
    done
}

# Desktop launcher for `mz0380-cli --gui`. Installed per-user under
# ~/.local/share/applications: always writable (part of /home) on every flow
# this script supports. mz0380-cli's GUI dispatch elevates privileged actions
# itself (pkexec, falling back to sudo), so no Terminal=true is needed.
install_desktop_launcher() {
    local bin="$1" users home desktop_dir

    [[ -x "$bin" ]] || return 0

    users=$(awk -F: '$3 >= 1000 && $3 < 65000 {print $1}' /etc/passwd)
    for user in $users; do
        id "$user" >/dev/null 2>&1 || continue
        home=$(getent passwd "$user" | cut -d: -f6)
        [[ -n "$home" && -d "$home" ]] || continue
        desktop_dir="${home}/.local/share/applications"
        mkdir -p "$desktop_dir" || continue

        cat > "${desktop_dir}/mz0380-gui.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=MK.1 Driver Manager
GenericName=Capture Card Driver Manager
Comment=Load/unload and manage the Elgato 4K60 Pro MK.1 capture card driver
Exec=${bin} --gui
Icon=camera-video
Terminal=false
Categories=AudioVideo;Settings;
StartupNotify=true
EOF
        chown "${user}:${user}" "${desktop_dir}/mz0380-gui.desktop" 2>/dev/null || true
        log "Installed desktop launcher for ${user}: ${desktop_dir}/mz0380-gui.desktop"
    done
}

# Alias symlink in /usr/local/bin (capture-card-cli / capture-card-gui).
# Shared with sc0710: never replace an alias that resolves to anything other
# than an mz0380 binary.
install_alias() {
    local name="$1" target="$2" path="/usr/local/bin/$1" current

    if [[ -L "$path" ]]; then
        current="$(readlink "$path")"
        if [[ "$(basename "$current")" != mz0380-* ]]; then
            msg2 "Alias ${name} already points to ${current}; left unchanged."
            return 0
        fi
    elif [[ -e "$path" ]]; then
        msg2 "${path} already exists and is not an mz0380 alias; left unchanged."
        return 0
    fi
    ln -sfn "/usr/local/bin/${target}" "$path"
    log "Alias ${path} -> /usr/local/bin/${target}"
}

# mz0380-gui needs a Qt binding to run at all, and nothing else on these
# distros installs one by default. Without it the GUI just looks like
# "nothing happens" when launched from the desktop icon. PKG_MANAGER is only
# set by the non-atomic branch, so call this after the per-distro step.
ensure_gui_dependencies() {
    python3 -c 'import PySide6' 2>/dev/null && return 0
    python3 -c 'import PyQt6' 2>/dev/null && return 0

    msg "Installing Qt binding for the GUI..."
    if is_steamos; then
        mz0380_steamos_init_keyring
        mz0380_steamos_pacman -Sy --needed --noconfirm pyside6 >/dev/null 2>&1 || true
        mz0380_steamos_clean_pkgcache
    elif [[ "$IS_ATOMIC" == "true" ]]; then
        # rpm-ostree layers don't become importable until the next boot even
        # when it succeeds, so check the package DB, not `python3 -c import`.
        if ! rpm -q python3-pyside6 >/dev/null 2>&1; then
            rpm-ostree install --apply-live --idempotent --allow-inactive python3-pyside6 >/dev/null 2>&1 || \
            rpm-ostree install --idempotent --allow-inactive python3-pyside6 >/dev/null 2>&1 || true
        fi
        if rpm -q python3-pyside6 >/dev/null 2>&1; then
            if python3 -c 'import PySide6' 2>/dev/null; then
                msg2 "Qt binding installed."
            else
                msg2 "Qt binding layered — reboot for the GUI to work."
            fi
            return 0
        fi
    else
        case "${PKG_MANAGER:-}" in
            pacman) pacman -S --needed --noconfirm pyside6 >/dev/null 2>&1 || true ;;
            dnf)    dnf install -y python3-pyside6 >/dev/null 2>&1 || true ;;
            apt)    apt-get install -y python3-pyside6.qtcore python3-pyside6.qtgui \
                        python3-pyside6.qtwidgets >/dev/null 2>&1 || \
                    apt-get install -y python3-pyside6 >/dev/null 2>&1 || true ;;
        esac
    fi

    if python3 -c 'import PySide6' 2>/dev/null || python3 -c 'import PyQt6' 2>/dev/null; then
        msg2 "Qt binding installed."
    else
        warning "Could not install a Qt binding automatically."
        warning "The GUI (mz0380-cli --gui) will need one installed manually:"
        warning "  Arch/SteamOS: sudo pacman -S pyside6"
        warning "  Fedora Atomic: rpm-ostree install python3-pyside6 (may need a reboot)"
        warning "  Debian/Ubuntu: sudo apt install python3-pyside6.qtcore python3-pyside6.qtgui python3-pyside6.qtwidgets"
    fi
}

# udev rule + PipeWire/PulseAudio profile set, so the card's HDMI audio shows
# up as a normal input instead of only "Off"/"Pro Audio".
install_audio_config() {
    local src="$1"

    msg "Installing audio profile and udev rule..."
    if is_steamos; then
        mz0380_steamos_install_audio_config "$src" || warning "Could not install the audio configuration."
        msg2 "Profile set: /etc/alsa-card-profile/mixer/profile-sets/mz0380-hdmi.conf (untested location)"
        return 0
    fi

    install -Dm644 "$src/config/90-mz0380.rules" /etc/udev/rules.d/90-mz0380.rules
    if [[ "$IS_ATOMIC" == "true" ]]; then
        # /usr is read-only on Fedora Atomic. PipeWire also reads profile sets
        # from /etc/alsa-card-profile; NOTE: this location is untested.
        install -Dm644 "$src/config/mz0380-hdmi.conf" \
            /etc/alsa-card-profile/mixer/profile-sets/mz0380-hdmi.conf
        msg2 "Profile set: /etc/alsa-card-profile/mixer/profile-sets/mz0380-hdmi.conf (untested location)"
    else
        install -Dm644 "$src/config/mz0380-hdmi.conf" \
            /usr/share/alsa-card-profile/mixer/profile-sets/mz0380-hdmi.conf
        if [[ -d /usr/share/pulseaudio/alsa-mixer/profile-sets ]]; then
            install -m644 "$src/config/mz0380-hdmi.conf" \
                /usr/share/pulseaudio/alsa-mixer/profile-sets/mz0380-hdmi.conf
        fi
        msg2 "Profile set installed for PipeWire/PulseAudio."
    fi
    udevadm control --reload >/dev/null 2>&1 || true
    log "Installed udev rule and audio profile"
}

# Show what the driver reported (firmware version, ready, signal).
show_driver_messages() {
    sleep 2
    echo ""
    echo -e "${BOLD}Kernel messages (mz0380):${NC}"
    dmesg 2>/dev/null | grep "mz0380" | tail -n 12 | sed 's/^/  /' || true
    echo ""
}

# Decide whether loading now makes sense. Prints why not.
should_load_now() {
    if ! mz0380_card_present; then
        msg2 "No card present: the driver loads once the ${MZ0380_CARD_NAME} is installed."
        return 1
    fi
    if ! mz0380_iommu_ok; then
        warning "IOMMU DMA translation is not active: mz0380 was installed but not loaded."
        return 1
    fi
    msg2 "Loading module (this resets the card's HDMI input; the screen behind the card may go black for a few seconds)..."
    return 0
}

# Extract base kernel version (X.Y.Z) for comparison - avoids false warnings on
# distros like CachyOS where 6.19.6-2-cachyos and 6.19.6-arch1-1 are same base.
kernel_base_version() {
    echo "${1:-}" | grep -oE '^[0-9]+\.[0-9]+\.[0-9]+' || echo "0.0.0"
}

check_kernel_consistency() {
    msg2 "Verifying kernel consistency..."
    local running_ver
    running_ver=$(uname -r)
    if [[ ! -d "/lib/modules/${running_ver}/build" ]]; then
        echo ""
        error "CRITICAL: Headers for running kernel ($running_ver) are missing."
        printf " ${YELLOW}->${NC} Please ${RED}REBOOT${NC} your system and try again.\n"
        exit 1
    fi
    local newest_ver running_base newest_base
    newest_ver=$(ls -1 /lib/modules/ 2>/dev/null | sort -V | tail -n 1)
    running_base=$(kernel_base_version "$running_ver")
    newest_base=$(kernel_base_version "$newest_ver")
    # Only warn when newest has a strictly higher base version (e.g. 6.20 vs 6.19).
    if [[ "$running_base" != "$newest_base" ]] && [[ -d "/lib/modules/${newest_ver}/build" ]]; then
        if [[ "$(printf '%s\n' "$running_base" "$newest_base" | sort -V | head -1)" == "$running_base" ]]; then
            warning "Kernel update detected. Running: $running_ver, Newest: $newest_ver"
            if ! confirm "Abort and Reboot? (Recommended)" "Y"; then
                msg2 "Proceeding anyway..."
            else
                exit 0
            fi
        fi
    fi
}

# --- Card detection and driver handoff ---
# Elgato's PCIe capture cards need one of two drivers, and either project's
# installer installs the right one:
#   mz0380  4K60 Pro MK.1                         (PCI 12ab:0371)
#   sc0710  4K60 Pro MK.2, 4K Pro, Cam Link Pro   (PCI 12ab:0710)
# When only the other driver's card is present, this installer hands over to
# that driver's installer; with both cards present it installs both.
# --driver mz0380|sc0710|both overrides the detection (e.g. card not plugged in
# yet). CAPTURE_CARD_HANDOFF=1 marks a handed-over run so the two never loop.
# Keep this block in sync with scripts/install-sc0710.sh in the sc0710 repo.
SELF_DRV="mz0380"
SELF_PCI_DEVICE="0x0371"
SELF_CARD_LABEL="Elgato 4K60 Pro MK.1"
OTHER_DRV="sc0710"
OTHER_PCI_DEVICE="0x0710"
OTHER_CARD_LABEL="Elgato 4K60 Pro MK.2 / 4K Pro / Cam Link Pro"
OTHER_INSTALL_URL="https://raw.githubusercontent.com/Nakildias/sc0710/main/scripts/install-sc0710.sh"
DRIVER_CHOICE=""
INSTALL_OTHER_AFTER=false
PASS_ARGS=()

# Success when a YUAN (12ab) PCI device with the given device ID is present.
elgato_pci_present() {
    local dev
    for dev in /sys/bus/pci/devices/*; do
        [[ -r "$dev/vendor" && -r "$dev/device" ]] || continue
        [[ "$(<"$dev/vendor")" == "0x12ab" && "$(<"$dev/device")" == "$1" ]] && return 0
    done
    return 1
}

# Download and run the other driver's installer (already root, same flags).
# It runs from an empty temp directory so it never reads this checkout's files
# (both installers look for ./version in the current directory).
run_other_installer() {
    local tmpdir status=0
    tmpdir="$(mktemp -d "/tmp/${OTHER_DRV}-install.XXXXXX")" || { error "Could not create a temp directory."; return 1; }
    if ! curl -fsSL "$OTHER_INSTALL_URL" -o "${tmpdir}/install.sh"; then
        error "Could not download the ${OTHER_DRV} installer from ${OTHER_INSTALL_URL}"
        rm -rf "${tmpdir:?}"
        return 1
    fi
    ( cd "$tmpdir" && CAPTURE_CARD_HANDOFF=1 bash "${tmpdir}/install.sh" "${PASS_ARGS[@]}" ) || status=$?
    rm -rf "${tmpdir:?}"
    return "$status"
}

# Decide which driver(s) to install. May hand over and exit.
select_driver() {
    local have_self=false have_other=false
    [[ "${CAPTURE_CARD_HANDOFF:-0}" == "1" ]] && return 0

    elgato_pci_present "$SELF_PCI_DEVICE" && have_self=true
    elgato_pci_present "$OTHER_PCI_DEVICE" && have_other=true

    case "$DRIVER_CHOICE" in
        "") ;;
        "$SELF_DRV") return 0 ;;
        "$OTHER_DRV") have_self=false; have_other=true ;;
        both) have_self=true; have_other=true ;;
        *) die "Unknown --driver '${DRIVER_CHOICE}' (use ${SELF_DRV}, ${OTHER_DRV} or both)." ;;
    esac

    if [[ "$have_other" == "true" && "$have_self" == "false" ]]; then
        if [[ -n "$DRIVER_CHOICE" ]]; then
            msg "Installing the ${OTHER_DRV} driver (--driver ${DRIVER_CHOICE})."
        else
            msg "${OTHER_CARD_LABEL} detected: this card uses the ${OTHER_DRV} driver."
        fi
        msg2 "Handing over to the ${OTHER_DRV} installer..."
        if run_other_installer; then
            exit 0
        fi
        exit 1
    fi
    if [[ "$have_other" == "true" ]]; then
        msg "Cards for both drivers: installing ${SELF_DRV} now, then ${OTHER_DRV} for the ${OTHER_CARD_LABEL}."
        INSTALL_OTHER_AFTER=true
    elif [[ "$have_self" == "false" ]]; then
        msg2 "No Elgato PCIe card detected: installing ${SELF_DRV} (${SELF_CARD_LABEL})."
        msg2 "For the ${OTHER_CARD_LABEL}, run this installer with --driver ${OTHER_DRV}."
    fi
}

# --- Argument Parsing ---
while [[ $# -gt 0 ]]; do
    case $1 in
        -f|--force) FORCE_INSTALL=true; PASS_ARGS+=("$1"); shift ;;
        --noconfirm) NOCONFIRM=true; PASS_ARGS+=("$1"); shift ;;
        --driver=*) DRIVER_CHOICE="${1#*=}"; shift ;;
        --driver)
            DRIVER_CHOICE="${2:-}"
            shift
            if [[ $# -gt 0 ]]; then shift; fi
            ;;
        *) shift ;;
    esac
done

# --- CachyOS Easy Anti-Cheat kernel ---
# linux-cachyos-eac only loads modules signed by CachyOS (Easy Anti-Cheat Linux
# v2 checks the whole boot chain), so no self-built driver can load on it. Stop
# with an explanation instead of failing later with "headers missing".
# Keep in sync with scripts/install-sc0710.sh in the sc0710 repo.
is_eac_kernel() {
    [[ "$1" =~ (^|-)eac(-|$) ]]
}

check_eac_kernel() {
    local k
    if is_eac_kernel "$KERNEL_VER"; then
        echo ""
        warning "CachyOS Easy Anti-Cheat kernel detected (${KERNEL_VER})."
        echo "    This kernel only loads modules signed by CachyOS (Easy Anti-Cheat Linux v2"
        echo "    checks the whole boot chain), so the ${DRV_NAME} driver cannot be built or"
        echo "    loaded on it. The capture card does not work while this kernel is booted."
        echo ""
        echo "    To use the card: reboot, pick the regular linux-cachyos kernel in the boot"
        echo "    menu, and run this installer again from there."
        echo "    Details: https://wiki.cachyos.org/configuration/easy_anti_cheat/"
        echo ""
        log "Aborted: running the EAC kernel ${KERNEL_VER}"
        exit 1
    fi
    for k in /usr/lib/modules/*; do
        [[ -d "$k" ]] || continue
        if is_eac_kernel "$(basename "$k")"; then
            msg2 "Note: the CachyOS EAC kernel ($(basename "$k")) is installed. The capture card"
            msg2 "does not work while that kernel is booted (it only loads CachyOS-signed modules)."
            break
        fi
    done
}

check_eac_kernel
select_driver

# Set trap AFTER argument parsing
trap cleanup EXIT INT TERM

# ==============================================================================
# MAIN EXECUTION
# ==============================================================================

# --- 1. Detect distro type (Atomic vs Non-atomic) ---
is_atomic() {
    [[ -f /run/ostree-booted ]] || command -v rpm-ostree &>/dev/null
}

log "=== MZ0380 installer started (version ${DRV_VERSION:-unknown}, kernel ${KERNEL_VER}) ==="
msg "Verifying system compatibility..."
check_card_and_iommu

if is_atomic || is_steamos; then
log "=== MZ0380 Immutable Driver Installation Started ==="
log "Version: $DRV_VERSION | Kernel: $KERNEL_VER"
# Both flavours share the immutable layout: driver source in a persistent
# directory, rebuilt and insmod'ed by mz0380-build.service on every boot.
IS_ATOMIC=true
SOURCE="/var/lib/mz0380"
SRC_DIR="/var/lib/mz0380"

if is_steamos; then

# --- SteamOS flow ---
DISTRO_NAME="$(mz0380_steamos_name)"

echo ""
echo -e "${BOLD}${BLUE}╔═══════════════════════════════════════════════════════════╗${NC}"
echo -e "${BOLD}${BLUE}║          MZ0380 Driver Installer — SteamOS Edition        ║${NC}"
echo -e "${BOLD}${BLUE}╚═══════════════════════════════════════════════════════════╝${NC}"
echo ""

msg2 "Detected: $DISTRO_NAME"
log "Detected distro: $DISTRO_NAME (SteamOS flow)"

# The whole install writes to /etc, /usr/local and /lib/modules, so unlock
# once here; cleanup() restores the original lock state on every exit path.
msg "Unlocking the read-only rootfs..."
if ! mz0380_steamos_unlock; then
    die "Could not unlock the rootfs. Run 'sudo steamos-readonly disable' manually and retry."
fi
msg2 "Rootfs unlocked (it is re-locked automatically when the installer exits)."

# /home is the only partition a SteamOS A/B update leaves alone, so the
# driver source lives there and /var/lib/mz0380 becomes a symlink to it.
if ! mz0380_steamos_home_is_persistent; then
    warning "${MZ0380_STEAMOS_HOME} is on the same filesystem as / — a SteamOS update may wipe it."
    warning "You would then need to re-run this installer after each system update."
fi
mz0380_steamos_ensure_layout || die "Could not create ${MZ0380_STEAMOS_HOME}."
SRC_DIR="$MZ0380_STEAMOS_HOME"
SOURCE="$MZ0380_STEAMOS_HOME"
msg2 "Persistent driver location: ${SRC_DIR} (linked from /var/lib/mz0380)"

# --- 2. Permission Check ---
check_video_group

# --- 3. Build dependencies via pacman (Neptune kernel headers) ---
msg "Checking build dependencies..."

HEADERS_PKG="$(mz0380_steamos_headers_pkg "$KERNEL_VER")"
if mz0380_steamos_have_headers "$KERNEL_VER" && command -v gcc >/dev/null 2>&1 && \
   command -v make >/dev/null 2>&1 && mz0380_steamos_have_c_headers; then
    msg2 "All build dependencies are present."
else
    msg2 "Needed: build tools and ${HEADERS_PKG} (headers for kernel ${KERNEL_VER})."
    echo ""
    echo -e "  ${YELLOW}NOTE:${NC} SteamOS wipes packages on every OS update. ${BOLD}mz0380-build.service${NC}"
    echo -e "  re-installs the headers and rebuilds the driver automatically after one."
    echo ""

    if confirm "Install build dependencies with pacman now?" "Y"; then
        mz0380_steamos_init_keyring
        if ! mz0380_steamos_ensure_build_tools; then
            die "Could not install the build tools (gcc/make/git)."
        fi
        if ! mz0380_steamos_ensure_headers "$KERNEL_VER"; then
            echo ""
            error "Kernel headers for $KERNEL_VER are unavailable."
            echo -e "  ${BOLD}If SteamOS was just updated, reboot first${NC} — the running kernel and"
            echo -e "  the packages in the repos must match."
            echo -e "  Manual install: ${BOLD}sudo pacman -Sy ${HEADERS_PKG}${NC}"
            exit 1
        fi
    else
        die "Cannot proceed without build dependencies."
    fi
fi

else

# --- Fedora Atomic flow ---
echo ""
echo -e "${BOLD}${BLUE}╔═══════════════════════════════════════════════════════════╗${NC}"
echo -e "${BOLD}${BLUE}║       MZ0380 Driver Installer — Fedora Atomic Edition     ║${NC}"
echo -e "${BOLD}${BLUE}╚═══════════════════════════════════════════════════════════╝${NC}"
echo ""

if ! command -v rpm-ostree >/dev/null 2>&1; then
    echo ""
    error "rpm-ostree not found. Atomic detection failed."
    exit 1
fi

DISTRO_NAME="Fedora Atomic"
OS_ID=""

if [[ -f /etc/os-release ]]; then
    OS_ID=$(. /etc/os-release 2>/dev/null; printf '%s' "${ID:-}")
    OS_VARIANT=$(. /etc/os-release 2>/dev/null; printf '%s' "${VARIANT_ID:-}")
    case "$OS_ID" in
        bazzite) DISTRO_NAME="Bazzite" ;;
        bluefin) DISTRO_NAME="Bluefin" ;;
        aurora)  DISTRO_NAME="Aurora" ;;
        fedora)
            if [[ "$OS_VARIANT" == "silverblue" ]]; then
                DISTRO_NAME="Fedora Silverblue"
            elif [[ "$OS_VARIANT" == "kinoite" ]]; then
                DISTRO_NAME="Fedora Kinoite"
            fi
            ;;
    esac
fi

msg2 "Detected: $DISTRO_NAME"
log "Detected distro: $DISTRO_NAME (ID=$OS_ID)"

# --- 2. Permission Check ---
check_video_group

# --- 3. Layer build dependencies via rpm-ostree ---
msg "Checking build dependencies..."

LAYER_PKGS=()
rpm -q kernel-devel >/dev/null 2>&1 || LAYER_PKGS+=("kernel-devel")
rpm -q gcc >/dev/null 2>&1 || LAYER_PKGS+=("gcc")
rpm -q make >/dev/null 2>&1 || LAYER_PKGS+=("make")
rpm -q git >/dev/null 2>&1 || LAYER_PKGS+=("git")

if [[ ${#LAYER_PKGS[@]} -gt 0 ]]; then
    msg2 "The following packages need to be layered: ${LAYER_PKGS[*]}"
    echo ""
    echo -e "  ${YELLOW}NOTE:${NC} On atomic distros, system packages are installed via ${BOLD}rpm-ostree${NC}."
    echo -e "  This will layer them into your system image. A reboot may be required"
    echo -e "  after this step for the packages to become available."
    echo ""

    if confirm "Layer build dependencies now?" "Y"; then
        msg2 "Layering packages via rpm-ostree (apply-live, no reboot if possible)..."
        if ! rpm-ostree install --apply-live --idempotent --allow-inactive "${LAYER_PKGS[@]}" 2>&1 | tee -a "$LOG_FILE"; then
            warning "apply-live failed; trying staged ostree install (may require reboot)..."
            if ! rpm-ostree install --idempotent --allow-inactive "${LAYER_PKGS[@]}" 2>&1 | tee -a "$LOG_FILE"; then
                error "Failed to layer packages via rpm-ostree."
                echo -e "  ${YELLOW}Try manually:${NC} ${BOLD}sudo rpm-ostree install --apply-live ${LAYER_PKGS[*]}${NC}"
                exit 1
            fi
        fi
        log "rpm-ostree install completed for: ${LAYER_PKGS[*]}"

        # Check if a reboot is needed (packages not yet available)
        if ! rpm -q kernel-devel >/dev/null 2>&1 || ! command -v gcc >/dev/null 2>&1; then
            echo ""
            echo -e "${YELLOW}╔═══════════════════════════════════════════════════════════╗${NC}"
            echo -e "${YELLOW}║                   REBOOT REQUIRED                         ║${NC}"
            echo -e "${YELLOW}╠═══════════════════════════════════════════════════════════╣${NC}"
            echo -e "${YELLOW}║${NC}  Build dependencies have been layered but require a       ${YELLOW}║${NC}"
            echo -e "${YELLOW}║${NC}  reboot to become available.                               ${YELLOW}║${NC}"
            echo -e "${YELLOW}║${NC}                                                            ${YELLOW}║${NC}"
            echo -e "${YELLOW}║${NC}  Please ${BOLD}reboot${NC} and run this installer again.              ${YELLOW}║${NC}"
            echo -e "${YELLOW}╚═══════════════════════════════════════════════════════════╝${NC}"
            echo ""
            log "Reboot required after rpm-ostree install"
            exit 0
        fi
    else
        die "Cannot proceed without build dependencies."
    fi
else
    msg2 "All build dependencies are present."
fi

# Verify kernel headers exist for the running kernel
if [[ ! -d "/lib/modules/${KERNEL_VER}/build" ]]; then
    echo ""
    error "Kernel headers for $KERNEL_VER are missing."
    echo -e "  ${YELLOW}This can happen if:${NC}"
    echo -e "    1. A system update changed the kernel but you have not rebooted"
    echo -e "    2. The kernel-devel package does not match the running kernel"
    echo ""
    echo -e "  ${BOLD}Try:${NC} Reboot and run this installer again."
    echo -e "  ${BOLD}Or:${NC}  ${BOLD}sudo rpm-ostree install kernel-devel-${KERNEL_VER}${NC}"
    exit 1
fi

fi
# --- End of the per-distro dependency step; the rest is shared ---

# --- 4. Unload existing module if loaded ---
if lsmod | grep -q "^${DRV_NAME}[[:space:]]"; then
    warning "Module $DRV_NAME is currently loaded."
    if ! try_unload_module; then
        die "A reboot may be required. Alternatively, close all applications and try again."
    fi
fi

# --- 5. Source Setup ---
msg "Setting up driver source..."

# Clean previous installation. Keyed on the Makefile, not on the directory:
# on SteamOS the persistent directory is created before this point.
if [[ -f "$SRC_DIR/Makefile" ]]; then
    if [[ "$FORCE_INSTALL" == "true" ]] || confirm "Previous installation found. Replace it?" "Y"; then
        # SRC_DIR is /var/lib/mz0380 or /home/mz0380 (fixed above). Remove the
        # contents, not the directory: on SteamOS /var/lib/mz0380 links to it.
        find "${SRC_DIR:?}" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
        log "Removed previous source in $SRC_DIR"
    else
        msg2 "Keeping existing source."
    fi
fi

if [[ ! -f "$SRC_DIR/Makefile" ]]; then
    mkdir -p "$SRC_DIR"

    # --- Local/Online Mode Detection ---
    LOCAL_MODE=false
    if [[ -f "$PROJECT_ROOT/Makefile" && -f "$PROJECT_ROOT/lib/mz0380.c" ]]; then
        msg "Local source detected at $PROJECT_ROOT"
        if confirm "Use local source instead of downloading?" "Y"; then
            LOCAL_MODE=true
        fi
    fi

    if [[ "$LOCAL_MODE" == "true" ]]; then
        msg2 "Copying local source..."
        cp -r "$PROJECT_ROOT"/* "$SRC_DIR/"
        log "Copied local source to $SRC_DIR"
    else
        msg2 "Downloading source..."
        TEMP_DIR=$(mktemp -d -t mz0380.XXXXXX) || die "Failed to create temp directory"
        log "Created temp directory: $TEMP_DIR"

        clone_mz0380_repo "$TEMP_DIR"
        cp -r "$TEMP_DIR"/* "$SRC_DIR/"
    fi

    # Verify essential files are present
    msg2 "Verifying source integrity..."
    if ! verify_essential_files "$SRC_DIR"; then
        die "Source verification failed. The download may be corrupted."
    fi
    log "Source verification passed"
fi

# --- 6. Create the boot-time build script ---
msg "Creating boot-time build script..."

# SteamOS: point the service at the persistent copy in /home/mz0380. The
# /var/lib/mz0380 symlink is restored by the build script itself, so the unit
# must not depend on it.
BUILD_SCRIPT="${SRC_DIR}/build-and-load.sh"
# SteamOS may have to download kernel headers and do a cold rebuild after an
# OS update; Fedora Atomic only ever rebuilds.
if is_steamos; then
    SERVICE_TIMEOUT=900
else
    SERVICE_TIMEOUT=300
fi
if [[ -f "$SOURCE/scripts/build-and-load.sh" ]]; then
    cp "$SOURCE/scripts/build-and-load.sh" "$BUILD_SCRIPT"
    chmod +x "$BUILD_SCRIPT"
    log "Installed build script from source: $BUILD_SCRIPT"
else
    die "scripts/build-and-load.sh not found in source tree."
fi

# /usr/lib is read-only (Fedora Atomic) or replaced on updates (SteamOS), so
# the helpers mz0380-cli sources live in the tree root next to the build script.
for _helper in mz0380-card-lib.sh mz0380-uninstall-lib.sh mz0380-steamos-lib.sh mz0380-dkms-lib.sh; do
    if [[ -f "$SOURCE/scripts/$_helper" ]]; then
        install -m755 "$SOURCE/scripts/$_helper" "${SRC_DIR}/$_helper"
    else
        warning "scripts/$_helper not found in source tree."
    fi
done

# --- 7. Create the systemd service ---
msg "Creating systemd service for boot-time module build..."

cat > "$SERVICE_FILE" <<EOF
[Unit]
Description=MZ0380 Capture Card Driver (Elgato 4K60 Pro MK.1) - Build and Load
After=local-fs.target basic.target systemd-udev-settle.service
Wants=systemd-udev-settle.service
ConditionPathExists=${BUILD_SCRIPT}

[Service]
Type=oneshot
Environment=PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
ExecStart=/bin/bash ${BUILD_SCRIPT}
RemainAfterExit=yes
TimeoutStartSec=${SERVICE_TIMEOUT}
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
EOF

# Offline repair for the one thing /home cannot protect: a SteamOS update that
# drops the unit from /etc, or empties /usr/local. Embeds the unit just
# written, so restoring needs neither a network nor a re-download.
if is_steamos; then
    {
        cat <<'RESTORE_HEAD'
#!/usr/bin/env bash
# Restore the mz0380 boot service, CLI/GUI and audio configuration after a
# SteamOS update removed them. Everything it needs is already in /home/mz0380
# — no network required.
#
#   sudo bash /home/mz0380/steamos-restore.sh
#
set -euo pipefail
[[ $EUID -eq 0 ]] || exec sudo bash "$0" "$@"

SRC="/home/mz0380"
if [[ ! -f "$SRC/build-and-load.sh" || ! -f "$SRC/scripts/mz0380-steamos-lib.sh" ]]; then
    echo "error: $SRC is incomplete — re-run the mz0380 installer."
    exit 1
fi

# shellcheck source=/dev/null
source "$SRC/scripts/mz0380-steamos-lib.sh"
trap 'mz0380_steamos_relock' EXIT
mz0380_steamos_unlock || { echo "error: could not unlock the rootfs."; exit 1; }
mz0380_steamos_ensure_layout

cat > /etc/systemd/system/mz0380-build.service <<'UNITEOF'
RESTORE_HEAD
        cat "$SERVICE_FILE"
        cat <<'RESTORE_TAIL'
UNITEOF

systemctl daemon-reload
systemctl enable mz0380-build.service
mz0380_steamos_install_tools "$SRC" || echo "warning: could not reinstall the mz0380 CLI."
mz0380_steamos_install_audio_config "$SRC" || echo "warning: could not restore the audio configuration."
echo "mz0380: boot service, CLI and audio configuration restored. Building the driver..."
systemctl restart mz0380-build.service || \
    echo "warning: the build service failed — check: journalctl -u mz0380-build.service -b"
RESTORE_TAIL
    } > "${SRC_DIR}/steamos-restore.sh"
    chmod +x "${SRC_DIR}/steamos-restore.sh"
    log "Wrote offline restore helper: ${SRC_DIR}/steamos-restore.sh"
fi

systemctl daemon-reload
systemctl enable "${SERVICE_NAME}.service"
log "Created and enabled systemd service: ${SERVICE_NAME}.service"
msg2 "Systemd service enabled: ${SERVICE_NAME}.service"

# NOTE: no modules-load.d / modprobe.d on atomic distros: the module is not in
# the read-only /lib/modules tree, so mz0380-build.service insmods it.

# --- 8. Audio configuration ---
install_audio_config "$SRC_DIR"

# --- 9. Initial build and load ---
msg "Performing initial build..."

cd "$SRC_DIR"

# Read version from source
if [[ -f "$SRC_DIR/version" ]]; then
    DRV_VERSION="$(tr -d '[:space:]' < "$SRC_DIR/version")"
fi

echo ""
if ! make KVERSION="$KERNEL_VER" 2>&1 | tee -a "$LOG_FILE"; then
    error "Build failed. Check the log at: $LOG_FILE"
    exit 1
fi
log "Initial build completed"

# Record which kernel we built for
echo "$KERNEL_VER" > "$SRC_DIR/.built-for-kernel"

# Set SELinux context so the boot-time service can load the module
chcon -t modules_object_t "$SRC_DIR/build/${DRV_NAME}.ko" 2>/dev/null || true

log "Module built at $SRC_DIR/build/${DRV_NAME}.ko"

if should_load_now; then
    for dep in videodev videobuf2-common videobuf2-v4l2 videobuf2-vmalloc snd-pcm; do
        modprobe "$dep" 2>/dev/null || warning "Failed to load dependency: $dep"
    done
    if ! DRIVER_ERR=$(insmod "$SRC_DIR/build/${DRV_NAME}.ko" 2>&1); then
        echo ""
        error "Failed to load $DRV_NAME module."
        echo -e "  ${YELLOW}Error: ${DRIVER_ERR}${NC}"
        log "ERROR: insmod $DRV_NAME failed: $DRIVER_ERR"
        warning "The driver was installed but could not be loaded. It may work after a reboot."
    else
        msg2 "Driver loaded."
    fi
    show_driver_messages
fi

else
# --- NON-ATOMIC FLOW ---
log "=== MZ0380 Driver Installation Started (Non-Atomic) ==="
log "Version: $DRV_VERSION | DKMS: $DKMS_VERSION | Kernel: $KERNEL_VER"
IS_ATOMIC=false
SRC_DEST="/usr/src/${DRV_NAME}-${DKMS_VERSION}"
SOURCE="$SRC_DEST"

echo ""
echo -e "${BOLD}${BLUE}╔═══════════════════════════════════════════════════════════╗${NC}"
echo -e "${BOLD}${BLUE}║         MZ0380 Driver Installer — Standard Edition        ║${NC}"
echo -e "${BOLD}${BLUE}╚═══════════════════════════════════════════════════════════╝${NC}"
echo ""

check_video_group

msg2 "Checking system dependencies..."
PKG_MANAGER=""
OS_ID=""
OS_ID_LIKE=""
if [[ -f /etc/os-release ]]; then
    OS_ID=$(. /etc/os-release 2>/dev/null; printf '%s' "${ID:-}")
    OS_ID_LIKE=$(. /etc/os-release 2>/dev/null; printf '%s' "${ID_LIKE:-}")
fi
if [[ "$OS_ID" =~ ^(fedora|rhel|centos|almalinux|rocky|ol)$ ]] || [[ "$OS_ID_LIKE" =~ (fedora|rhel) ]] || command -v dnf >/dev/null 2>&1; then
    PKG_MANAGER="dnf"
elif [[ "$OS_ID" =~ ^(arch|manjaro|endeavouros|cachyos)$ ]] || command -v pacman >/dev/null 2>&1; then
    PKG_MANAGER="pacman"
elif [[ "$OS_ID" =~ ^(debian|ubuntu|pop|linuxmint|kali|raspbian)$ ]] || command -v apt-get >/dev/null 2>&1; then
    PKG_MANAGER="apt"
fi

case "$PKG_MANAGER" in
    pacman)
        msg2 "Installing missing dependencies (pacman)..."
        HEADERS_PKG="linux-headers"
        if [[ "$OS_ID" == "manjaro" ]]; then
            KERNEL_MAJOR=$(echo "$KERNEL_VER" | cut -d. -f1)
            KERNEL_MINOR=$(echo "$KERNEL_VER" | cut -d. -f2)
            MANJARO_HEADERS="linux${KERNEL_MAJOR}${KERNEL_MINOR}-headers"
            pacman -Si "$MANJARO_HEADERS" >/dev/null 2>&1 && HEADERS_PKG="$MANJARO_HEADERS"
        fi
        pacman -S --needed --noconfirm base-devel "$HEADERS_PKG" git dkms >/dev/null 2>&1 || true
        if [[ ! -d "/lib/modules/$KERNEL_VER/build" ]]; then
            error "Kernel headers for $KERNEL_VER still missing."
            exit 1
        fi
        grep -qs '^CONFIG_CC_IS_CLANG=y' "/lib/modules/$KERNEL_VER/build/.config" 2>/dev/null && pacman -S --needed --noconfirm clang lld >/dev/null 2>&1 || true
        ;;
    apt)
        msg2 "Installing dependencies (apt)..."
        export DEBIAN_FRONTEND=noninteractive
        apt-get update -qq 2>&1 | tee -a "$LOG_FILE"
        apt-get install -y build-essential linux-headers-"$(uname -r)" git dkms 2>&1 | tee -a "$LOG_FILE" || { error "Failed to install dependencies via apt"; exit 1; }
        ;;
    dnf)
        msg2 "Installing dependencies (dnf)..."
        KERNEL_MODULES_PKG="kernel-modules-$(uname -r)"
        rpm -q "$KERNEL_MODULES_PKG" >/dev/null 2>&1 || dnf install -y "$KERNEL_MODULES_PKG" 2>&1 | tee -a "$LOG_FILE" || true
        dnf install -y kernel-devel kernel-headers gcc make git dkms 2>&1 | tee -a "$LOG_FILE" || { error "Failed to install dependencies via dnf"; exit 1; }
        ;;
    *)
        warning "Could not detect package manager (apt/pacman/dnf). Assuming dependencies are met."
        ;;
esac

check_kernel_consistency

if lsmod | grep -q "^${DRV_NAME}[[:space:]]"; then
    warning "Module $DRV_NAME is currently loaded."
    if ! try_unload_module; then
        # Never rmmod -f: force-unloading with an open capture device panics.
        die "Cannot proceed while the module is in use. Close OBS and other capture apps, or reboot."
    fi
fi

# Clean previous DKMS/src trees before staging. Cleanup must run first —
# calling it after staging deletes the freshly copied /usr/src tree.
mz0380_dkms_cleanup
LOCAL_MODE=false
[[ -f "$PROJECT_ROOT/Makefile" && -f "$PROJECT_ROOT/lib/mz0380.c" ]] && confirm "Use local source?" "Y" && LOCAL_MODE=true
if [[ "$LOCAL_MODE" == "true" ]]; then
    [[ -n "$DKMS_VERSION" ]] || die "Could not read the driver version from ${PROJECT_ROOT}/version."
    mkdir -p "$SRC_DEST"
    cp -r "$PROJECT_ROOT"/* "$SRC_DEST/"
else
    TEMP_DIR=$(mktemp -d -t mz0380.XXXXXX) || die "Failed to create temp directory"
    clone_mz0380_repo "$TEMP_DIR"
    if [[ -f "$TEMP_DIR/version" ]]; then
        DRV_VERSION="$(tr -d '[:space:]' < "$TEMP_DIR/version")"
        DKMS_VERSION="$(mz0380_version_to_dkms "$DRV_VERSION")"
    fi
    [[ -n "$DKMS_VERSION" ]] || die "Could not read the driver version from the downloaded source."
    SRC_DEST="/usr/src/${DRV_NAME}-${DKMS_VERSION}"
    SOURCE="$SRC_DEST"
    mkdir -p "$SRC_DEST"
    cp -r "$TEMP_DIR"/* "$SRC_DEST/"
fi
verify_essential_files "$SRC_DEST" || die "Source verification failed."

# Helper scripts system-wide (same layout as aur/PKGBUILD). dkms.conf MAKE[0]
# invokes /usr/lib/mz0380/mz0380-dkms-make.sh; mz0380-cli sources the rest.
msg "Installing helper scripts to /usr/lib/mz0380..."
install -d /usr/lib/mz0380
for _helper in "${HELPER_LIBS[@]}"; do
    if [[ -f "$SRC_DEST/scripts/$_helper" ]]; then
        install -Dm755 "$SRC_DEST/scripts/$_helper" "/usr/lib/mz0380/$_helper"
    else
        die "Missing helper script: $SRC_DEST/scripts/$_helper"
    fi
done

USE_DKMS=false
confirm "Enable automatic updates (DKMS)?" "Y" && USE_DKMS=true
if [[ "$USE_DKMS" == "true" ]]; then
    command -v dkms >/dev/null 2>&1 || die "DKMS is not installed."
    cat > "$SRC_DEST/dkms.conf" << DKMSEOF
PACKAGE_NAME="$DRV_NAME"
PACKAGE_VERSION="$DKMS_VERSION"
BUILT_MODULE_NAME[0]="$DRV_NAME"
BUILT_MODULE_LOCATION[0]="build/"
DEST_MODULE_LOCATION[0]="/kernel/drivers/media/pci/"
AUTOINSTALL="yes"
MAKE[0]="bash /usr/lib/mz0380/mz0380-dkms-make.sh \$kernelver"
DKMSEOF
    dkms add -m "$DRV_NAME" -v "$DKMS_VERSION" >/dev/null 2>&1 || true
    dkms build -m "$DRV_NAME" -v "$DKMS_VERSION" -k "$KERNEL_VER" 2>&1 | tee -a "$LOG_FILE" || { error "DKMS build failed."; exit 1; }
    dkms install -m "$DRV_NAME" -v "$DKMS_VERSION" -k "$KERNEL_VER" --force 2>&1 | tee -a "$LOG_FILE" || { error "DKMS install failed."; exit 1; }
else
    cd "$SRC_DEST"
    make 2>&1 | tee -a "$LOG_FILE" || { error "Build failed."; exit 1; }
    mkdir -p "/lib/modules/$KERNEL_VER/kernel/drivers/media/pci/"
    cp "build/${DRV_NAME}.ko" "/lib/modules/$KERNEL_VER/kernel/drivers/media/pci/"
    depmod -a
    warning "Without DKMS the module must be rebuilt after every kernel update (mz0380-cli --update)."
fi

# No modules-load.d: the PCI modalias loads mz0380 at boot, and only on
# machines that actually have the card.

install_audio_config "$SRC_DEST"

if should_load_now; then
    if ! DRIVER_ERR=$(modprobe "$DRV_NAME" 2>&1); then
        error "Failed to load $DRV_NAME. Error: $DRIVER_ERR"
        warning "Driver installed but could not be loaded. It may work after a reboot."
    else
        msg2 "Driver loaded."
    fi
    show_driver_messages
fi

fi

# --- 10. Install CLI and GUI ---
msg "Installing CLI utility..."
if [[ -f "$SOURCE/scripts/mz0380-cli.sh" ]]; then
    install -Dm755 "$SOURCE/scripts/mz0380-cli.sh" /usr/local/bin/mz0380-cli
    install_alias capture-card-cli mz0380-cli
else
    warning "scripts/mz0380-cli.sh not found in source. CLI not installed."
fi

ensure_gui_dependencies

# Driver manager GUI (launched by `mz0380-cli --gui` and the desktop launcher)
if [[ -f "$SOURCE/scripts/mz0380-gui" ]]; then
    install -Dm755 "$SOURCE/scripts/mz0380-gui" /usr/local/bin/mz0380-gui
    install_alias capture-card-gui mz0380-gui
    install_desktop_launcher /usr/local/bin/mz0380-cli
else
    warning "scripts/mz0380-gui not found. Manager GUI not installed."
fi

# --- Final Success Message ---
log "=== Installation completed successfully ==="
echo ""
echo -e "${BOLD}${GREEN}::${NC} ${BOLD}Installation Complete.${NC}"
echo ""
if is_steamos; then
    echo -e " ${BLUE}->${NC} Installed for: ${BOLD}${DISTRO_NAME:-SteamOS}${NC}"
    echo ""
    echo -e " ${BLUE}->${NC} ${BOLD}How it works on SteamOS:${NC}"
    echo -e "    The driver source lives in ${BOLD}${SRC_DIR}/${NC} — on /home, the only partition"
    echo -e "    a SteamOS A/B update leaves untouched (${BOLD}/var/lib/mz0380${NC} links to it)."
    echo -e "    ${BOLD}mz0380-build.service${NC} runs on every boot and, after a SteamOS update,"
    echo -e "    re-installs the Neptune kernel headers, rebuilds the module and puts"
    echo -e "    ${BOLD}mz0380-cli${NC} and the audio configuration back by itself."
    echo ""
    if [[ "${MZ0380_STEAMOS_ORIG_LOCKED:-1}" == "1" ]]; then
        echo -e "    The read-only rootfs is re-locked as this installer exits."
    else
        echo -e "    The rootfs was already unlocked before this install; it is left that way."
    fi
    echo -e "    If an update ever removes the boot service itself, restore it offline with:"
    echo -e "      ${BOLD}sudo bash ${SRC_DIR}/steamos-restore.sh${NC}"
elif [[ "$IS_ATOMIC" == "true" ]]; then
    echo -e " ${BLUE}->${NC} Installed for: ${BOLD}${DISTRO_NAME:-Fedora Atomic}${NC}"
    echo ""
    echo -e " ${BLUE}->${NC} ${BOLD}How it works on atomic distros:${NC}"
    echo -e "    The driver source is stored in ${BOLD}/var/lib/mz0380/${NC} (persists across updates)."
    echo -e "    A systemd service (${BOLD}mz0380-build.service${NC}) automatically rebuilds the"
    echo -e "    module on each boot if the kernel version has changed."
fi
echo ""
echo -e " ${BLUE}->${NC} New command available: ${BOLD}mz0380-cli${NC} (also ${BOLD}capture-card-cli${NC} unless another driver owns that name)"
echo -e "    Usage:"
echo -e "      ${BOLD}mz0380-cli -s${NC}  or  ${BOLD}--status${NC}   Check driver health"
echo -e "      ${BOLD}mz0380-cli -l${NC}  or  ${BOLD}--load${NC}     Load driver"
echo -e "      ${BOLD}mz0380-cli -u${NC}  or  ${BOLD}--unload${NC}   Unload driver"
echo -e "      ${BOLD}mz0380-cli --restart${NC}        Reload driver"
echo -e "      ${BOLD}mz0380-cli -g${NC}  or  ${BOLD}--gui${NC}      Open driver manager GUI"
echo -e ""
if [[ "$IS_ATOMIC" == "true" ]]; then
    echo -e "      ${BOLD}mz0380-cli --rebuild${NC}        Force rebuild for current kernel"
fi
echo -e "      ${BOLD}mz0380-cli -U${NC}  or  ${BOLD}--update${NC}   Pull latest & rebuild"
echo -e "      ${BOLD}mz0380-cli --dump${NC}           Save a debug report for GitHub issues"
echo -e "      ${BOLD}mz0380-cli -r/R${NC} or ${BOLD}--remove${NC} Complete uninstall"
echo -e "      ${BOLD}mz0380-cli -h${NC}  or  ${BOLD}--help${NC}     Show all options"
echo ""

# An sc0710 card (MK.2 / 4K Pro / Cam Link Pro) is in the machine as well:
# install its driver now.
if [[ "$INSTALL_OTHER_AFTER" == "true" ]]; then
    msg "Installing the ${OTHER_DRV} driver for the ${OTHER_CARD_LABEL}..."
    if ! run_other_installer; then
        warning "${OTHER_DRV} installation failed. Retry with:"
        echo -e "    ${BOLD}sudo bash -c \"\$(curl -fsSL ${OTHER_INSTALL_URL})\"${NC}"
    fi
    echo ""
fi

echo -e " ${BLUE}->${NC} Installation log available at: ${BOLD}$LOG_FILE${NC}"
echo ""

if [[ "$VIDEO_GROUP_CHANGED" == "true" ]]; then
    echo -e "${YELLOW}╔═══════════════════════════════════════════════════════════╗${NC}"
    echo -e "${YELLOW}║                 IMPORTANT NOTICE                          ║${NC}"
    echo -e "${YELLOW}╠═══════════════════════════════════════════════════════════╣${NC}"
    echo -e "${YELLOW}║${NC}  User permissions have been updated.                      ${YELLOW}║${NC}"
    echo -e "${YELLOW}║${NC}  You ${BOLD}MUST REBOOT${NC} or ${BOLD}LOG OUT${NC} and back in for changes       ${YELLOW}║${NC}"
    echo -e "${YELLOW}║${NC}  to take effect. OBS will NOT detect the card otherwise.  ${YELLOW}║${NC}"
    echo -e "${YELLOW}╚═══════════════════════════════════════════════════════════╝${NC}"
    echo ""
fi
