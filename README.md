# Linux driver for the Elgato 4K60 Pro MK.1

[![License: GPL v2](https://img.shields.io/badge/License-GPL%20v2-blue.svg)](https://github.com/Nakildias/mz0380/blob/main/LICENSE)
[![Status](https://img.shields.io/badge/Status-Experimental-orange)](#known-limitations)
[![GitHub issues](https://img.shields.io/github/issues/Nakildias/mz0380)](https://github.com/Nakildias/mz0380/issues)

V4L2 + ALSA kernel driver for the first generation of the Elgato Game Capture 4K60 Pro
(PCI ID `12ab:0371`, YUAN "MZ0380"). The card works in OBS, ffmpeg and any other
V4L2/PipeWire application: picture and HDMI audio, up to 3840×2160 @ 60 Hz.

> **Status: experimental.** Tested on one card in one machine. Please read
> [Requirements](#requirements) and [Known limitations](#known-limitations) first.

The **4K60 Pro MK.2**, **4K Pro** and **Cam Link Pro** (`12ab:0710`) are a different chip and
are handled by **[sc0710](https://github.com/Nakildias/sc0710)**, not by this driver.
You don't need to pick the right one yourself: **the install command of either repository installs
the driver your card needs** (see [Automatic installation](#automatic-installation-recommended)).

## Is this my card?

```
$ lspci -nn | grep 12ab
08:00.0 Multimedia controller [0480]: YUAN High-Tech Development Co., Ltd. Device [12ab:0371]
09:00.0 Multimedia controller [0480]: YUAN High-Tech Development Co., Ltd. Device [12ab:0371]
0a:00.0 Multimedia controller [0480]: YUAN High-Tech Development Co., Ltd. Device [12ab:0371]
0b:00.0 Multimedia controller [0480]: YUAN High-Tech Development Co., Ltd. Device [12ab:0371]
```

Four functions `12ab:0371` behind a Pericom PCIe switch = MK.1. The card is really four
small ARM SoCs; each one captures a vertical quarter of the picture. The driver joins the
four stripes into one frame.

| Card | PCI ID | Driver |
|------|--------|--------|
| **Elgato 4K60 Pro MK.1** | `12ab:0371` (subsystems `1cfa:000b`, `1cfa:000c`) | **mz0380** (this repository) |
| Elgato 4K60 Pro MK.2 | `12ab:0710` (`1cfa:000e`) | [sc0710](https://github.com/Nakildias/sc0710) |
| Elgato 4K Pro | `12ab:0710` (`1cfa:0012`) | [sc0710](https://github.com/Nakildias/sc0710) |
| Elgato Cam Link Pro | `12ab:0710` (`1cfa:0011`) | [sc0710](https://github.com/Nakildias/sc0710) |

## What works

| | |
|---|---|
| Video | `/dev/videoN`, YUV 4:2:0 (I420), BT.709 limited range, size follows the HDMI source |
| Tested modes | 2560×1440 @ 60, 3840×2160 @ 60; the card also reported 1080p60/120 and 2160p30 correctly in earlier protocol tests |
| Audio | ALSA capture device "Elgato 4K60 Pro MK.1", 48 kHz, 16 bit, stereo |
| PipeWire | source "Elgato 4K60 Pro MK.1 HDMI" (with the included profile) |
| Format change | detected, stream stopped at once, new format announced after 3 s of stable signal (`V4L2_EVENT_SOURCE_CHANGE`) |
| DV timings | `QUERY_DV_TIMINGS`, `G_DV_TIMINGS` report the incoming mode |
| Reload | `rmmod` / `modprobe` works without power cycle |

## Requirements

* **An active IOMMU with DMA translation (AMD-Vi or Intel VT-d). The driver refuses to load without it.**
  When bus mastering is enabled, the card firmware writes once to bus address `0x60000000`.
  With the IOMMU this write is blocked (you will see one harmless `IO_PAGE_FAULT … address=0x60000000`
  per function, only on the first load after power-on). Without an IOMMU it would overwrite real
  memory of your computer.
  * Check: `cat /sys/kernel/iommu_groups/*/type` should show `DMA` or `DMA-FQ` (not `identity`).
  * Most distributions enable this by default on AMD; on Intel you may need `intel_iommu=on`.
    `iommu=pt` or `amd_iommu=off` on the kernel command line disables it.
  * The module parameter `allow_no_iommu=1` overrides the check. **Don't**, unless you know
    exactly what you are doing.
* Card firmware **30.85** (what Elgato's Windows driver 1.1.0.194 installs). Other versions are
  refused; the driver never flashes the card.
* Kernel headers. Tested on kernel 6.12 (Debian 13, gcc); also builds on 7.3 (Arch, CachyOS/clang).
* Secure Boot: modules must be signed (DKMS can do this with a MOK key).

## Installation

### Automatic installation (recommended)

Unified installer — auto-detects atomic vs standard distros. Supported on Arch, Debian/Ubuntu,
Fedora, Fedora Atomic (Bazzite, Silverblue, Bluefin, Aurora) and SteamOS.

```bash
sudo bash -c "$(curl -fsSL https://raw.githubusercontent.com/Nakildias/mz0380/main/scripts/install-mz0380.sh)"
```

**Works for both drivers.** The installer checks which card is in the machine first:

| Card found | What happens |
|------------|--------------|
| 4K60 Pro MK.1 | Installs mz0380 |
| MK.2 / 4K Pro / Cam Link Pro | Hands over to the [sc0710](https://github.com/Nakildias/sc0710) installer |
| Both | Installs mz0380, then sc0710 |
| None (card not installed yet) | Installs mz0380; add `--driver sc0710` (or `--driver both`) to choose |

To pass the option through the one-liner:

```bash
sudo bash -c "$(curl -fsSL https://raw.githubusercontent.com/Nakildias/mz0380/main/scripts/install-mz0380.sh)" _ --driver sc0710
```

The sc0710 repository's install command behaves the same way. The AUR packages are per driver
(`mz0380-dkms-git`, `sc0710-dkms-git`); the mz0380 package prints a note if it finds an sc0710 card.

The installer checks for the card and for a working IOMMU **before** building. Without DMA
translation it explains how to enable it and stops unless you choose to continue.

**Standard distros** get DKMS (optional) or a manual module build, `mz0380-cli`, `mz0380-gui`,
the PipeWire audio profile and udev rule.

**Atomic distros** get:
- Driver source at `/var/lib/mz0380/` (persists across `rpm-ostree` updates; `/home/mz0380` on SteamOS)
- `mz0380-build.service` — rebuilds and loads the module on each boot
- `mz0380-cli` with atomic-specific commands (`--rebuild`)
- The audio profile under `/etc/alsa-card-profile/mixer/profile-sets/` (`/usr` is read-only).
  This location is untested; please report whether the "HDMI input" profile shows up.

The module is **not** added to `modules-load.d`: it loads automatically through its PCI ID
when the card is present.

### Arch Linux (AUR)

```bash
yay -S mz0380-dkms-git
```

The AUR package installs the DKMS module, `mz0380-cli`, `mz0380-gui`, the audio profile and
udev rule, and a desktop launcher. After install it checks the IOMMU and loads the driver if the
card is present.

### NixOS (flakes)

Add `github:Nakildias/mz0380` as a flake input and import `mz0380.nixosModules.default`:

```nix
{
  inputs.mz0380.url = "github:Nakildias/mz0380";

  outputs = { self, nixpkgs, mz0380 }: {
    nixosConfigurations.<your-hostname> = nixpkgs.lib.nixosSystem {
      modules = [ mz0380.nixosModules.default ];
    };
  };
}
```

Host configuration:

```nix
hardware.mz0380.enable = true;              # kernel module + mz0380-cli + audio profile

# Intel only, if the IOMMU is not on by default:
# boot.kernelParams = [ "intel_iommu=on" ];

# Optional:
# hardware.mz0380.cli.enable = false;          # module only, no CLI
# hardware.mz0380.audioProfile.enable = false; # no PipeWire profile / udev rule
```

### Manual compilation

1. **Install dependencies**
   - **Arch:** `sudo pacman -S base-devel linux-headers git`
   - **Debian/Ubuntu:** `sudo apt install build-essential linux-headers-$(uname -r) git`
   - **Fedora/RHEL:** `sudo dnf install kernel-devel kernel-headers gcc make git`

2. **Build and load**
   ```bash
   git clone https://github.com/Nakildias/mz0380
   cd mz0380
   make
   sudo make load
   sudo dmesg | grep mz0380
   ```

3. **Audio profile** (otherwise PipeWire/PulseAudio only offer "Off"/"Pro Audio"):
   ```bash
   sudo install -m644 config/mz0380-hdmi.conf /usr/share/alsa-card-profile/mixer/profile-sets/
   sudo install -m644 config/90-mz0380.rules /etc/udev/rules.d/
   sudo udevadm control --reload
   ```

Expected messages:

```
mz0380 0000:08:00.0: main function: firmware 30.85, status 0xaaaaaaaa
mz0380 0000:09:00.0: secondary function: firmware 30.85, status 0xaaaaaaaa
...
mz0380 0000:08:00.0: ready: video2, audio yes (driver 2026.12.07-1)
mz0380 0000:08:00.0: signal: 3840x2160@60 (total 4400x2250, flags 0x10)
```

Starting the driver resets the card's HDMI input. Your graphics card may see a short hotplug:
the screen connected through the card can go black for a few seconds.

## Driver management (`mz0380-cli`)

Installed by the automatic installer, the AUR package and the NixOS module. Also available as
**`capture-card-cli`**, and the GUI as **`capture-card-gui`** (see [Aliases](#aliases)).

| Command | Alias | Description |
|---------|-------|-------------|
| `--status` | `-s` | Module state, card functions, IOMMU, card firmware, video/audio device, signal, DKMS or build service status |
| `--load` | `-l` | Load the module (refuses without IOMMU DMA translation) and explain the result |
| `--unload` | `-u` | Unload the module (stops PipeWire consumers if the module is busy) |
| `--restart` | | Unload and load again |
| `--debug` | `-d` | Toggle verbose `dmesg` logging (dynamic debug) |
| `--gui` | `-g` | Open the driver manager GUI (`mz0380-gui`) |
| `--update` | `-U` | Pull the latest source, rebuild and reload |
| `--rebuild` | | *(Atomic only)* Force rebuild the module for the running kernel |
| `--dump` | | Save a debug report to the Desktop (`mz0380-dump-DD-MM-YYYY.txt`) for GitHub issues |
| `--remove` | `-r`, `-R` | Uninstall driver, CLI, GUI, services and config files |
| `--version` | `-v` | Show installed driver version |
| `--help` | `-h` | Show all options |

### Driver manager GUI (`mz0380-gui`)

A small window (PySide6) with load / unload / restart, status, debug toggle, update, dump and
remove, plus card, IOMMU and video device state. Open it from the application menu or with
`mz0380-cli --gui`.

### Aliases

`capture-card-cli` and `capture-card-gui` are generic names shared with the
[sc0710](https://github.com/Nakildias/sc0710) driver tools. The installer and the AUR package
create them only if the name is free or already points to mz0380, and never replace an alias
that belongs to another driver. Uninstalling removes them only if they point to mz0380.

### Verify complete removal

After `mz0380-cli --remove`:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/Nakildias/mz0380/main/scripts/check-mz0380-removal.sh)"
```

It checks the module, DKMS, CLI/GUI, aliases, services, config files and logs. No clone or sudo
required. Exits `0` when fully clean.

## Troubleshooting

| Problem | What to try |
|---------|-------------|
| **"no IOMMU DMA translation … Refusing to load"** | See [Requirements](#requirements): enable IOMMU/VT-d/AMD-Vi in the BIOS, remove `iommu=pt`, add `intel_iommu=on` on Intel |
| **"card does not respond (command 1)"** | The card was reset (VFIO, suspend attempt, bus reset). Shut down completely, wait a few seconds, power on |
| **"unsupported firmware"** | Only firmware 30.85 is supported (Elgato Windows driver 1.1.0.194). The driver never flashes the card |
| **No `/dev/video*`** | `sudo dmesg \| grep mz0380`; all four functions must be found (`mz0380-cli --status`) |
| **Audio source missing in OBS / only "Pro Audio"** | The audio profile or udev rule is missing: reinstall, or see [Manual compilation](#manual-compilation) step 3 |
| **Module won't unload** | `mz0380-cli --unload` stops PipeWire first; close OBS etc. |
| **CachyOS EAC kernel** (`…-cachyos-eac`): "headers missing", module won't load | Not supported: this kernel only loads modules signed by CachyOS. Boot the regular `linux-cachyos` kernel to use the card ([CachyOS wiki](https://wiki.cachyos.org/configuration/easy_anti_cheat/)) |
| **Atomic: module not built after kernel update** | `sudo mz0380-cli --rebuild` or `journalctl -u mz0380-build.service -b` |

For GitHub issues, attach the output of `mz0380-cli --dump`.

## Usage

### OBS

* **Video:** Sources → + → *Video Capture Device (V4L2)* → device *Elgato 4K60 Pro MK.1*.
  Video format *YUV 4:2:0*, colour range *Limited*.
  Recommended: Settings → Advanced → Colour space *Rec. 709*, range *Limited*;
  Settings → Video → base resolution = source resolution, 60 FPS.
* **Audio:** Sources → + → *Audio Input Capture (PulseAudio)* → *Elgato 4K60 Pro MK.1 HDMI*.
  (Not *Audio Output Capture* and not *Desktop Audio*.)
* **After the source changes its resolution** OBS keeps waiting for the old size and shows black.
  Select another device in the source properties and back again (or re-add the source).

### ffmpeg / command line

```sh
ffmpeg -f v4l2 -i /dev/video2 -frames:v 120 -c:v rawvideo test.nut      # 2 s of video
arecord -D hw:MK1 -f S16_LE -r 48000 -c 2 -d 5 test.wav                  # 5 s of audio
ffplay -f v4l2 -i /dev/video2 -vf setparams=colorspace=bt709:range=tv    # live view
```

The video device can only be streamed by one program at a time; the audio device can be
open while video is streaming (and vice versa).

## Known limitations

* **No suspend / hibernate while the driver is loaded.** The card's SoCs do not survive power
  state D3 or a PCI bus reset: afterwards they stop answering until the PC is switched off completely.
  The driver keeps the card in D0, disables all reset methods and blocks system suspend.
* **After the card was used by VFIO** (VM passthrough) or reset in any other way, a full power cycle
  is needed before this driver can talk to it again ("card does not respond (command 1)").
* **Not on the CachyOS Easy Anti-Cheat kernel** (`linux-cachyos-eac`): it only loads modules signed
  by CachyOS. Boot the regular kernel to capture; the installer and `mz0380-cli` explain this when
  they detect the EAC kernel.
* Format change needs the application to restart streaming (see OBS above).
* Only firmware 30.85 is accepted.
* Only progressive modes; interlaced input, HDR and HDCP-protected sources were not tested.
* No EDID control: the card's HDMI pass-through presents its own EDID, so the monitor connected to
  the output decides which modes your graphics card offers.
* Audio: only the HDMI stereo stream (48 kHz).
* Timestamps are taken when the frame is complete in the driver (all four stripes), not from the card.

## How this driver was made

There is no documentation for the MK.1. The protocol was worked out by Vijabei by

1. static analysis of Elgato's Windows driver (`eMZ0380.X64.SYS`) and of the card firmware,
2. passing the card to a Windows VM (VFIO) with a patched QEMU that logged every register access
   of the official driver,
3. a user-space VFIO prototype that reproduced capture natively,
4. the kernel driver, which follows the prototype command by command.

Only commands that the Windows driver uses in normal operation are sent. Firmware download
commands are never sent.

## Help wanted

The maintainer of this fork does not own an MK.1, so every hardware report helps. Please
[open an issue](https://github.com/Nakildias/mz0380/issues) with your distribution, kernel version,
mainboard, CPU (AMD/Intel) and attach `mz0380-cli --dump` (or at least the `mz0380` lines from `dmesg`).

## Credits and copyright

This fork is maintained by **[Nakildias](https://github.com/Nakildias)** (`nakildiaspro@gmail.com`).

* The driver was written by **[Vijabei (@Vijabei)](https://github.com/Vijabei)**, who reverse
  engineered the MK.1 protocol and tested the driver on real hardware. Original repository:
  [Vijabei/elgato-4k60pro-mk1-linux](https://github.com/Vijabei/elgato-4k60pro-mk1-linux).

The kernel module is GPL-2.0-only. The original copyright notice is preserved in the source file;
modifications in this fork are attributed separately. See **[COPYRIGHT](COPYRIGHT)** for details.

This project is not affiliated with or endorsed by Elgato, Corsair, or YUAN.
"Elgato" and "4K60 Pro" are trademarks of their owners.
