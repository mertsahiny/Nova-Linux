# Installing NOVA Linux alongside Debian

NOVA is based on Debian 13 Trixie and has its own system identity. The current installer is designed for UEFI systems and uses a separate EFI System Partition (ESP), so it does not overwrite Debian's EFI boot files.

## Before installing

- Back up important files before changing partitions.
- Boot the NOVA USB using its UEFI boot-menu entry, not its legacy/CSM entry.
- Use a GPT-partitioned disk.
- Keep Debian's existing root, home, and EFI partitions unchanged.
- Make free space available for NOVA before opening the installer.

## Recommended partition layout

For a same-disk dual-boot setup, use free space to create:

| Partition | Suggested size | Filesystem/type | Mount point |
|---|---:|---|---|
| NOVA EFI System Partition | 512 MiB | FAT32, EFI System Partition | /boot/efi |
| NOVA root | 40 GiB or more | ext4 | / |

The NOVA EFI partition must be separate from the EFI partition used by Debian. Do not select Debian's existing EFI partition for formatting. The root partition must also be new space, not Debian's existing root or home partition.

In Calamares, choose manual partitioning, select the new NOVA partitions, assign the mount points shown above, and review the summary carefully. Only the new NOVA partitions should be marked for formatting. The installer blocks the automated erase, replace, and alongside choices before any partition changes are applied.

## Boot menu

The installer uses Debian's GRUB EFI binary, whose internal EFI directory is hardcoded to EFI/debian. To keep the binary working without touching Debian's EFI partition, NOVA uses its own separate ESP. After GRUB is installed, the installer renames the corresponding UEFI firmware entry to NOVA.

The NOVA GRUB menu identifies the system as NOVA Linux. NOVA also enables os-prober so its GRUB menu can detect other operating systems where supported.

## Safety checks

Before Calamares applies partition changes, NOVA requires manual partitioning and snapshots existing EFI partitions and detected OS roots. After Calamares processes the partition plan and mounts the selected filesystems, NOVA checks that:

- The installer was booted in UEFI mode.
- Manual partitioning was explicitly selected; automated erase, replace, and alongside modes are refused.
- The selected EFI partition is a GPT EFI System Partition.
- The selected EFI partition is not the ESP used by the current or known existing OS boot entries.
- The selected root partition is not detected by os-prober as an existing operating system.

**The Calamares summary is critical:** inspect it before confirming installation. If Debian's EFI, root, home, or any other existing partition is marked for formatting or deletion, cancel immediately. The post-partition checks are an additional stop, not a substitute for reviewing the summary; Calamares may already have applied the partition operations by the time those checks run.

If these checks cannot be completed, the installer stops rather than proceeding with an unchecked disk layout.

## Important limitations

- The current safety-first installer requires UEFI. Legacy BIOS installation is intentionally blocked because installing a BIOS GRUB bootloader to a shared disk can replace the existing bootloader.
- The separate ESP requirement is deliberate. Do not bypass the isolation check or manually reuse Debian's EFI partition.
- The checks reduce the risk of overwriting another OS, but they cannot protect unrelated files on a partition that the user explicitly marks for formatting. Always review the partition summary and keep a backup.
- Secure Boot support has not yet been validated.
