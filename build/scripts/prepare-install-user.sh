#!/usr/bin/env bash
set -Eeuo pipefail

# This runs in the installed target immediately before Calamares creates the
# selected account. Remove the temporary live account first, so a user may
# legitimately choose "nova-live" as their permanent username.
if id nova-live >/dev/null 2>&1; then
    userdel --remove nova-live
    groupdel nova-live 2>/dev/null || true
fi
rm -f /etc/sudoers.d/90-nova-live

# Disable live-session autologin in the installed system.
rm -f /etc/sddm.conf.d/nova.conf
rm -f /etc/lightdm/lightdm.conf.d/50-nova.conf
if [[ -f /etc/gdm3/daemon.conf ]]; then
    sed -i '/^AutomaticLoginEnable=True$/d; /^AutomaticLogin=nova-live$/d' /etc/gdm3/daemon.conf
fi

# The installer launcher is only useful in the live environment.
rm -f /usr/share/applications/nova-installer.desktop

echo "NOVA live-session account removed; Calamares can now create the real user."
