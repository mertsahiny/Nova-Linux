#!/usr/bin/env python3
"""Snapshot existing OS boot partitions before NOVA's partitioning job."""

import os
import re
import subprocess
from pathlib import Path

import libcalamares


EFI_SYSTEM_PARTITION_TYPE = "c12a7328-f81f-11d2-ba4b-00a0c93ec93b"
PROTECTED_ESP_FILE = Path("/run/nova-protected-esp-guids")
PROTECTED_ROOT_FILE = Path("/run/nova-protected-root-devices")


def command_output(*args):
    return subprocess.check_output(args, text=True, stderr=subprocess.STDOUT).strip()


def partition_tag(device, tag):
    return command_output("blkid", "-s", tag, "-o", "value", device).lower()


def existing_efi_partition_guids():
    """Record every ESP already present, including ESPs without NVRAM entries."""
    output = command_output(
        "lsblk", "--noheadings", "--list", "--paths", "--output", "NAME,PARTTYPE"
    )
    guids = set()

    for line in output.splitlines():
        fields = line.split()
        if len(fields) < 2 or fields[1].lower() != EFI_SYSTEM_PARTITION_TYPE:
            continue
        try:
            guids.add(partition_tag(fields[0], "PARTUUID"))
        except subprocess.CalledProcessError:
            raise RuntimeError(f"Could not identify existing EFI partition {fields[0]}.")

    return guids


def existing_efi_entry_guids():
    """Record EFI partitions referenced by current firmware boot entries."""
    if not os.path.isdir("/sys/firmware/efi/efivars"):
        raise RuntimeError("The installer was not booted in UEFI mode.")

    if not os.path.ismount("/sys/firmware/efi/efivars"):
        subprocess.run(
            ["mount", "-t", "efivarfs", "efivarfs", "/sys/firmware/efi/efivars"],
            check=True,
            stdout=subprocess.DEVNULL,
        )

    output = command_output("efibootmgr", "-v")
    guids = set()
    for line in output.splitlines():
        match = re.search(r"HD\(\d+,GPT,([0-9a-fA-F-]+),", line)
        if match:
            guids.add(match.group(1).lower())
    return guids


def detected_os_devices():
    try:
        result = subprocess.run(
            ["os-prober"], check=False, capture_output=True, text=True, timeout=90
        )
    except FileNotFoundError:
        raise RuntimeError("os-prober is missing; refusing an unchecked installation.")

    devices = set()
    for line in result.stdout.splitlines():
        device = line.split(":", 1)[0].strip()
        if device.startswith("/dev/"):
            devices.add(os.path.realpath(device))
    return devices


def run():
    storage = libcalamares.globalstorage

    # Automated erase/replace/alongside modes can repartition a whole disk.
    # Require manual mode before Calamares starts any partition jobs.
    choices = storage.value("partitionChoices") or {}
    if choices.get("install") != "manual":
        return (
            "Choose manual partitioning",
            "NOVA only permits manual partitioning in this safety-first installer. "
            "The erase, replace, and alongside modes are refused so the installer "
            "cannot automatically repartition a disk containing Debian.",
        )

    if storage.value("firmwareType") != "efi":
        return (
            "NOVA requires UEFI mode",
            "Reboot the installer using the UEFI USB entry. Legacy BIOS installation "
            "is intentionally disabled in this safety-first installer.",
        )

    try:
        esp_guids = existing_efi_partition_guids() | existing_efi_entry_guids()
        root_devices = detected_os_devices()
    except (OSError, subprocess.SubprocessError, RuntimeError) as error:
        return (
            "NOVA could not snapshot existing operating systems",
            f"The installer stopped before partitioning because it could not record "
            f"existing EFI/root partitions safely: {error}",
        )

    PROTECTED_ESP_FILE.write_text("".join(f"{guid}\n" for guid in sorted(esp_guids)), encoding="utf-8")
    PROTECTED_ROOT_FILE.write_text("".join(f"{device}\n" for device in sorted(root_devices)), encoding="utf-8")

    libcalamares.utils.debug(
        f"NOVA pre-partition snapshot: {len(esp_guids)} existing ESP(s), "
        f"{len(root_devices)} detected OS root partition(s)."
    )
    return None
