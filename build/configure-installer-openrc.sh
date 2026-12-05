#!/usr/bin/env bash
set -Eeuo pipefail

if [[ "$EUID" -ne 0 ]]; then
    echo "ERROR: NOVA Calamares configuration must run as root." >&2
    exit 1
fi

SETTINGS="/etc/calamares/settings.conf"
BRANDING_SOURCE="/usr/share/nova/calamares"

echo "==> Configuring the Debian Calamares modules for NOVA"

if [[ ! -s "$SETTINGS" ]]; then
    echo "ERROR: Debian's Calamares settings.conf is missing." >&2
    exit 1
fi

for module_config in mount.conf unpackfs.conf users.conf bootloader.conf; do
    if [[ ! -s "/etc/calamares/modules/$module_config" ]]; then
        echo "ERROR: Required Calamares module configuration is missing: $module_config" >&2
        exit 1
    fi
done

# Replace Debian's generic partition and bootloader defaults with NOVA's
# non-destructive partition defaults and isolated UEFI bootloader setup.
for nova_config in partition.conf bootloader.conf nova-efi-check.conf nova-efi-rename.conf nova-live-cleanup.conf; do
    if [[ ! -s "$BRANDING_SOURCE/$nova_config" ]]; then
        echo "ERROR: NOVA Calamares configuration is missing: $nova_config" >&2
        exit 1
    fi
    install -m 0644 "$BRANDING_SOURCE/$nova_config" "/etc/calamares/modules/$nova_config"
done

if [[ ! -x /usr/local/lib/nova/configure-calamares-settings.py ]]; then
    echo "ERROR: NOVA Calamares settings configurator is missing." >&2
    exit 1
fi
python3 /usr/local/lib/nova/configure-calamares-settings.py "$SETTINGS"

SHELLPROCESS_MODULE="$(find /usr/lib -path '*/calamares/modules/shellprocess/module.desc' -print -quit)"
if [[ -z "$SHELLPROCESS_MODULE" ]]; then
    echo "ERROR: Calamares shellprocess module is missing; NOVA install safety checks cannot run." >&2
    exit 1
fi

NOVA_GUARD_MODULE="/usr/lib/calamares/modules/nova-efi-guard/module.desc"
if [[ ! -s "$NOVA_GUARD_MODULE" || ! -s "/usr/lib/calamares/modules/nova-efi-guard/main.py" ]]; then
    echo "ERROR: NOVA's pre-partition disk isolation module is missing." >&2
    exit 1
fi
command -v efibootmgr >/dev/null 2>&1
command -v os-prober >/dev/null 2>&1

SERVICES_MODULE="$(find /usr/lib -path '*/calamares/modules/services-openrc/module.desc' -print -quit)"
if [[ -z "$SERVICES_MODULE" ]]; then
    echo "ERROR: Calamares was built without its OpenRC services module." >&2
    exit 1
fi

# NOVA uses OpenRC. Ensure Calamares enables services through rc-update
# instead of trying to manipulate systemd units in the installed system.
if grep -q 'services-systemd' "$SETTINGS"; then
    sed -i 's/services-systemd/services-openrc/g' "$SETTINGS"
fi
if ! grep -q 'services-openrc' "$SETTINGS"; then
    echo "ERROR: Calamares settings do not include the OpenRC services module." >&2
    exit 1
fi

DISPLAY_MANAGER_SERVICE="${NOVA_DISPLAY_MANAGER_SERVICE:-sddm}"
case "$DISPLAY_MANAGER_SERVICE" in
    sddm|lightdm|gdm3) ;;
    *)
        echo "ERROR: Unsupported NOVA display manager service: $DISPLAY_MANAGER_SERVICE" >&2
        exit 1
        ;;
esac

# Ensure the installed system enables the same core services and display
# manager as the live edition. Calamares runs rc-update in the target root.
cat > /etc/calamares/modules/services-openrc.conf <<EOF
initdDir: /etc/init.d
runlevelsDir: /etc/runlevels
services:
  - name: dbus
    mandatory: true
  - name: elogind
    mandatory: true
  - name: network-manager
    mandatory: true
  - name: bluetooth
    mandatory: true
  - name: $DISPLAY_MANAGER_SERVICE
    mandatory: true
disable: []
EOF

if [[ ! -s "$BRANDING_SOURCE/branding.desc" || ! -s "$BRANDING_SOURCE/stylesheet.qss" || ! -s "$BRANDING_SOURCE/nova-welcome.png" ]]; then
    echo "ERROR: NOVA Calamares branding assets are incomplete." >&2
    exit 1
fi

install -d -m 0755 /etc/calamares/branding/nova
install -m 0644 "$BRANDING_SOURCE/branding.desc" /etc/calamares/branding/nova/branding.desc
install -m 0644 "$BRANDING_SOURCE/stylesheet.qss" /etc/calamares/branding/nova/stylesheet.qss
install -m 0644 "$BRANDING_SOURCE/nova-welcome.png" /etc/calamares/branding/nova/nova-welcome.png

if grep -qE '^branding:' "$SETTINGS"; then
    sed -i -E 's/^branding:.*/branding: nova/' "$SETTINGS"
else
    printf '\nbranding: nova\n' >> "$SETTINGS"
fi

grep -qE '^branding:[[:space:]]+nova$' "$SETTINGS" || {
    echo "ERROR: Failed to select NOVA Calamares branding." >&2
    exit 1
}

DESKTOP_SOURCE="/usr/share/applications/calamares-install-debian.desktop"
DESKTOP_TARGET="/usr/share/applications/nova-installer.desktop"

if [[ ! -s "$DESKTOP_SOURCE" ]]; then
    echo "ERROR: Debian's Calamares launcher is missing." >&2
    exit 1
fi

install -m 0644 "$DESKTOP_SOURCE" "$DESKTOP_TARGET"
sed -i \
    -e 's/^Name=.*/Name=Install NOVA Linux/' \
    -e 's/^GenericName=.*/GenericName=System Installer/' \
    -e 's/^Comment=.*/Comment=Install NOVA Linux on this computer/' \
    -e 's/^Icon=.*/Icon=calamares/' \
    "$DESKTOP_TARGET"

# Keep Debian's original launcher and desktop-icon autostart from appearing
# alongside the NOVA-branded launcher.
if [[ -f "$DESKTOP_SOURCE" ]]; then
    if grep -q '^NoDisplay=' "$DESKTOP_SOURCE"; then
        sed -i 's/^NoDisplay=.*/NoDisplay=true/' "$DESKTOP_SOURCE"
    else
        printf '\nNoDisplay=true\n' >> "$DESKTOP_SOURCE"
    fi
fi
rm -f /etc/xdg/autostart/calamares-desktop-icon.desktop

echo "==> NOVA Calamares branding and launcher configured"
