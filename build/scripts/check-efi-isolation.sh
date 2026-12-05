#!/usr/bin/env bash
set -Eeuo pipefail

target_root="${1:?target root mount path is required}"
esp_mount="${target_root%/}/boot/efi"

if [[ ! -d /sys/firmware/efi/efivars ]]; then
    echo "NOVA safe installation requires booting the installer in UEFI mode." >&2
    echo "Restart and choose the UEFI entry for the NOVA USB." >&2
    exit 1
fi
if ! mountpoint -q /sys/firmware/efi/efivars; then
    mount -t efivarfs efivarfs /sys/firmware/efi/efivars
fi

if ! command -v efibootmgr >/dev/null 2>&1; then
    echo "efibootmgr is missing from the live environment." >&2
    exit 1
fi

esp_source="$(findmnt --noheadings --raw --output SOURCE --mountpoint "$esp_mount" 2>/dev/null || true)"
if [[ -z "$esp_source" ]]; then
    echo "No dedicated EFI System Partition is mounted at /boot/efi." >&2
    echo "In manual partitioning, create or select a separate FAT32 EFI System Partition for NOVA and mount it at /boot/efi." >&2
    exit 1
fi

esp_source="${esp_source%%[*}"
selected_guid="$(blkid --probe --match-tag PARTUUID --output value "$esp_source" 2>/dev/null || true)"
if [[ -z "$selected_guid" ]]; then
    echo "Could not identify the selected NOVA EFI partition." >&2
    exit 1
fi
selected_guid="${selected_guid,,}"

# These snapshots were taken before Calamares began changing partitions.
# They let this post-partition check identify an ESP/root that belonged to an
# existing OS even if the partition's filesystem has since been reformatted.
if [[ ! -f /run/nova-protected-esp-guids || ! -f /run/nova-protected-root-devices ]]; then
    echo "NOVA's pre-partition OS snapshot is missing; refusing to continue." >&2
    exit 1
fi
if grep -Fxq "$selected_guid" /run/nova-protected-esp-guids; then
    echo "Refusing to continue: the selected EFI partition existed before NOVA partitioning." >&2
    echo "Do not reuse Debian's EFI partition. Create a new, empty ESP for NOVA." >&2
    exit 1
fi

root_source="$(findmnt --noheadings --raw --output SOURCE --mountpoint "$target_root" 2>/dev/null || true)"
if [[ -z "$root_source" ]]; then
    echo "Cannot identify the mounted NOVA root partition." >&2
    exit 1
fi
root_source="${root_source%%[*}"
root_source="$(readlink -f "$root_source")"
if grep -Fxq "$root_source" /run/nova-protected-root-devices; then
    echo "Refusing to continue: the selected NOVA root partition belonged to an existing OS." >&2
    echo "Do not format Debian's root or home partitions." >&2
    exit 1
fi

if [[ "$root_source" == "$(readlink -f "$esp_source")" ]]; then
    echo "NOVA root and EFI partitions must be separate." >&2
    exit 1
fi

esp_type="$(lsblk --noheadings --output PARTTYPE "$esp_source" | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')"
if [[ "$esp_type" != "c12a7328-f81f-11d2-ba4b-00a0c93ec93b" ]]; then
    echo "The selected /boot/efi partition is not a GPT EFI System Partition." >&2
    echo "Select a FAT32 EFI System Partition with the EFI System Partition type." >&2
    exit 1
fi

entries="$(efibootmgr -v)"
boot_current="$(efibootmgr | awk -F': ' '/^BootCurrent:/ {print tolower($2); exit}')"

while IFS= read -r line; do
    [[ "$line" =~ ^Boot([[:xdigit:]]{4})\*? ]] || continue
    entry_id="${BASH_REMATCH[1],,}"
    lower_line="${line,,}"

    # Protect the currently running OS boot entry and common existing OS
    # entries. Their EFI files must never be overwritten by NOVA.
    if [[ "$entry_id" != "$boot_current" ]] &&
       [[ ! "$lower_line" =~ (debian|ubuntu|windows.boot.manager|fedora|opensuse|arch) ]]; then
        continue
    fi

    if [[ "$line" =~ HD\([0-9]+,GPT,([[:xdigit:]-]+), ]]; then
        existing_guid="${BASH_REMATCH[1],,}"
        if [[ "$existing_guid" == "$selected_guid" ]]; then
            echo "Refusing to install NOVA into an EFI partition already used by an existing OS." >&2
            echo "Selected partition: $esp_source (PARTUUID $selected_guid)" >&2
            echo "Protected firmware entry: $line" >&2
            echo "Create/use a separate EFI System Partition for NOVA; do not format Debian's existing EFI partition." >&2
            exit 1
        fi
    fi
done <<< "$entries"

echo "NOVA EFI isolation check passed: selected ESP is separate from detected existing OS boot entries."
