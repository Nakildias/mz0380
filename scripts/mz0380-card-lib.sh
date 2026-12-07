#!/bin/bash
# Shared card / IOMMU helpers for the mz0380 installer, CLI, GUI and packaging.
#
# Copyright (c) 2025-2026 Nakildias <nakildiaspro@gmail.com>
#
# The Elgato 4K60 Pro MK.1 shows up as four PCI functions 12ab:0371 behind a
# PCIe switch (subsystem 1cfa:000b = main function, 1cfa:000c = the others).
# Everything here reads sysfs only, so it works without pciutils and as a
# normal user.

MZ0380_PCI_VENDOR="0x12ab"
MZ0380_PCI_DEVICE="0x0371"
MZ0380_CARD_NAME="Elgato 4K60 Pro MK.1"

# Print the sysfs path of every MK.1 PCI function, one per line.
mz0380_pci_functions() {
    local dev
    for dev in /sys/bus/pci/devices/*; do
        [[ -r "$dev/vendor" && -r "$dev/device" ]] || continue
        [[ "$(<"$dev/vendor")" == "$MZ0380_PCI_VENDOR" ]] || continue
        [[ "$(<"$dev/device")" == "$MZ0380_PCI_DEVICE" ]] || continue
        printf '%s\n' "$dev"
    done
}

# Number of MK.1 PCI functions (a complete card has 4).
mz0380_function_count() {
    mz0380_pci_functions | grep -c . || true
}

# Success when at least one MK.1 function is present.
mz0380_card_present() {
    [[ -n "$(mz0380_pci_functions)" ]]
}

# Print the card name when present, nothing otherwise.
mz0380_card_name() {
    mz0380_card_present && printf '%s\n' "$MZ0380_CARD_NAME"
}

# Print the IOMMU domain type the card's functions get:
#   DMA / DMA-FQ   translated DMA: what the driver needs
#   identity       passthrough (iommu=pt): driver refuses to load
#   none           no IOMMU group at all (IOMMU disabled or absent)
# With no card present, report the most common type among all groups so the
# installer can warn before the card is even plugged in.
mz0380_iommu_type() {
    local dev grp
    dev="$(mz0380_pci_functions | head -n 1)"
    if [[ -n "$dev" ]]; then
        if [[ -r "$dev/iommu_group/type" ]]; then
            cat "$dev/iommu_group/type"
        else
            echo "none"
        fi
        return 0
    fi
    grp="$(cat /sys/kernel/iommu_groups/*/type 2>/dev/null | sort | uniq -c | sort -rn | awk 'NR==1 {print $2}')"
    printf '%s\n' "${grp:-none}"
}

# Success when DMA is translated by the IOMMU (the driver will load).
mz0380_iommu_ok() {
    case "$(mz0380_iommu_type)" in
        DMA|DMA-FQ) return 0 ;;
    esac
    return 1
}

# Print short advice on enabling the IOMMU, based on CPU vendor and cmdline.
mz0380_iommu_hint() {
    local cmdline vendor
    cmdline="$(cat /proc/cmdline 2>/dev/null)"
    vendor="$(awk -F': ' '/^vendor_id/ {print $2; exit}' /proc/cpuinfo 2>/dev/null)"

    echo "The MK.1 needs an IOMMU with DMA translation (AMD-Vi / Intel VT-d)."
    echo "Without it the card's firmware would write into real memory, so mz0380 refuses to load."
    if [[ " $cmdline " == *" iommu=pt "* ]]; then
        echo "  - Remove 'iommu=pt' from the kernel command line."
    fi
    if [[ " $cmdline " == *" amd_iommu=off "* || " $cmdline " == *" intel_iommu=off "* ]]; then
        echo "  - Remove 'amd_iommu=off' / 'intel_iommu=off' from the kernel command line."
    fi
    if [[ "$vendor" == "GenuineIntel" && " $cmdline " != *" intel_iommu=on "* ]]; then
        echo "  - Intel: add 'intel_iommu=on' to the kernel command line."
    fi
    echo "  - Enable IOMMU / VT-d / AMD-Vi in the BIOS/UEFI settings."
    echo "  - Check after a reboot: cat /sys/kernel/iommu_groups/*/type  (should show DMA or DMA-FQ)"
}

# Print the card firmware version reported at the last driver load ("30.85"),
# nothing if unknown. Reads the kernel log (needs root on most systems).
mz0380_firmware_version() {
    { dmesg 2>/dev/null || journalctl -k -b --no-pager 2>/dev/null; } |
        sed -n 's/.*mz0380 .*main function: firmware \([0-9]*\.[0-9]*\).*/\1/p' | tail -n 1
}
