#!/usr/bin/env bash
set -Eeuo pipefail

# The live account is only for the installer session. Remove it from the
# installed OS so the user selected in Calamares is the only normal account.
if id nova-live >/dev/null 2>&1; then
    userdel --remove nova-live
    groupdel nova-live 2>/dev/null || true
fi
rm -f /etc/sudoers.d/90-nova-live

# Disable live-session autologin on the installed system.
rm -f /etc/sddm.conf.d/nova.conf
rm -f /etc/lightdm/lightdm.conf.d/50-nova.conf
if [[ -f /etc/gdm3/daemon.conf ]]; then
    sed -i '/^AutomaticLoginEnable=True$/d; /^AutomaticLogin=nova-live$/d' /etc/gdm3/daemon.conf
fi

# The installed system must identify itself as NOVA, not as the live session.
grep -q '^ID=nova$' /etc/os-release
grep -q '^ID_LIKE=debian$' /etc/os-release

echo "NOVA installation cleanup completed."
