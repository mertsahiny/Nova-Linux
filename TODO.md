# NOVA Linux 0.1.0 — Supernova

## Current build system

- [x] Debian 13 Trixie debootstrap root filesystem
- [x] Shared ISO builder for OpenRC and systemd
- [x] KDE Plasma, GNOME, Xfce, Cinnamon, LXQt, LXDE and MATE targets
- [x] BIOS/UEFI hybrid ISO generation with GRUB
- [x] SquashFS live filesystem
- [x] Calamares branding and installer launcher
- [x] Live user and automatic graphical login
- [x] NetworkManager and common Wi-Fi firmware packages
- [x] SHA-256 checksum generation
- [x] Separate OpenRC and systemd GitHub Actions workflows

## Release-blocking QA

- [ ] Build all 14 init/desktop combinations successfully
- [ ] Boot-test all 14 images in QEMU (not only KDE)
- [ ] Test Calamares installation to a disposable VM disk for both init systems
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

- GNOME on OpenRC remains experimental.
- A successful ISO build does not prove hardware compatibility.
- QEMU serial boot checks do not prove that a graphical session or installer works.
- PipeWire startup and audio behavior still require explicit OpenRC testing.
- No claim of physical hardware testing should be made until the relevant device has been tested.
