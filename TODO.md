# NOVA Linux 0.1.0 — Supernova

## Current build system

- [x] Debian 13 Trixie debootstrap root filesystem
- [x] Shared ISO builder for OpenRC and systemd
- [x] KDE Plasma, GNOME, Xfce, Cinnamon, LXQt, LXDE, MATE and Hyprland targets
- [x] BIOS/UEFI hybrid ISO generation with GRUB
- [x] SquashFS live filesystem
- [x] Calamares branding and installer launcher
- [x] Live user and automatic graphical login
- [x] NetworkManager and common Wi-Fi firmware packages
- [x] SHA-256 checksum generation
- [x] Separate OpenRC and systemd GitHub Actions workflows

## Release-blocking QA

- [ ] Build all 16 init/desktop combinations successfully
- [ ] Boot-test all 14 images in QEMU (not only KDE)
- [ ] Test Calamares installation to a disposable UEFI VM disk for both init systems
- [ ] Verify NOVA UEFI NVRAM entry is renamed to NOVA and Debian entry remains unchanged
- [ ] Verify pre-partition guard refuses the current/known OS ESP and detected OS root partitions
- [ ] Verify a fresh NOVA ESP and root partition install completes without touching Debian partitions
- [ ] Verify installed system boots after Calamares installation
- [ ] Verify Wi-Fi on Intel, Realtek, Atheros, Broadcom and MediaTek adapters
- [ ] Verify Bluetooth service and device discovery
- [ ] Verify audio output/input on OpenRC and systemd
- [ ] Verify NetworkManager applet appears and can connect in every desktop
- [ ] Verify LXDE and LXQt wallpaper after fresh live boot and after installation
- [ ] Verify polkit authentication prompts in every desktop
- [ ] Verify suspend/resume and shutdown/reboot
- [ ] Verify keyboard layouts, locale and timezone selection in Calamares
- [ ] Publish release notes and checksums only after tests pass

## Known limitations

- The current installer intentionally requires UEFI and a separate, empty GPT EFI System Partition for NOVA.
- The Debian GRUB EFI binary uses the EFI/debian directory internally; NOVA isolates that directory on its own ESP and renames the firmware boot entry to NOVA.
- Legacy BIOS installation and Secure Boot have not yet been validated.

- GNOME on OpenRC remains experimental.
- Hyprland uses Debian Trixie Backports and still needs graphical-session testing on both init systems.
- A successful ISO build does not prove hardware compatibility.
- QEMU serial boot checks do not prove that a graphical session or installer works.
- PipeWire startup and audio behavior still require explicit OpenRC testing.
- No claim of physical hardware testing should be made until the relevant device has been tested.
