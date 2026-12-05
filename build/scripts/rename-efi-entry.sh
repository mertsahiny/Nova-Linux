#!/usr/bin/env bash
set -Eeuo pipefail

target_root="${1:?target root mount path is required}"
if [[ ! -d /sys/firmware/efi/efivars ]]; then
    echo "NOVA EFI entry rename requires UEFI firmware mode." >&2
    exit 1
fi
if ! mountpoint -q /sys/firmware/efi/efivars; then
    mount -t efivarfs efivarfs /sys/firmware/efi/efivars
fi
esp_mount="${target_root%/}/boot/efi"

esp_source="$(findmnt --noheadings --raw --output SOURCE --mountpoint "$esp_mount" 2>/dev/null || true)"
if [[ -z "$esp_source" ]]; then
    echo "Cannot locate NOVA's mounted EFI System Partition." >&2
    exit 1
fi
esp_source="${esp_source%%[*}"
selected_guid="$(blkid --probe --match-tag PARTUUID --output value "$esp_source" 2>/dev/null || true)"
if [[ -z "$selected_guid" ]]; then
    echo "Cannot identify NOVA's EFI System Partition." >&2
    exit 1
fi
selected_guid="${selected_guid,,}"

entries="$(efibootmgr -v)"
renamed=0

while IFS= read -r line; do
    [[ "$line" =~ ^Boot([[:xdigit:]]{4})\*? ]] || continue
    entry_id="${BASH_REMATCH[1]}"
    lower_line="${line,,}"

    if [[ "$lower_line" =~ (debian|\\efi\\debian\\grubx64.efi|\\efi\\debian\\shimx64.efi) ]] &&
       [[ "$line" =~ HD\([0-9]+,GPT,([[:xdigit:]-]+), ]]; then
        entry_guid="${BASH_REMATCH[1],,}"
        if [[ "$entry_guid" == "$selected_guid" ]]; then
            efibootmgr --bootnum "$entry_id" --label "NOVA"
            renamed=$((renamed + 1))
        fi
    fi
done <<< "$entries"

if (( renamed == 0 )); then
    # Permit a rerun if the entry was already renamed successfully.
    if grep -iE "^Boot[[:xdigit:]]{4}\*? NOVA .*HD\([0-9]+,GPT,${selected_guid}," <<< "$entries" >/dev/null; then
        echo "NOVA firmware entry is already named NOVA."
        exit 0
    fi
    echo "GRUB installed, but no matching EFI NVRAM entry could be renamed." >&2
    echo "Check efibootmgr -v and the Calamares bootloader log before rebooting." >&2
    exit 1
fi

echo "Renamed $renamed NOVA EFI boot entry to NOVA."
