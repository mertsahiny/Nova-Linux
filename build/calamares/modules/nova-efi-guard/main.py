#!/usr/bin/env python3
"""Prevent NOVA's installer from reusing another OS's EFI or root partition."""

import os
import re
import subprocess
import tempfile

import libcalamares


EFI_SYSTEM_PARTITION_TYPE = "c12a7328-f81f-11d2-ba4b-00a0c93ec93b"
PROTECTED_ENTRY_NAMES = re.compile(
    r"(debian|ubuntu|windows boot manager|fedora|opensuse|archlinux|arch linux)", re.IGNORECASE
)


def command_output(*args):
    return subprocess.check_output(args, text=True, stderr=subprocess.STDOUT).strip()


def partition_tag(device, tag):
    return command_output("blkid", "-s", tag, "-o", "value", device).lower()


def efi_entry_partition_guids():
    if not os.path.isdir("/sys/firmware/efi/efivars"):
        raise RuntimeError("The installer was not booted in UEFI mode.")

    if not os.path.ismount("/sys/firmware/efi/efivars"):
        subprocess.run(
            ["mount", "-t", "efivarfs", "efivarfs", "/sys/firmware/efi/efivars"],
            check=True,
            stdout=subprocess.DEVNULL,
        )

    output = command_output("efibootmgr", "-v")
    current_output = command_output("efibootmgr")
    current_match = re.search(r"(?m)^BootCurrent:\s*([0-9a-fA-F]{4})", current_output)
    current_id = current_match.group(1).lower() if current_match else None
    protected = set()

    for line in output.splitlines():
        match = re.match(r"^Boot([0-9a-fA-F]{4})\*?\s+(.*)$", line)
        if not match:
            continue
        entry_id, description = match.group(1).lower(), match.group(2)
        if entry_id != current_id and not PROTECTED_ENTRY_NAMES.search(description):
            continue
        partition_match = re.search(r"HD\(\d+,GPT,([0-9a-fA-F-]+),", line)
        if partition_match:
            protected.add(partition_match.group(1).lower())

    return protected


def existing_efi_files(device):
    # NVRAM entries are not always present (for example, after a firmware
    # reset), so inspect an existing filesystem on the selected ESP too.
    try:
        filesystem = partition_tag(device, "TYPE")
    except subprocess.CalledProcessError:
        filesystem = ""
    if not filesystem:
        return []

    with tempfile.TemporaryDirectory(prefix="nova-esp-check-") as mountpoint:
        mounted = subprocess.run(
            ["mount", "-o", "ro,nosuid,nodev,noexec", device, mountpoint],
            check=False,
            capture_output=True,
            text=True,
        )
        if mounted.returncode != 0:
            raise RuntimeError(
                f"Cannot inspect the existing EFI filesystem on {device}: {mounted.stderr.strip()}"
            )
        try:
            efi_root = os.path.join(mountpoint, "EFI")
            if not os.path.isdir(efi_root):
                return []
            return sorted(os.listdir(efi_root))
        finally:
            subprocess.run(["umount", mountpoint], check=True)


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

    # Do not permit Calamares' automated erase/replace/alongside modes. Those
    # modes can repartition a whole disk before the later checks can protect it.
    choices = storage.value("partitionChoices") or {}
    install_choice = choices.get("install")
    if install_choice != "manual":
        return (
            "Choose manual partitioning",
            "NOVA only permits manual partitioning in this safety-first installer. "
            "The erase, replace, and alongside modes are disabled so the installer "
            "cannot automatically repartition a disk containing Debian.",
        )

    firmware = storage.value("firmwareType")
    if firmware != "efi":
        return (
            "NOVA requires UEFI mode",
            "For safe side-by-side installation, reboot the installer using the UEFI USB entry. "
            "Legacy BIOS installation is not enabled by this safety-first installer.",
        )

    partitions = storage.value("partitions") or []
    esp_mount = storage.value("efiSystemPartition") or "/boot/efi"
    esp = next((p for p in partitions if p.get("mountPoint") == esp_mount), None)
    root = next((p for p in partitions if p.get("mountPoint") == "/"), None)

    if not esp or not esp.get("device"):
        return (
            "NOVA EFI partition is missing",
            "In manual partitioning, assign a separate GPT EFI System Partition to /boot/efi.",
        )
    if not root or not root.get("device"):
        return ("NOVA root partition is missing", "Assign a new partition to the / mount point.")

    esp_device = os.path.realpath(esp["device"])
    root_device = os.path.realpath(root["device"])
    if esp_device == root_device:
        return ("Invalid partition layout", "The EFI System Partition and NOVA root partition must be separate.")

    try:
        esp_type = partition_tag(esp_device, "PARTTYPE")
        if esp_type != EFI_SYSTEM_PARTITION_TYPE:
            return (
                "Invalid EFI partition",
                f"{esp_device} is not a GPT EFI System Partition. Choose a FAT32 EFI System Partition.",
            )

        try:
            esp_filesystem = partition_tag(esp_device, "TYPE")
        except subprocess.CalledProcessError:
            esp_filesystem = ""
        if esp_filesystem and esp_filesystem not in ("vfat", "fat"):
            return (
                "Invalid EFI filesystem",
                f"{esp_device} uses {esp_filesystem}, but NOVA's EFI System Partition must be FAT32.",
            )

        selected_esp_guid = partition_tag(esp_device, "PARTUUID")
        protected_guids = efi_entry_partition_guids()
        if selected_esp_guid in protected_guids:
            return (
                "NOVA EFI partition overlaps another operating system",
                "The selected EFI partition is already used by the running OS or another detected OS. "
                "Do not format or reuse Debian's existing EFI partition. Create a separate EFI System Partition "
                "for NOVA and mount it at /boot/efi.",
            )

        existing_efi = existing_efi_files(esp_device)
        if existing_efi:
            return (
                "NOVA EFI partition is not empty",
                f"The selected EFI partition already contains EFI files: {', '.join(existing_efi)}. "
                "NOVA requires a separate empty EFI System Partition so it cannot overwrite another bootloader.",
            )

        existing_os_devices = detected_os_devices()
        if root_device in existing_os_devices:
            return (
                "NOVA root partition overlaps an existing operating system",
                f"{root_device} contains an operating system detected by os-prober. "
                "Choose a new partition for NOVA instead of formatting an existing OS partition.",
            )
    except (OSError, subprocess.SubprocessError, RuntimeError) as error:
        return (
            "NOVA could not verify disk isolation",
            f"The installer stopped before changing partitions because it could not verify the selected "
            f"EFI/root partitions safely: {error}",
        )

    libcalamares.utils.debug(
        f"NOVA disk-isolation guard passed: root={root_device}, ESP={esp_device}"
    )
    return None
