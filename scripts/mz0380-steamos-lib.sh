#!/usr/bin/env bash
# Copyright (c) 2025-2026 Nakildias <nakildiaspro@gmail.com>
# SPDX-License-Identifier: GPL-2.0-only
#
# Shared mz0380 helpers for SteamOS (and SteamOS-derived images).
#
# SteamOS is immutable like Bazzite, but immutable in a different way:
#
#   * "/" is a read-only btrfs subvolume, unlocked with `steamos-readonly
#     disable`. /etc and /usr both live on it, so *every* write to /etc,
#     /usr/local or /lib/modules needs the unlock first.
#   * Updates are A/B: the whole rootfs partition is replaced, so anything
#     written under / (pacman packages, kernel headers, /usr/local/bin, and
#     sometimes even files in /etc) is gone after an update.
#   * /var is a 256 MB A/B partition that is rsynced onto the new side — too
#     small to hold a driver build tree, and not a persistence guarantee.
#   * /home is a single shared partition that is never touched by an update.
#
# So the persistent driver tree lives in /home/mz0380, and /var/lib/mz0380 is
# a symlink to it — that keeps every /var/lib/mz0380 path in the driver's
# scripts working unchanged. The boot service re-creates the symlink,
# re-installs the kernel headers, the CLI/GUI and the audio configuration on
# every boot when an OS update has wiped them.
#
# Sourced by install-mz0380.sh, build-and-load.sh, mz0380-uninstall-lib.sh
# and mz0380-cli — do not execute directly.

[[ -n "${MZ0380_STEAMOS_LIB_LOADED:-}" ]] && return 0
MZ0380_STEAMOS_LIB_LOADED=1

# Persistent tree (survives SteamOS A/B updates) and the compatibility symlink
# every other mz0380 script already points at.
MZ0380_STEAMOS_HOME="${MZ0380_STEAMOS_HOME:-/home/mz0380}"
MZ0380_STEAMOS_COMPAT_LINK="${MZ0380_STEAMOS_COMPAT_LINK:-/var/lib/mz0380}"

# Original rootfs lock state, remembered on the first unlock of this process.
MZ0380_STEAMOS_ORIG_LOCKED=""

mz0380_steamos_log() {
    if [[ -n "${MZ0380_STEAMOS_LOG_FILE:-}" ]]; then
        echo "$*" >> "$MZ0380_STEAMOS_LOG_FILE"
    fi
    echo "$*"
}

# --- Detection -------------------------------------------------------------

# True on SteamOS 3 and SteamOS-derived images (HoloISO, ChimeraOS-style
# builds) — anything with Valve's read-only-rootfs tooling.
mz0380_is_steamos() {
    [[ "${MZ0380_FORCE_STEAMOS:-0}" == "1" ]] && return 0

    local id id_like variant
    if [[ -r /etc/os-release ]]; then
        # Subshell: never clobber a caller's ID/ID_LIKE/VARIANT_ID.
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

# Pretty name for messages: "SteamOS 3.8.16" / "SteamOS".
mz0380_steamos_name() {
    local name version
    if [[ -r /etc/os-release ]]; then
        name=$(. /etc/os-release 2>/dev/null; printf '%s' "${NAME:-}")
        version=$(. /etc/os-release 2>/dev/null; printf '%s' "${VERSION_ID:-}")
    fi
    [[ -z "$name" ]] && name="SteamOS"
    if [[ -n "$version" ]]; then
        printf '%s %s' "$name" "$version"
    else
        printf '%s' "$name"
    fi
}

# --- Read-only rootfs ------------------------------------------------------

# 0 = rootfs is read-only (locked), 1 = writable.
mz0380_steamos_rootfs_locked() {
    local prop probe

    if command -v btrfs >/dev/null 2>&1; then
        prop=$(btrfs property get -ts / ro 2>/dev/null || true)
        [[ "$prop" == *"ro=true"* ]] && return 0
        [[ "$prop" == *"ro=false"* ]] && return 1
    fi

    # Not btrfs (or btrfs-progs unavailable): probe /usr directly. /etc can be
    # a separate mount on some images, /usr never is.
    probe="/usr/.mz0380-write-test.$$"
    if (: > "$probe") 2>/dev/null; then
        rm -f "$probe" 2>/dev/null || true
        return 1
    fi
    return 0
}

# Make / writable. Remembers the state seen on the first call so
# mz0380_steamos_relock() can put the system back exactly as it was.
mz0380_steamos_unlock() {
    if [[ -z "$MZ0380_STEAMOS_ORIG_LOCKED" ]]; then
        if mz0380_steamos_rootfs_locked; then
            MZ0380_STEAMOS_ORIG_LOCKED=1
        else
            MZ0380_STEAMOS_ORIG_LOCKED=0
        fi
    fi

    mz0380_steamos_rootfs_locked || return 0

    if command -v steamos-readonly >/dev/null 2>&1; then
        steamos-readonly disable >/dev/null 2>&1 || true
    fi
    if mz0380_steamos_rootfs_locked && command -v btrfs >/dev/null 2>&1; then
        btrfs property set -ts / ro false >/dev/null 2>&1 || true
    fi

    if mz0380_steamos_rootfs_locked; then
        mz0380_steamos_log "ERROR: could not unlock the read-only rootfs (steamos-readonly disable failed)."
        return 1
    fi
    return 0
}

# Restore the lock state from before the first mz0380_steamos_unlock().
# Never re-locks a system the user had already unlocked themselves.
mz0380_steamos_relock() {
    [[ "$MZ0380_STEAMOS_ORIG_LOCKED" == "1" ]] || return 0
    mz0380_steamos_rootfs_locked && return 0

    sync 2>/dev/null || true
    if command -v steamos-readonly >/dev/null 2>&1; then
        steamos-readonly enable >/dev/null 2>&1 || true
    fi
    if ! mz0380_steamos_rootfs_locked && command -v btrfs >/dev/null 2>&1; then
        btrfs property set -ts / ro true >/dev/null 2>&1 || true
    fi
    mz0380_steamos_rootfs_locked || \
        mz0380_steamos_log "WARNING: rootfs left writable — re-lock it with: sudo steamos-readonly enable"
    return 0
}

# --- Persistent source tree ------------------------------------------------

# Create /home/mz0380 and point /var/lib/mz0380 at it. Safe to re-run; it is
# how the layout heals itself after an update reset /var.
mz0380_steamos_ensure_layout() {
    local link="$MZ0380_STEAMOS_COMPAT_LINK" target="$MZ0380_STEAMOS_HOME"

    mkdir -p "$target" || return 1

    if [[ -L "$link" ]]; then
        [[ "$(readlink -f "$link")" == "$target" ]] && return 0
        rm -f "$link"
    elif [[ -d "$link" ]]; then
        # A pre-existing real directory (e.g. an older install, or the atomic
        # layout): move its contents into the persistent tree, then replace it.
        cp -a "$link/." "$target/" 2>/dev/null || true
        rm -rf "${link:?}"
    elif [[ -e "$link" ]]; then
        rm -f "$link"
    fi

    mkdir -p "$(dirname "$link")" || return 1
    ln -sfn "$target" "$link" || return 1
    return 0
}

# Warn when /home is not its own filesystem: the tree would then be wiped by
# the next OS update just like everything else under /.
mz0380_steamos_home_is_persistent() {
    local home_src root_src
    home_src=$(findmnt -no SOURCE --target "$MZ0380_STEAMOS_HOME" 2>/dev/null || true)
    root_src=$(findmnt -no SOURCE --target / 2>/dev/null || true)
    [[ -n "$home_src" && -n "$root_src" && "$home_src" != "$root_src" ]]
}

# --- Packages --------------------------------------------------------------

# Headers package matching the running Neptune kernel, e.g.
#   6.16.12-valve24.4-1-neptune-616-gfe14... -> linux-neptune-616-headers
mz0380_steamos_headers_pkg() {
    local kver="${1:-$(uname -r)}" num
    num=$(printf '%s' "$kver" | sed -n 's/.*neptune-\([0-9][0-9]*\).*/\1/p')
    if [[ -n "$num" ]]; then
        printf 'linux-neptune-%s-headers' "$num"
        return 0
    fi
    printf 'linux-headers'
    return 0
}

mz0380_steamos_have_headers() {
    [[ -d "/lib/modules/${1:-$(uname -r)}/build" ]]
}

# SteamOS ships an empty keyring on a fresh image; without this pacman rejects
# every package as "required key missing from keyring".
mz0380_steamos_init_keyring() {
    command -v pacman-key >/dev/null 2>&1 || return 0

    if [[ ! -s /etc/pacman.d/gnupg/trustdb.gpg ]]; then
        mz0380_steamos_log "Initialising the pacman keyring..."
        pacman-key --init >/dev/null 2>&1 || true
    fi
    pacman-key --populate archlinux >/dev/null 2>&1 || true
    pacman-key --populate holo >/dev/null 2>&1 || true
    return 0
}

# pacman with a package cache on /home: /var is a 256 MB partition on SteamOS
# and a kernel-headers download can fill it.
mz0380_steamos_pacman() {
    local cachedir="${MZ0380_STEAMOS_HOME}/pkgcache"
    mkdir -p "$cachedir" 2>/dev/null || cachedir="/var/cache/pacman/pkg"
    pacman --cachedir "$cachedir" "$@"
}

mz0380_steamos_clean_pkgcache() {
    rm -rf "${MZ0380_STEAMOS_HOME:?}/pkgcache" 2>/dev/null || true
    return 0
}

# gcc from base-devel is present on a fresh SteamOS image, but the userspace
# C headers that normally ship inside glibc and linux-api-headers are stripped
# from Valve's base squashfs to save space. Kernel module builds need them
# (kbuild's host tools include <stdio.h>).
mz0380_steamos_have_c_headers() {
    [[ -f /usr/include/stdio.h && -f /usr/include/asm/ioctls.h ]]
}

# Install compiler + git if the image (or an update) left us without them.
# Caller must have unlocked the rootfs.
mz0380_steamos_ensure_build_tools() {
    local missing=()

    command -v gcc >/dev/null 2>&1 || missing+=("gcc")
    command -v make >/dev/null 2>&1 || missing+=("make")
    command -v git >/dev/null 2>&1 || missing+=("git")
    mz0380_steamos_have_c_headers || missing+=("glibc" "linux-api-headers")
    [[ ${#missing[@]} -eq 0 ]] && return 0

    mz0380_steamos_log "Installing build tools: ${missing[*]}"
    mz0380_steamos_init_keyring
    if ! mz0380_steamos_pacman -Sy --needed --noconfirm base-devel git >/dev/null 2>&1; then
        # base-devel is a group and can fail on a partially-synced image; try
        # the individual packages before giving up.
        mz0380_steamos_pacman -Sy --needed --noconfirm "${missing[@]}" >/dev/null 2>&1 || true
    fi
    # SteamOS strips /usr/include after glibc and linux-api-headers are marked
    # installed, so --needed skips them. Force a re-extract.
    if ! mz0380_steamos_have_c_headers; then
        mz0380_steamos_pacman -S --noconfirm glibc linux-api-headers >/dev/null 2>&1 || true
    fi
    mz0380_steamos_clean_pkgcache

    missing=()
    command -v gcc >/dev/null 2>&1 || missing+=("gcc")
    command -v make >/dev/null 2>&1 || missing+=("make")
    mz0380_steamos_have_c_headers || missing+=("glibc/linux-api-headers")
    if [[ ${#missing[@]} -gt 0 ]]; then
        mz0380_steamos_log "ERROR: build tools still missing: ${missing[*]}"
        return 1
    fi
    return 0
}

# Install the Neptune headers for the running kernel. Caller must have
# unlocked the rootfs. Returns 1 with an explanation when they cannot be had.
mz0380_steamos_ensure_headers() {
    local kver="${1:-$(uname -r)}" pkg

    mz0380_steamos_have_headers "$kver" && return 0

    pkg="$(mz0380_steamos_headers_pkg "$kver")"
    mz0380_steamos_log "Kernel headers for $kver are missing — installing $pkg"

    mz0380_steamos_init_keyring
    if ! mz0380_steamos_pacman -Sy --needed --noconfirm "$pkg" >/dev/null 2>&1; then
        mz0380_steamos_log "WARNING: could not install $pkg; trying linux-neptune-headers"
        mz0380_steamos_pacman -Sy --needed --noconfirm linux-neptune-headers >/dev/null 2>&1 || true
    fi
    mz0380_steamos_clean_pkgcache

    if mz0380_steamos_have_headers "$kver"; then
        mz0380_steamos_log "Kernel headers installed for $kver"
        return 0
    fi

    mz0380_steamos_log "ERROR: no kernel headers for $kver after installing $pkg."
    mz0380_steamos_log "       If SteamOS was just updated, reboot into the new kernel and retry."
    mz0380_steamos_log "       Manual fix: sudo steamos-readonly disable && sudo pacman -Sy $pkg"
    return 1
}

# Bounded wait for name resolution — the boot service may run before
# NetworkManager has a connection, and pacman needs one after an OS update.
mz0380_steamos_wait_online() {
    local timeout="${1:-90}" waited=0

    if command -v nm-online >/dev/null 2>&1; then
        nm-online -s -q --timeout="$timeout" >/dev/null 2>&1 && return 0
    fi

    while (( waited < timeout )); do
        if getent hosts steamdeck-packages.steamos.cloud >/dev/null 2>&1 || \
           getent hosts archlinux.org >/dev/null 2>&1; then
            return 0
        fi
        sleep 3
        waited=$(( waited + 3 ))
    done
    return 1
}

# --- Userspace tools -------------------------------------------------------

# Create /usr/local/bin/<alias> -> /usr/local/bin/<target> unless the alias
# already belongs to another driver (e.g. sc0710). Shared rule with the
# installer: never replace an alias that resolves to something other than an
# mz0380 binary.
mz0380_steamos_install_alias() {
    local alias_path="/usr/local/bin/$1" target="/usr/local/bin/$2" current

    if [[ -L "$alias_path" ]]; then
        current="$(readlink "$alias_path")"
        [[ "$(basename "$current")" == mz0380-* ]] || return 0
    elif [[ -e "$alias_path" ]]; then
        return 0
    fi
    ln -sfn "$target" "$alias_path"
}

# Re-install the CLI, GUI and aliases into /usr/local/bin from the persistent
# tree. An A/B update empties /usr/local, so the boot service calls this to
# heal it. Mirrors the "Install CLI utility" step of install-mz0380.sh — keep
# both in sync when a new tool is added.
mz0380_steamos_install_tools() {
    local src="${1:-$MZ0380_STEAMOS_HOME}"
    local scripts="$src/scripts"

    [[ -d "$scripts" ]] || return 1
    mkdir -p /usr/local/bin || return 1

    if [[ -f "$scripts/mz0380-cli.sh" ]]; then
        install -m755 "$scripts/mz0380-cli.sh" /usr/local/bin/mz0380-cli || return 1
        mz0380_steamos_install_alias capture-card-cli mz0380-cli || true
    fi
    if [[ -f "$scripts/mz0380-gui" ]]; then
        install -m755 "$scripts/mz0380-gui" /usr/local/bin/mz0380-gui || true
        mz0380_steamos_install_alias capture-card-gui mz0380-gui || true
    fi

    [[ -x /usr/local/bin/mz0380-cli ]]
}

mz0380_steamos_tools_missing() {
    [[ ! -x /usr/local/bin/mz0380-cli ]]
}

# --- Audio configuration ---------------------------------------------------

# The udev rule selects the PipeWire/PulseAudio profile set for the card's
# ALSA device. Both files live under /etc on SteamOS (/usr is replaced on
# every update). NOTE: the /etc/alsa-card-profile location for the profile
# set is untested on real hardware.
MZ0380_UDEV_RULE="/etc/udev/rules.d/90-mz0380.rules"
MZ0380_ETC_PROFILE="/etc/alsa-card-profile/mixer/profile-sets/mz0380-hdmi.conf"

mz0380_steamos_install_audio_config() {
    local src="${1:-$MZ0380_STEAMOS_HOME}"
    local cfg="$src/config"

    [[ -f "$cfg/90-mz0380.rules" && -f "$cfg/mz0380-hdmi.conf" ]] || return 1
    install -Dm644 "$cfg/90-mz0380.rules" "$MZ0380_UDEV_RULE" || return 1
    install -Dm644 "$cfg/mz0380-hdmi.conf" "$MZ0380_ETC_PROFILE" || return 1
    udevadm control --reload >/dev/null 2>&1 || true
    return 0
}

mz0380_steamos_audio_config_missing() {
    [[ ! -f "$MZ0380_UDEV_RULE" || ! -f "$MZ0380_ETC_PROFILE" ]]
}
