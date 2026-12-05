#!/usr/bin/env bash
set -Eeuo pipefail

INIT="${NOVA_INIT:-openrc}"
DESKTOP="${NOVA_DESKTOP:-kde}"
ROOTFS="${ROOTFS:-/nova-root-${INIT}-${DESKTOP}}"
ISO_ROOT="${ISO_ROOT:-/nova-iso-${INIT}-${DESKTOP}}"
OUT_DIR="${OUT_DIR:-$PWD/out}"
VERSION="${NOVA_VERSION:-0.1.0}"
ARCH="amd64"
MIRROR="${DEBIAN_MIRROR:-https://deb.debian.org/debian}"

if [[ "$EUID" -ne 0 ]]; then
    echo "ERROR: Run this build script as root." >&2
    exit 1
fi

# This builder deletes and recreates its temporary work directories. Refuse
# unsafe overrides so a typo or accidental ROOTFS=/ cannot erase host data.
if [[ "$ROOTFS" != /nova-root-* || "$ISO_ROOT" != /nova-iso-* ]]; then
    echo "ERROR: ROOTFS must be under /nova-root-* and ISO_ROOT under /nova-iso-*." >&2
    exit 1
fi
if [[ "$ROOTFS" == "$ISO_ROOT" || "$ROOTFS" == "$ISO_ROOT"/* || "$ISO_ROOT" == "$ROOTFS"/* ]]; then
    echo "ERROR: ROOTFS and ISO_ROOT must be separate directories." >&2
    exit 1
fi

for cmd in debootstrap chroot mksquashfs grub-mkrescue xorriso; do
    command -v "$cmd" >/dev/null 2>&1 || {
        echo "ERROR: Missing host dependency: $cmd" >&2
        exit 1
    }
done

cleanup() {
    set +e
    for mountpoint in \
        "$ROOTFS/dev/pts" \
        "$ROOTFS/dev" \
        "$ROOTFS/proc" \
        "$ROOTFS/sys"; do
        if mountpoint -q "$mountpoint"; then
            umount -lf "$mountpoint"
        fi
    done
}
trap cleanup EXIT

echo "==> Cleaning previous build"
rm -rf "$ROOTFS" "$ISO_ROOT"
mkdir -p "$ROOTFS" "$ISO_ROOT/live" "$ISO_ROOT/boot/grub" "$OUT_DIR"

echo "==> Bootstrapping Debian 13 Trixie"

debootstrap \
    --arch="$ARCH" \
    --components=main,contrib,non-free,non-free-firmware \
    trixie "$ROOTFS" "$MIRROR"

echo "==> Configuring repositories"

cat > "$ROOTFS/etc/apt/sources.list" <<'EOF'
deb https://deb.debian.org/debian trixie main contrib non-free non-free-firmware
deb https://deb.debian.org/debian trixie-updates main contrib non-free non-free-firmware
deb https://security.debian.org/debian-security trixie-security main contrib non-free non-free-firmware
EOF

echo "==> Staging NOVA Calamares branding"
install -D -m 0755 "$PWD/build/configure-installer-${INIT}.sh" "$ROOTFS/tmp/nova-configure-installer.sh"
install -D -m 0644 "$PWD/build/calamares/branding.desc" "$ROOTFS/usr/share/nova/calamares/branding.desc"
install -D -m 0644 "$PWD/build/calamares/stylesheet.qss" "$ROOTFS/usr/share/nova/calamares/stylesheet.qss"

if [[ -f "$PWD/Nova Wallpaper.png" ]]; then
    install -D -m 0644 "$PWD/Nova Wallpaper.png" "$ROOTFS/usr/share/nova/calamares/nova-welcome.png"
else
    echo "ERROR: Nova Wallpaper.png is required for the Calamares welcome page." >&2
    exit 1
fi

echo "==> Preparing chroot mounts"

mount --bind /dev "$ROOTFS/dev"
mount --make-rslave "$ROOTFS/dev"
mount --bind /dev/pts "$ROOTFS/dev/pts"
mount -t proc proc "$ROOTFS/proc"
mount -t sysfs sysfs "$ROOTFS/sys"

# Do not bind the host's /run into the chroot.
mkdir -p "$ROOTFS/run"
chmod 0755 "$ROOTFS/run"

cat > "$ROOTFS/usr/sbin/policy-rc.d" <<'EOF'
#!/bin/sh
exit 101
EOF
chmod +x "$ROOTFS/usr/sbin/policy-rc.d"

echo "==> Entering Debian chroot"

chroot "$ROOTFS" env NOVA_INIT="$INIT" NOVA_DESKTOP="$DESKTOP" NOVA_VERSION="$VERSION" /bin/bash -e <<'CHROOT'
export DEBIAN_FRONTEND=noninteractive

echo "==> Updating package lists"
apt-get update

echo "==> Adding Google's official Chrome repository"
apt-get install -y --no-install-recommends ca-certificates curl gnupg
install -d -m 0755 /etc/apt/keyrings
curl -fsSL https://dl.google.com/linux/linux_signing_key.pub | gpg --dearmor --yes -o /etc/apt/keyrings/google-chrome.gpg
chmod 0644 /etc/apt/keyrings/google-chrome.gpg
echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/google-chrome.gpg] https://dl.google.com/linux/chrome/deb/ stable main" > /etc/apt/sources.list.d/google-chrome.list
apt-get update

echo "==> Enabling i386 architecture"
dpkg --add-architecture i386
apt-get update

case "$NOVA_INIT" in
    openrc)
        echo "==> Installing the NOVA OpenRC init stack"
        # Debian Trixie uses sysvinit-core as PID 1 and OpenRC for services.
        apt-get --allow-remove-essential install -y --no-install-recommends \
            openrc sysvinit-core elogind libpam-elogind orphan-sysvinit-scripts \
            live-config live-config-sysvinit systemd-sysv- systemd-
        apt-get check
        command -v rc-update >/dev/null
        dpkg-query -W -f='${Status}' sysvinit-core 2>/dev/null | grep -q "install ok installed"
        dpkg-query -W -f='${Status}' live-config-sysvinit 2>/dev/null | grep -q "install ok installed"
        if readlink -f /sbin/init | grep -q systemd; then
            echo "ERROR: systemd is selected as PID 1 in the OpenRC image." >&2
            exit 1
        fi
        ;;
    systemd)
        echo "==> Installing the NOVA systemd init stack"
        apt-get install -y --no-install-recommends \
            systemd systemd-sysv libpam-systemd live-config live-config-systemd
        apt-get check
        dpkg-query -W -f='${Status}' systemd-sysv 2>/dev/null | grep -q "install ok installed"
        dpkg-query -W -f='${Status}' live-config-systemd 2>/dev/null | grep -q "install ok installed"
        if ! readlink -f /sbin/init | grep -q systemd; then
            echo "ERROR: systemd is not selected as PID 1." >&2
            exit 1
        fi
        ;;
    *)
        echo "ERROR: Unknown NOVA_INIT: $NOVA_INIT" >&2
        exit 1
        ;;
esac

echo "==> Selecting NOVA desktop edition: $NOVA_DESKTOP"

case "$NOVA_DESKTOP" in
    kde)
        DISPLAY_MANAGER="sddm"
        DISPLAY_MANAGER_SERVICE="sddm"
        DESKTOP_PACKAGES=(kde-plasma-desktop plasma-nm dolphin konsole kate systemsettings ark gwenview kcalc discover breeze)
        NETWORK_APPLET_PACKAGES=()
        POLKIT_AGENT_PACKAGES=(polkit-kde-agent-1)
        SESSION_FILE="plasma.desktop"
        ;;
    gnome)
        echo "WARNING: GNOME on OpenRC is experimental; Debian documents known compatibility issues."
        DISPLAY_MANAGER="gdm3"
        DISPLAY_MANAGER_SERVICE="gdm3"
        DESKTOP_PACKAGES=(gnome-core gnome-shell gnome-session)
        NETWORK_APPLET_PACKAGES=()
        POLKIT_AGENT_PACKAGES=()
        SESSION_FILE="gnome.desktop"
        ;;
    xfce)
        DISPLAY_MANAGER="lightdm"
        DISPLAY_MANAGER_SERVICE="lightdm"
        DESKTOP_PACKAGES=(xfce4 xfce4-goodies thunar xfce4-terminal lightdm-gtk-greeter)
        NETWORK_APPLET_PACKAGES=(network-manager-gnome)
        POLKIT_AGENT_PACKAGES=(lxpolkit)
        SESSION_FILE="xfce.desktop"
        ;;
    cinnamon)
        DISPLAY_MANAGER="lightdm"
        DISPLAY_MANAGER_SERVICE="lightdm"
        DESKTOP_PACKAGES=(cinnamon-desktop-environment lightdm-gtk-greeter)
        NETWORK_APPLET_PACKAGES=(network-manager-gnome)
        POLKIT_AGENT_PACKAGES=(lxpolkit)
        SESSION_FILE="cinnamon.desktop"
        ;;
    lxqt)
        DISPLAY_MANAGER="sddm"
        DISPLAY_MANAGER_SERVICE="sddm"
        DESKTOP_PACKAGES=(lxqt pcmanfm-qt)
        NETWORK_APPLET_PACKAGES=(network-manager-gnome)
        POLKIT_AGENT_PACKAGES=(lxqt-policykit)
        SESSION_FILE="lxqt.desktop"
        ;;
    lxde)
        DISPLAY_MANAGER="lightdm"
        DISPLAY_MANAGER_SERVICE="lightdm"
        DESKTOP_PACKAGES=(lxde pcmanfm lightdm-gtk-greeter)
        NETWORK_APPLET_PACKAGES=(network-manager-gnome)
        POLKIT_AGENT_PACKAGES=(lxpolkit)
        SESSION_FILE="LXDE.desktop"
        ;;
    mate)
        DISPLAY_MANAGER="lightdm"
        DISPLAY_MANAGER_SERVICE="lightdm"
        DESKTOP_PACKAGES=(mate-desktop-environment-core mate-desktop-environment-extras caja mate-terminal lightdm-gtk-greeter)
        NETWORK_APPLET_PACKAGES=(network-manager-gnome)
        POLKIT_AGENT_PACKAGES=(mate-polkit)
        SESSION_FILE="mate.desktop"
        ;;
    *)
        echo "ERROR: Unknown NOVA_DESKTOP: $NOVA_DESKTOP" >&2
        exit 1
        ;;
esac

echo "==> Installing desktop and live system"

apt-get install -y --no-install-recommends \
    dbus \
    dbus-x11 \
    sudo \
    locales \
    ca-certificates \
    curl \
    wget \
    linux-image-amd64 \
    live-boot \
    network-manager \
    wpasupplicant \
    wireless-regdb \
    rfkill \
    iproute2 \
    iputils-ping \
    xserver-xorg \
    "$DISPLAY_MANAGER" \
    "${DESKTOP_PACKAGES[@]}" \
    "${NETWORK_APPLET_PACKAGES[@]}" \
    "${POLKIT_AGENT_PACKAGES[@]}" \
    pipewire \
    pipewire-audio \
    pipewire-pulse \
    wireplumber \
    bluez \
    polkit-kde-agent-1 \
    firefox-esr \
    google-chrome-stable \
    fastfetch \
    calamares \
    calamares-settings-debian \
    squashfs-tools

echo "==> Applying NOVA Calamares configuration"
NOVA_DISPLAY_MANAGER_SERVICE="$DISPLAY_MANAGER_SERVICE" bash /tmp/nova-configure-installer.sh

echo "==> Installing firmware and graphics"

apt-get install -y --no-install-recommends \
    intel-microcode \
    amd64-microcode \
    firmware-misc-nonfree \
    firmware-intel-graphics \
    firmware-amd-graphics \
    firmware-iwlwifi \
    firmware-realtek \
    firmware-atheros \
    firmware-brcm80211 \
    firmware-mediatek \
    mesa-utils \
    libgl1-mesa-dri \
    libglx-mesa0 \
    mesa-vulkan-drivers \
    libvulkan1 \
    mesa-va-drivers

echo "==> Installing gaming packages"

apt-get install -y --no-install-recommends \
    steam-installer \
    lutris \
    pipx \
    python3-venv \
    zenity \
    wine \
    wine64 \
    wine32 \
    winetricks \
    gamemode \
    mangohud \
    libgl1-mesa-dri:i386 \
    libglx-mesa0:i386 \
    mesa-vulkan-drivers:i386 \
    libvulkan1:i386

echo "==> Installing Protontricks"

# Debian Trixie does not currently ship protontricks. Install it in an
# isolated pipx environment instead of mixing packages from Debian sid.
pipx install --global protontricks
command -v protontricks
protontricks --help >/dev/null

echo "==> Configuring locale"

sed -i 's/^# *en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen
if grep -q '^# *tr_TR.UTF-8 UTF-8' /etc/locale.gen; then
    sed -i 's/^# *tr_TR.UTF-8 UTF-8/tr_TR.UTF-8 UTF-8/' /etc/locale.gen
elif ! grep -q '^tr_TR.UTF-8 UTF-8
echo "nova" > /etc/hostname

echo "==> Creating live user"

if ! id nova >/dev/null 2>&1; then
    useradd -m -s /bin/bash -G sudo,audio,video,plugdev nova
fi

# The live desktop must be able to start an automatic graphical session.
# An empty password is intentional for this temporary live-only account;
# the installed user's password is configured separately by Calamares.
passwd -d nova

mkdir -p /etc/sudoers.d
printf 'nova ALL=(ALL) NOPASSWD: ALL\n' > /etc/sudoers.d/90-nova-live
chmod 0440 /etc/sudoers.d/90-nova-live

echo "==> Configuring NOVA identity"

cat > /etc/os-release <<EOF
PRETTY_NAME="NOVA Linux ${NOVA_VERSION} (Supernova)"
NAME="NOVA Linux"
VERSION_ID="${NOVA_VERSION}"
VERSION="${NOVA_VERSION} (Supernova)"
ID=nova
ID_LIKE=debian
VERSION_CODENAME=trixie
EOF

echo "==> Configuring the selected display manager"

if [[ "$DISPLAY_MANAGER" == "sddm" ]]; then
    mkdir -p /etc/sddm.conf.d
    cat > /etc/sddm.conf.d/nova.conf <<EOF
[Autologin]
User=nova
Session=$SESSION_FILE
Relogin=false

[Theme]
Current=breeze
EOF
elif [[ "$DISPLAY_MANAGER" == "lightdm" ]]; then
    install -d -m 0755 /etc/lightdm/lightdm.conf.d
    cat > /etc/lightdm/lightdm.conf.d/50-nova.conf <<EOF
[Seat:*]
autologin-user=nova
autologin-user-timeout=0
autologin-session=${SESSION_FILE%.desktop}
user-session=${SESSION_FILE%.desktop}
greeter-session=lightdm-gtk-greeter
EOF

    # Give LightDM's GTK greeter NOVA's wallpaper and a dark GTK theme.
    install -d -m 0755 /etc/lightdm/lightdm-gtk-greeter.conf.d
    cat > /etc/lightdm/lightdm-gtk-greeter.conf.d/50-nova.conf <<'EOF'
[greeter]
background=/usr/share/wallpapers/Vibes/Nova Wallpaper.png
user-background=false
theme-name=Adwaita-dark
icon-theme-name=Adwaita
xft-antialias=true
EOF
elif [[ "$DISPLAY_MANAGER" == "gdm3" ]]; then
    # GDM does not use LightDM/SDDM autologin settings.
    if [[ ! -s /etc/gdm3/daemon.conf ]]; then
        install -d -m 0755 /etc/gdm3
        printf '[daemon]\n' > /etc/gdm3/daemon.conf
    fi
    if grep -q '^\[daemon\]' /etc/gdm3/daemon.conf; then
        sed -i '/^AutomaticLoginEnable=/d; /^AutomaticLogin=/d' /etc/gdm3/daemon.conf
        sed -i '/^\[daemon\]/a\
AutomaticLoginEnable=True\
AutomaticLogin=nova' /etc/gdm3/daemon.conf
    else
        cat >> /etc/gdm3/daemon.conf <<'EOF'
[daemon]
AutomaticLoginEnable=True
AutomaticLogin=nova
EOF
    fi
fi

if [[ "$NOVA_DESKTOP" == "xfce" || "$NOVA_DESKTOP" == "cinnamon" ]]; then
    install -d -m 0755 /etc/xdg/autostart
    cat > /etc/xdg/autostart/nova-polkit-agent.desktop <<'EOF'
[Desktop Entry]
Type=Application
Name=PolicyKit Authentication Agent
Exec=lxpolkit
NoDisplay=true
EOF
fi

if [[ "$NOVA_DESKTOP" == "kde" ]]; then
    echo "==> Setting the default KDE appearance to Breeze Dark"
    mkdir -p /etc/xdg /etc/skel/.config /home/nova/.config
    cat > /etc/xdg/kdeglobals <<'EOF'
[General]
ColorScheme=BreezeDark

[KDE]
LookAndFeelPackage=org.kde.breezedark.desktop
widgetStyle=Breeze
EOF
    install -D -m 0644 /etc/xdg/kdeglobals /etc/skel/.config/kdeglobals
    install -D -m 0644 /etc/xdg/kdeglobals /home/nova/.config/kdeglobals
    cat > /etc/xdg/plasmarc <<'EOF'
[Theme]
name=breeze-dark
EOF
    install -D -m 0644 /etc/xdg/plasmarc /etc/skel/.config/plasmarc
    install -D -m 0644 /etc/xdg/plasmarc /home/nova/.config/plasmarc
fi
# Ensure the live user's home and config directories exist for every desktop.
# Use install -d so ownership is applied at creation time, including on Cinnamon.
install -d -m 0755 -o nova -g nova /home/nova
install -d -m 0755 -o nova -g nova /home/nova/.config
test -d /home/nova/.config
test "$(stat -c '%U:%G' /home/nova/.config)" = "nova:nova"

echo "==> Configuring Fastfetch"

mkdir -p /usr/share/fastfetch /etc/xdg/fastfetch

cat > /usr/share/fastfetch/nova.txt <<'EOF'
             .-=========-.
          .-'   .---.     '-.
        .'     /  N  \       '.
       /      |  O   |         \
      |       |  V   |          |
      |       |  A   |          |
       \       \____/          /
        '.                   .'
          '-._____________.-'
EOF

cat > /etc/xdg/fastfetch/config.jsonc <<'EOF'
{
  "$schema": "https://github.com/fastfetch-cli/fastfetch/raw/dev/doc/json_schema.json",
  "logo": {
    "type": "file",
    "source": "/usr/share/fastfetch/nova.txt"
  },
  "display": {
    "separator": "  "
  },
  "modules": [
    "title",
    "separator",
    "os",
    "host",
    "kernel",
    "uptime",
    "packages",
    "shell",
    "display",
    "de",
    "wm",
    "terminal",
    "cpu",
    "gpu",
    "memory",
    {
      "type": "custom",
      "format": "OS made by: Mert Şahin Yazgaç."
    }
  ]
}
EOF

echo "==> Configuring NetworkManager"

# Ensure NetworkManager can manage interfaces on live hardware and in QEMU.
install -d -m 0755 /etc/NetworkManager/conf.d
cat > /etc/NetworkManager/conf.d/10-nova-managed.conf <<'EOF'
[ifupdown]
managed=true
EOF

if [[ "$NOVA_INIT" == "openrc" ]]; then
    # Register OpenRC services without starting them inside the chroot.
    rc-update add dbus default
    rc-update add elogind default
    rc-update add network-manager default
    rc-update add bluetooth default
    test -x /etc/init.d/network-manager
    test -x /etc/init.d/bluetooth
    test -L /etc/runlevels/default/network-manager
    test -L /etc/runlevels/default/bluetooth
    rc-update add "$DISPLAY_MANAGER_SERVICE" default
else
    systemctl --root=/ enable dbus.service NetworkManager.service bluetooth.service "$DISPLAY_MANAGER_SERVICE.service"
fi


# Fail the image build if Chrome or its desktop launcher is missing.
echo "==> Verifying Google Chrome installation"
dpkg-query -W -f='${Status}' google-chrome-stable | grep -q "install ok installed"
test -x /usr/bin/google-chrome-stable
test -s /usr/share/applications/google-chrome.desktop
google-chrome-stable --version

echo "==> Verifying selected init system"
command -v /sbin/init >/dev/null 2>&1
if [[ "$NOVA_INIT" == "openrc" ]]; then
    command -v rc-update >/dev/null 2>&1
    if readlink -f /sbin/init | grep -q systemd; then
        echo "ERROR: systemd is still selected as PID 1." >&2
        exit 1
    fi
else
    readlink -f /sbin/init | grep -q systemd
    systemctl --version
fi


echo "==> Cleaning package cache"
apt-get clean
rm -rf /var/lib/apt/lists/*

rm -f /usr/sbin/policy-rc.d

echo "==> Chroot configuration complete"
CHROOT

echo "==> Preparing Calamares launcher"

mkdir -p "$ROOTFS/usr/share/applications"

CALAMARES_DESKTOP="$ROOTFS/usr/share/applications/nova-installer.desktop"

if [[ -s "$CALAMARES_DESKTOP" ]]; then
    mkdir -p "$ROOTFS/home/nova/Desktop"
    cp "$CALAMARES_DESKTOP" "$ROOTFS/home/nova/Desktop/Install NOVA Linux.desktop"
    chmod 0755 "$ROOTFS/home/nova/Desktop/Install NOVA Linux.desktop"

    NOVA_UID="$(chroot "$ROOTFS" id -u nova)"
    NOVA_GID="$(chroot "$ROOTFS" id -g nova)"
    chown -R "$NOVA_UID:$NOVA_GID" "$ROOTFS/home/nova"
else
    echo "ERROR: NOVA Calamares desktop entry was not created." >&2
    exit 1
fi

echo "==> Installing wallpaper"

if [[ -f "$PWD/Nova Wallpaper.png" ]]; then
    install -D -m 0644 \
        "$PWD/Nova Wallpaper.png" \
        "$ROOTFS/usr/share/wallpapers/Vibes/Nova Wallpaper.png"

    # Provide a tray-based Wi-Fi control on lightweight desktops.
    if [[ "$DESKTOP" == "xfce" || "$DESKTOP" == "cinnamon" || "$DESKTOP" == "mate" || "$DESKTOP" == "lxde" || "$DESKTOP" == "lxqt" ]]; then
        install -d -m 0755 "$ROOTFS/etc/xdg/autostart"
        cat > "$ROOTFS/etc/xdg/autostart/nm-applet.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=Network Connections
Comment=Manage wired and wireless network connections
Exec=nm-applet
Terminal=false
X-GNOME-Autostart-enabled=true
EOF
    fi

    # Seed wallpaper settings for the live user and future users. The ISO
    # uses --no-install-recommends, so PCManFM managers are installed above.
    case "$DESKTOP" in
        lxde)
            install -d -m 0755 "$ROOTFS/home/nova/.config/pcmanfm/LXDE"
            cat > "$ROOTFS/home/nova/.config/pcmanfm/LXDE/desktop-items-0.conf" <<'EOF'
[*]
wallpaper_mode=stretch
wallpaper=/usr/share/wallpapers/Vibes/Nova Wallpaper.png
desktop_bg=#10131b
desktop_fg=#ffffff
desktop_shadow=#000000
show_wm_menu=1
EOF
            install -D -m 0644 "$ROOTFS/home/nova/.config/pcmanfm/LXDE/desktop-items-0.conf" \
                "$ROOTFS/etc/skel/.config/pcmanfm/LXDE/desktop-items-0.conf"
            ;;
        lxqt)
            install -d -m 0755 "$ROOTFS/home/nova/.config/pcmanfm-qt/lxqt"
            cat > "$ROOTFS/home/nova/.config/pcmanfm-qt/lxqt/settings.conf" <<'EOF'
[Desktop]
WallpaperMode=stretch
Wallpaper=/usr/share/wallpapers/Vibes/Nova Wallpaper.png
BgColor=#10131b
FgColor=#ffffff
ShadowColor=#000000
EOF
            install -D -m 0644 "$ROOTFS/home/nova/.config/pcmanfm-qt/lxqt/settings.conf" \
                "$ROOTFS/etc/skel/.config/pcmanfm-qt/lxqt/settings.conf"
            ;;
    esac
else
    echo "NOTICE: Nova Wallpaper.png not found."
fi

chroot "$ROOTFS" chown -R nova:nova /home/nova/.config

echo "==> Preparing the live root mount points"

# live-boot mounts /dev, /proc, /sys and /run into the mounted SquashFS
# root. Keep these directories in the image: excluding the directories
# themselves removes the mount points and makes /init fail before switch_root.
for mountpoint in \
    "$ROOTFS/dev/pts" \
    "$ROOTFS/dev" \
    "$ROOTFS/proc" \
    "$ROOTFS/sys"; do
    if mountpoint -q "$mountpoint"; then
        umount "$mountpoint"
    fi
done

mkdir -p "$ROOTFS/dev/pts" "$ROOTFS/proc" "$ROOTFS/sys" "$ROOTFS/run" "$ROOTFS/tmp"
chmod 0755 "$ROOTFS/dev" "$ROOTFS/dev/pts" "$ROOTFS/proc" "$ROOTFS/sys" "$ROOTFS/run" "$ROOTFS/tmp"

echo "==> Building SquashFS"

# Do not exclude dev/proc/sys/run/tmp: live-boot needs their empty
# mount-point directories to exist inside the SquashFS root.
mksquashfs \
    "$ROOTFS" \
    "$ISO_ROOT/live/filesystem.squashfs" \
    -comp xz \
    -b 1M \
    -noappend

echo "==> Finding kernel and initramfs"

KERNEL="$(basename "$(find "$ROOTFS/boot" -maxdepth 1 -name 'vmlinuz-*' | sort -V | tail -n1)")"
INITRD="$(basename "$(find "$ROOTFS/boot" -maxdepth 1 -name 'initrd.img-*' | sort -V | tail -n1)")"

if [[ -z "$KERNEL" || -z "$INITRD" ]]; then
    echo "ERROR: Kernel or initramfs not found." >&2
    exit 1
fi

cp "$ROOTFS/boot/$KERNEL" "$ISO_ROOT/live/vmlinuz"
cp "$ROOTFS/boot/$INITRD" "$ISO_ROOT/live/initrd.img"

echo "==> Writing GRUB configuration"

cat > "$ISO_ROOT/boot/grub/grub.cfg" <<'EOF'
set timeout=5
set default=0

menuentry "NOVA Linux Live" {
    linux /live/vmlinuz boot=live components quiet splash username=nova hostname=nova console=tty0 console=ttyS0,115200n8 rw
    initrd /live/initrd.img
}
EOF

echo "==> Creating hybrid BIOS/UEFI ISO"

ISO="$OUT_DIR/NOVA-Linux-${VERSION}-${INIT}-${DESKTOP}-amd64.iso"

grub-mkrescue -o "$ISO" "$ISO_ROOT"

echo "==> Creating checksum"
sha256sum "$ISO" > "$ISO.sha256"

echo "==> NOVA Linux ${INIT}/${DESKTOP} ISO created"

ls -lh "$ISO" "$ISO.sha256"
 /etc/locale.gen; then
    printf 'tr_TR.UTF-8 UTF-8\\n' >> /etc/locale.gen
fi
locale-gen
update-locale LANG=en_US.UTF-8

echo "==> Configuring hostname"
echo "nova" > /etc/hostname

echo "==> Creating live user"

if ! id nova >/dev/null 2>&1; then
    useradd -m -s /bin/bash -G sudo,audio,video,plugdev nova
fi

# The live desktop must be able to start an automatic graphical session.
# An empty password is intentional for this temporary live-only account;
# the installed user's password is configured separately by Calamares.
passwd -d nova

mkdir -p /etc/sudoers.d
printf 'nova ALL=(ALL) NOPASSWD: ALL\n' > /etc/sudoers.d/90-nova-live
chmod 0440 /etc/sudoers.d/90-nova-live

echo "==> Configuring NOVA identity"

cat > /etc/os-release <<EOF
PRETTY_NAME="NOVA Linux ${NOVA_VERSION} (Supernova)"
NAME="NOVA Linux"
VERSION_ID="${NOVA_VERSION}"
VERSION="${NOVA_VERSION} (Supernova)"
ID=nova
ID_LIKE=debian
VERSION_CODENAME=trixie
EOF

echo "==> Configuring the selected display manager"

if [[ "$DISPLAY_MANAGER" == "sddm" ]]; then
    mkdir -p /etc/sddm.conf.d
    cat > /etc/sddm.conf.d/nova.conf <<EOF
[Autologin]
User=nova
Session=$SESSION_FILE
Relogin=false

[Theme]
Current=breeze
EOF
elif [[ "$DISPLAY_MANAGER" == "lightdm" ]]; then
    install -d -m 0755 /etc/lightdm/lightdm.conf.d
    cat > /etc/lightdm/lightdm.conf.d/50-nova.conf <<EOF
[Seat:*]
autologin-user=nova
autologin-user-timeout=0
autologin-session=${SESSION_FILE%.desktop}
user-session=${SESSION_FILE%.desktop}
greeter-session=lightdm-gtk-greeter
EOF

    # Give LightDM's GTK greeter NOVA's wallpaper and a dark GTK theme.
    install -d -m 0755 /etc/lightdm/lightdm-gtk-greeter.conf.d
    cat > /etc/lightdm/lightdm-gtk-greeter.conf.d/50-nova.conf <<'EOF'
[greeter]
background=/usr/share/wallpapers/Vibes/Nova Wallpaper.png
user-background=false
theme-name=Adwaita-dark
icon-theme-name=Adwaita
xft-antialias=true
EOF
elif [[ "$DISPLAY_MANAGER" == "gdm3" ]]; then
    # GDM does not use LightDM/SDDM autologin settings.
    if [[ ! -s /etc/gdm3/daemon.conf ]]; then
        install -d -m 0755 /etc/gdm3
        printf '[daemon]\n' > /etc/gdm3/daemon.conf
    fi
    if grep -q '^\[daemon\]' /etc/gdm3/daemon.conf; then
        sed -i '/^AutomaticLoginEnable=/d; /^AutomaticLogin=/d' /etc/gdm3/daemon.conf
        sed -i '/^\[daemon\]/a\
AutomaticLoginEnable=True\
AutomaticLogin=nova' /etc/gdm3/daemon.conf
    else
        cat >> /etc/gdm3/daemon.conf <<'EOF'
[daemon]
AutomaticLoginEnable=True
AutomaticLogin=nova
EOF
    fi
fi

if [[ "$NOVA_DESKTOP" == "xfce" || "$NOVA_DESKTOP" == "cinnamon" ]]; then
    install -d -m 0755 /etc/xdg/autostart
    cat > /etc/xdg/autostart/nova-polkit-agent.desktop <<'EOF'
[Desktop Entry]
Type=Application
Name=PolicyKit Authentication Agent
Exec=lxpolkit
NoDisplay=true
EOF
fi

if [[ "$NOVA_DESKTOP" == "kde" ]]; then
    echo "==> Setting the default KDE appearance to Breeze Dark"
    mkdir -p /etc/xdg /etc/skel/.config /home/nova/.config
    cat > /etc/xdg/kdeglobals <<'EOF'
[General]
ColorScheme=BreezeDark

[KDE]
LookAndFeelPackage=org.kde.breezedark.desktop
widgetStyle=Breeze
EOF
    install -D -m 0644 /etc/xdg/kdeglobals /etc/skel/.config/kdeglobals
    install -D -m 0644 /etc/xdg/kdeglobals /home/nova/.config/kdeglobals
    cat > /etc/xdg/plasmarc <<'EOF'
[Theme]
name=breeze-dark
EOF
    install -D -m 0644 /etc/xdg/plasmarc /etc/skel/.config/plasmarc
    install -D -m 0644 /etc/xdg/plasmarc /home/nova/.config/plasmarc
fi
# Ensure the live user's home and config directories exist for every desktop.
# Use install -d so ownership is applied at creation time, including on Cinnamon.
install -d -m 0755 -o nova -g nova /home/nova
install -d -m 0755 -o nova -g nova /home/nova/.config
test -d /home/nova/.config
test "$(stat -c '%U:%G' /home/nova/.config)" = "nova:nova"

echo "==> Configuring Fastfetch"

mkdir -p /usr/share/fastfetch /etc/xdg/fastfetch

cat > /usr/share/fastfetch/nova.txt <<'EOF'
             .-=========-.
          .-'   .---.     '-.
        .'     /  N  \       '.
       /      |  O   |         \
      |       |  V   |          |
      |       |  A   |          |
       \       \____/          /
        '.                   .'
          '-._____________.-'
EOF

cat > /etc/xdg/fastfetch/config.jsonc <<'EOF'
{
  "$schema": "https://github.com/fastfetch-cli/fastfetch/raw/dev/doc/json_schema.json",
  "logo": {
    "type": "file",
    "source": "/usr/share/fastfetch/nova.txt"
  },
  "display": {
    "separator": "  "
  },
  "modules": [
    "title",
    "separator",
    "os",
    "host",
    "kernel",
    "uptime",
    "packages",
    "shell",
    "display",
    "de",
    "wm",
    "terminal",
    "cpu",
    "gpu",
    "memory",
    {
      "type": "custom",
      "format": "OS made by: Mert Şahin Yazgaç."
    }
  ]
}
EOF

echo "==> Configuring NetworkManager"

# Ensure NetworkManager can manage interfaces on live hardware and in QEMU.
install -d -m 0755 /etc/NetworkManager/conf.d
cat > /etc/NetworkManager/conf.d/10-nova-managed.conf <<'EOF'
[ifupdown]
managed=true
EOF

if [[ "$NOVA_INIT" == "openrc" ]]; then
    # Register OpenRC services without starting them inside the chroot.
    rc-update add dbus default
    rc-update add elogind default
    rc-update add network-manager default
    rc-update add bluetooth default
    test -x /etc/init.d/network-manager
    test -x /etc/init.d/bluetooth
    test -L /etc/runlevels/default/network-manager
    test -L /etc/runlevels/default/bluetooth
    rc-update add "$DISPLAY_MANAGER_SERVICE" default
else
    systemctl --root=/ enable dbus.service NetworkManager.service bluetooth.service "$DISPLAY_MANAGER_SERVICE.service"
fi


# Fail the image build if Chrome or its desktop launcher is missing.
echo "==> Verifying Google Chrome installation"
dpkg-query -W -f='${Status}' google-chrome-stable | grep -q "install ok installed"
test -x /usr/bin/google-chrome-stable
test -s /usr/share/applications/google-chrome.desktop
google-chrome-stable --version

echo "==> Verifying selected init system"
command -v /sbin/init >/dev/null 2>&1
if [[ "$NOVA_INIT" == "openrc" ]]; then
    command -v rc-update >/dev/null 2>&1
    if readlink -f /sbin/init | grep -q systemd; then
        echo "ERROR: systemd is still selected as PID 1." >&2
        exit 1
    fi
else
    readlink -f /sbin/init | grep -q systemd
    systemctl --version
fi


echo "==> Cleaning package cache"
apt-get clean
rm -rf /var/lib/apt/lists/*

rm -f /usr/sbin/policy-rc.d

echo "==> Chroot configuration complete"
CHROOT

echo "==> Preparing Calamares launcher"

mkdir -p "$ROOTFS/usr/share/applications"

CALAMARES_DESKTOP="$ROOTFS/usr/share/applications/nova-installer.desktop"

if [[ -s "$CALAMARES_DESKTOP" ]]; then
    mkdir -p "$ROOTFS/home/nova/Desktop"
    cp "$CALAMARES_DESKTOP" "$ROOTFS/home/nova/Desktop/Install NOVA Linux.desktop"
    chmod 0755 "$ROOTFS/home/nova/Desktop/Install NOVA Linux.desktop"

    NOVA_UID="$(chroot "$ROOTFS" id -u nova)"
    NOVA_GID="$(chroot "$ROOTFS" id -g nova)"
    chown -R "$NOVA_UID:$NOVA_GID" "$ROOTFS/home/nova"
else
    echo "ERROR: NOVA Calamares desktop entry was not created." >&2
    exit 1
fi

echo "==> Installing wallpaper"

if [[ -f "$PWD/Nova Wallpaper.png" ]]; then
    install -D -m 0644 \
        "$PWD/Nova Wallpaper.png" \
        "$ROOTFS/usr/share/wallpapers/Vibes/Nova Wallpaper.png"

    # Provide a tray-based Wi-Fi control on lightweight desktops.
    if [[ "$DESKTOP" == "xfce" || "$DESKTOP" == "cinnamon" || "$DESKTOP" == "mate" || "$DESKTOP" == "lxde" || "$DESKTOP" == "lxqt" ]]; then
        install -d -m 0755 "$ROOTFS/etc/xdg/autostart"
        cat > "$ROOTFS/etc/xdg/autostart/nm-applet.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=Network Connections
Comment=Manage wired and wireless network connections
Exec=nm-applet
Terminal=false
X-GNOME-Autostart-enabled=true
EOF
    fi

    # Seed wallpaper settings for the live user and future users. The ISO
    # uses --no-install-recommends, so PCManFM managers are installed above.
    case "$DESKTOP" in
        lxde)
            install -d -m 0755 "$ROOTFS/home/nova/.config/pcmanfm/LXDE"
            cat > "$ROOTFS/home/nova/.config/pcmanfm/LXDE/desktop-items-0.conf" <<'EOF'
[*]
wallpaper_mode=stretch
wallpaper=/usr/share/wallpapers/Vibes/Nova Wallpaper.png
desktop_bg=#10131b
desktop_fg=#ffffff
desktop_shadow=#000000
show_wm_menu=1
EOF
            install -D -m 0644 "$ROOTFS/home/nova/.config/pcmanfm/LXDE/desktop-items-0.conf" \
                "$ROOTFS/etc/skel/.config/pcmanfm/LXDE/desktop-items-0.conf"
            ;;
        lxqt)
            install -d -m 0755 "$ROOTFS/home/nova/.config/pcmanfm-qt/lxqt"
            cat > "$ROOTFS/home/nova/.config/pcmanfm-qt/lxqt/settings.conf" <<'EOF'
[Desktop]
WallpaperMode=stretch
Wallpaper=/usr/share/wallpapers/Vibes/Nova Wallpaper.png
BgColor=#10131b
FgColor=#ffffff
ShadowColor=#000000
EOF
            install -D -m 0644 "$ROOTFS/home/nova/.config/pcmanfm-qt/lxqt/settings.conf" \
                "$ROOTFS/etc/skel/.config/pcmanfm-qt/lxqt/settings.conf"
            ;;
    esac
else
    echo "NOTICE: Nova Wallpaper.png not found."
fi

chroot "$ROOTFS" chown -R nova:nova /home/nova/.config

echo "==> Preparing the live root mount points"

# live-boot mounts /dev, /proc, /sys and /run into the mounted SquashFS
# root. Keep these directories in the image: excluding the directories
# themselves removes the mount points and makes /init fail before switch_root.
for mountpoint in \
    "$ROOTFS/dev/pts" \
    "$ROOTFS/dev" \
    "$ROOTFS/proc" \
    "$ROOTFS/sys"; do
    if mountpoint -q "$mountpoint"; then
        umount "$mountpoint"
    fi
done

mkdir -p "$ROOTFS/dev/pts" "$ROOTFS/proc" "$ROOTFS/sys" "$ROOTFS/run" "$ROOTFS/tmp"
chmod 0755 "$ROOTFS/dev" "$ROOTFS/dev/pts" "$ROOTFS/proc" "$ROOTFS/sys" "$ROOTFS/run" "$ROOTFS/tmp"

echo "==> Building SquashFS"

# Do not exclude dev/proc/sys/run/tmp: live-boot needs their empty
# mount-point directories to exist inside the SquashFS root.
mksquashfs \
    "$ROOTFS" \
    "$ISO_ROOT/live/filesystem.squashfs" \
    -comp xz \
    -b 1M \
    -noappend

echo "==> Finding kernel and initramfs"

KERNEL="$(basename "$(find "$ROOTFS/boot" -maxdepth 1 -name 'vmlinuz-*' | sort -V | tail -n1)")"
INITRD="$(basename "$(find "$ROOTFS/boot" -maxdepth 1 -name 'initrd.img-*' | sort -V | tail -n1)")"

if [[ -z "$KERNEL" || -z "$INITRD" ]]; then
    echo "ERROR: Kernel or initramfs not found." >&2
    exit 1
fi

cp "$ROOTFS/boot/$KERNEL" "$ISO_ROOT/live/vmlinuz"
cp "$ROOTFS/boot/$INITRD" "$ISO_ROOT/live/initrd.img"

echo "==> Writing GRUB configuration"

cat > "$ISO_ROOT/boot/grub/grub.cfg" <<'EOF'
set timeout=5
set default=0

menuentry "NOVA Linux Live" {
    linux /live/vmlinuz boot=live components quiet splash username=nova hostname=nova console=tty0 console=ttyS0,115200n8 rw
    initrd /live/initrd.img
}
EOF

echo "==> Creating hybrid BIOS/UEFI ISO"

ISO="$OUT_DIR/NOVA-Linux-${VERSION}-${INIT}-${DESKTOP}-amd64.iso"

grub-mkrescue -o "$ISO" "$ISO_ROOT"

echo "==> Creating checksum"
sha256sum "$ISO" > "$ISO.sha256"

echo "==> NOVA Linux ${INIT}/${DESKTOP} ISO created"

ls -lh "$ISO" "$ISO.sha256"
 /etc/locale.gen; then
    printf '%s\n' 'tr_TR.UTF-8 UTF-8' >> /etc/locale.gen
fi
locale-gen
update-locale LANG=en_US.UTF-8

echo "==> Configuring hostname"
echo "nova" > /etc/hostname

echo "==> Creating live user"

if ! id nova >/dev/null 2>&1; then
    useradd -m -s /bin/bash -G sudo,audio,video,plugdev nova
fi

# The live desktop must be able to start an automatic graphical session.
# An empty password is intentional for this temporary live-only account;
# the installed user's password is configured separately by Calamares.
passwd -d nova

mkdir -p /etc/sudoers.d
printf 'nova ALL=(ALL) NOPASSWD: ALL\n' > /etc/sudoers.d/90-nova-live
chmod 0440 /etc/sudoers.d/90-nova-live

echo "==> Configuring NOVA identity"

cat > /etc/os-release <<EOF
PRETTY_NAME="NOVA Linux ${NOVA_VERSION} (Supernova)"
NAME="NOVA Linux"
VERSION_ID="${NOVA_VERSION}"
VERSION="${NOVA_VERSION} (Supernova)"
ID=nova
ID_LIKE=debian
VERSION_CODENAME=trixie
EOF

echo "==> Configuring the selected display manager"

if [[ "$DISPLAY_MANAGER" == "sddm" ]]; then
    mkdir -p /etc/sddm.conf.d
    cat > /etc/sddm.conf.d/nova.conf <<EOF
[Autologin]
User=nova
Session=$SESSION_FILE
Relogin=false

[Theme]
Current=breeze
EOF
elif [[ "$DISPLAY_MANAGER" == "lightdm" ]]; then
    install -d -m 0755 /etc/lightdm/lightdm.conf.d
    cat > /etc/lightdm/lightdm.conf.d/50-nova.conf <<EOF
[Seat:*]
autologin-user=nova
autologin-user-timeout=0
autologin-session=${SESSION_FILE%.desktop}
user-session=${SESSION_FILE%.desktop}
greeter-session=lightdm-gtk-greeter
EOF

    # Give LightDM's GTK greeter NOVA's wallpaper and a dark GTK theme.
    install -d -m 0755 /etc/lightdm/lightdm-gtk-greeter.conf.d
    cat > /etc/lightdm/lightdm-gtk-greeter.conf.d/50-nova.conf <<'EOF'
[greeter]
background=/usr/share/wallpapers/Vibes/Nova Wallpaper.png
user-background=false
theme-name=Adwaita-dark
icon-theme-name=Adwaita
xft-antialias=true
EOF
elif [[ "$DISPLAY_MANAGER" == "gdm3" ]]; then
    # GDM does not use LightDM/SDDM autologin settings.
    if [[ ! -s /etc/gdm3/daemon.conf ]]; then
        install -d -m 0755 /etc/gdm3
        printf '[daemon]\n' > /etc/gdm3/daemon.conf
    fi
    if grep -q '^\[daemon\]' /etc/gdm3/daemon.conf; then
        sed -i '/^AutomaticLoginEnable=/d; /^AutomaticLogin=/d' /etc/gdm3/daemon.conf
        sed -i '/^\[daemon\]/a\
AutomaticLoginEnable=True\
AutomaticLogin=nova' /etc/gdm3/daemon.conf
    else
        cat >> /etc/gdm3/daemon.conf <<'EOF'
[daemon]
AutomaticLoginEnable=True
AutomaticLogin=nova
EOF
    fi
fi

if [[ "$NOVA_DESKTOP" == "xfce" || "$NOVA_DESKTOP" == "cinnamon" ]]; then
    install -d -m 0755 /etc/xdg/autostart
    cat > /etc/xdg/autostart/nova-polkit-agent.desktop <<'EOF'
[Desktop Entry]
Type=Application
Name=PolicyKit Authentication Agent
Exec=lxpolkit
NoDisplay=true
EOF
fi

if [[ "$NOVA_DESKTOP" == "kde" ]]; then
    echo "==> Setting the default KDE appearance to Breeze Dark"
    mkdir -p /etc/xdg /etc/skel/.config /home/nova/.config
    cat > /etc/xdg/kdeglobals <<'EOF'
[General]
ColorScheme=BreezeDark

[KDE]
LookAndFeelPackage=org.kde.breezedark.desktop
widgetStyle=Breeze
EOF
    install -D -m 0644 /etc/xdg/kdeglobals /etc/skel/.config/kdeglobals
    install -D -m 0644 /etc/xdg/kdeglobals /home/nova/.config/kdeglobals
    cat > /etc/xdg/plasmarc <<'EOF'
[Theme]
name=breeze-dark
EOF
    install -D -m 0644 /etc/xdg/plasmarc /etc/skel/.config/plasmarc
    install -D -m 0644 /etc/xdg/plasmarc /home/nova/.config/plasmarc
fi
# Ensure the live user's home and config directories exist for every desktop.
# Use install -d so ownership is applied at creation time, including on Cinnamon.
install -d -m 0755 -o nova -g nova /home/nova
install -d -m 0755 -o nova -g nova /home/nova/.config
test -d /home/nova/.config
test "$(stat -c '%U:%G' /home/nova/.config)" = "nova:nova"

echo "==> Configuring Fastfetch"

mkdir -p /usr/share/fastfetch /etc/xdg/fastfetch

cat > /usr/share/fastfetch/nova.txt <<'EOF'
             .-=========-.
          .-'   .---.     '-.
        .'     /  N  \       '.
       /      |  O   |         \
      |       |  V   |          |
      |       |  A   |          |
       \       \____/          /
        '.                   .'
          '-._____________.-'
EOF

cat > /etc/xdg/fastfetch/config.jsonc <<'EOF'
{
  "$schema": "https://github.com/fastfetch-cli/fastfetch/raw/dev/doc/json_schema.json",
  "logo": {
    "type": "file",
    "source": "/usr/share/fastfetch/nova.txt"
  },
  "display": {
    "separator": "  "
  },
  "modules": [
    "title",
    "separator",
    "os",
    "host",
    "kernel",
    "uptime",
    "packages",
    "shell",
    "display",
    "de",
    "wm",
    "terminal",
    "cpu",
    "gpu",
    "memory",
    {
      "type": "custom",
      "format": "OS made by: Mert Şahin Yazgaç."
    }
  ]
}
EOF

echo "==> Configuring NetworkManager"

# Ensure NetworkManager can manage interfaces on live hardware and in QEMU.
install -d -m 0755 /etc/NetworkManager/conf.d
cat > /etc/NetworkManager/conf.d/10-nova-managed.conf <<'EOF'
[ifupdown]
managed=true
EOF

if [[ "$NOVA_INIT" == "openrc" ]]; then
    # Register OpenRC services without starting them inside the chroot.
    rc-update add dbus default
    rc-update add elogind default
    rc-update add network-manager default
    rc-update add bluetooth default
    test -x /etc/init.d/network-manager
    test -x /etc/init.d/bluetooth
    test -L /etc/runlevels/default/network-manager
    test -L /etc/runlevels/default/bluetooth
    rc-update add "$DISPLAY_MANAGER_SERVICE" default
else
    systemctl --root=/ enable dbus.service NetworkManager.service bluetooth.service "$DISPLAY_MANAGER_SERVICE.service"
fi


# Fail the image build if Chrome or its desktop launcher is missing.
echo "==> Verifying Google Chrome installation"
dpkg-query -W -f='${Status}' google-chrome-stable | grep -q "install ok installed"
test -x /usr/bin/google-chrome-stable
test -s /usr/share/applications/google-chrome.desktop
google-chrome-stable --version

echo "==> Verifying selected init system"
command -v /sbin/init >/dev/null 2>&1
if [[ "$NOVA_INIT" == "openrc" ]]; then
    command -v rc-update >/dev/null 2>&1
    if readlink -f /sbin/init | grep -q systemd; then
        echo "ERROR: systemd is still selected as PID 1." >&2
        exit 1
    fi
else
    readlink -f /sbin/init | grep -q systemd
    systemctl --version
fi


echo "==> Cleaning package cache"
apt-get clean
rm -rf /var/lib/apt/lists/*

rm -f /usr/sbin/policy-rc.d

echo "==> Chroot configuration complete"
CHROOT

echo "==> Preparing Calamares launcher"

mkdir -p "$ROOTFS/usr/share/applications"

CALAMARES_DESKTOP="$ROOTFS/usr/share/applications/nova-installer.desktop"

if [[ -s "$CALAMARES_DESKTOP" ]]; then
    mkdir -p "$ROOTFS/home/nova/Desktop"
    cp "$CALAMARES_DESKTOP" "$ROOTFS/home/nova/Desktop/Install NOVA Linux.desktop"
    chmod 0755 "$ROOTFS/home/nova/Desktop/Install NOVA Linux.desktop"

    NOVA_UID="$(chroot "$ROOTFS" id -u nova)"
    NOVA_GID="$(chroot "$ROOTFS" id -g nova)"
    chown -R "$NOVA_UID:$NOVA_GID" "$ROOTFS/home/nova"
else
    echo "ERROR: NOVA Calamares desktop entry was not created." >&2
    exit 1
fi

echo "==> Installing wallpaper"

if [[ -f "$PWD/Nova Wallpaper.png" ]]; then
    install -D -m 0644 \
        "$PWD/Nova Wallpaper.png" \
        "$ROOTFS/usr/share/wallpapers/Vibes/Nova Wallpaper.png"

    # Provide a tray-based Wi-Fi control on lightweight desktops.
    if [[ "$DESKTOP" == "xfce" || "$DESKTOP" == "cinnamon" || "$DESKTOP" == "mate" || "$DESKTOP" == "lxde" || "$DESKTOP" == "lxqt" ]]; then
        install -d -m 0755 "$ROOTFS/etc/xdg/autostart"
        cat > "$ROOTFS/etc/xdg/autostart/nm-applet.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=Network Connections
Comment=Manage wired and wireless network connections
Exec=nm-applet
Terminal=false
X-GNOME-Autostart-enabled=true
EOF
    fi

    # Seed wallpaper settings for the live user and future users. The ISO
    # uses --no-install-recommends, so PCManFM managers are installed above.
    case "$DESKTOP" in
        lxde)
            install -d -m 0755 "$ROOTFS/home/nova/.config/pcmanfm/LXDE"
            cat > "$ROOTFS/home/nova/.config/pcmanfm/LXDE/desktop-items-0.conf" <<'EOF'
[*]
wallpaper_mode=stretch
wallpaper=/usr/share/wallpapers/Vibes/Nova Wallpaper.png
desktop_bg=#10131b
desktop_fg=#ffffff
desktop_shadow=#000000
show_wm_menu=1
EOF
            install -D -m 0644 "$ROOTFS/home/nova/.config/pcmanfm/LXDE/desktop-items-0.conf" \
                "$ROOTFS/etc/skel/.config/pcmanfm/LXDE/desktop-items-0.conf"
            ;;
        lxqt)
            install -d -m 0755 "$ROOTFS/home/nova/.config/pcmanfm-qt/lxqt"
            cat > "$ROOTFS/home/nova/.config/pcmanfm-qt/lxqt/settings.conf" <<'EOF'
[Desktop]
WallpaperMode=stretch
Wallpaper=/usr/share/wallpapers/Vibes/Nova Wallpaper.png
BgColor=#10131b
FgColor=#ffffff
ShadowColor=#000000
EOF
            install -D -m 0644 "$ROOTFS/home/nova/.config/pcmanfm-qt/lxqt/settings.conf" \
                "$ROOTFS/etc/skel/.config/pcmanfm-qt/lxqt/settings.conf"
            ;;
    esac
else
    echo "NOTICE: Nova Wallpaper.png not found."
fi

chroot "$ROOTFS" chown -R nova:nova /home/nova/.config

echo "==> Preparing the live root mount points"

# live-boot mounts /dev, /proc, /sys and /run into the mounted SquashFS
# root. Keep these directories in the image: excluding the directories
# themselves removes the mount points and makes /init fail before switch_root.
for mountpoint in \
    "$ROOTFS/dev/pts" \
    "$ROOTFS/dev" \
    "$ROOTFS/proc" \
    "$ROOTFS/sys"; do
    if mountpoint -q "$mountpoint"; then
        umount "$mountpoint"
    fi
done

mkdir -p "$ROOTFS/dev/pts" "$ROOTFS/proc" "$ROOTFS/sys" "$ROOTFS/run" "$ROOTFS/tmp"
chmod 0755 "$ROOTFS/dev" "$ROOTFS/dev/pts" "$ROOTFS/proc" "$ROOTFS/sys" "$ROOTFS/run" "$ROOTFS/tmp"

echo "==> Building SquashFS"

# Do not exclude dev/proc/sys/run/tmp: live-boot needs their empty
# mount-point directories to exist inside the SquashFS root.
mksquashfs \
    "$ROOTFS" \
    "$ISO_ROOT/live/filesystem.squashfs" \
    -comp xz \
    -b 1M \
    -noappend

echo "==> Finding kernel and initramfs"

KERNEL="$(basename "$(find "$ROOTFS/boot" -maxdepth 1 -name 'vmlinuz-*' | sort -V | tail -n1)")"
INITRD="$(basename "$(find "$ROOTFS/boot" -maxdepth 1 -name 'initrd.img-*' | sort -V | tail -n1)")"

if [[ -z "$KERNEL" || -z "$INITRD" ]]; then
    echo "ERROR: Kernel or initramfs not found." >&2
    exit 1
fi

cp "$ROOTFS/boot/$KERNEL" "$ISO_ROOT/live/vmlinuz"
cp "$ROOTFS/boot/$INITRD" "$ISO_ROOT/live/initrd.img"

echo "==> Writing GRUB configuration"

cat > "$ISO_ROOT/boot/grub/grub.cfg" <<'EOF'
set timeout=5
set default=0

menuentry "NOVA Linux Live" {
    linux /live/vmlinuz boot=live components quiet splash username=nova hostname=nova console=tty0 console=ttyS0,115200n8 rw
    initrd /live/initrd.img
}
EOF

echo "==> Creating hybrid BIOS/UEFI ISO"

ISO="$OUT_DIR/NOVA-Linux-${VERSION}-${INIT}-${DESKTOP}-amd64.iso"

grub-mkrescue -o "$ISO" "$ISO_ROOT"

echo "==> Creating checksum"
sha256sum "$ISO" > "$ISO.sha256"

echo "==> NOVA Linux ${INIT}/${DESKTOP} ISO created"

ls -lh "$ISO" "$ISO.sha256"
 /etc/locale.gen; then
    printf 'tr_TR.UTF-8 UTF-8\\n' >> /etc/locale.gen
fi
locale-gen
update-locale LANG=en_US.UTF-8

echo "==> Configuring hostname"
echo "nova" > /etc/hostname

echo "==> Creating live user"

if ! id nova >/dev/null 2>&1; then
    useradd -m -s /bin/bash -G sudo,audio,video,plugdev nova
fi

# The live desktop must be able to start an automatic graphical session.
# An empty password is intentional for this temporary live-only account;
# the installed user's password is configured separately by Calamares.
passwd -d nova

mkdir -p /etc/sudoers.d
printf 'nova ALL=(ALL) NOPASSWD: ALL\n' > /etc/sudoers.d/90-nova-live
chmod 0440 /etc/sudoers.d/90-nova-live

echo "==> Configuring NOVA identity"

cat > /etc/os-release <<EOF
PRETTY_NAME="NOVA Linux ${NOVA_VERSION} (Supernova)"
NAME="NOVA Linux"
VERSION_ID="${NOVA_VERSION}"
VERSION="${NOVA_VERSION} (Supernova)"
ID=nova
ID_LIKE=debian
VERSION_CODENAME=trixie
EOF

echo "==> Configuring the selected display manager"

if [[ "$DISPLAY_MANAGER" == "sddm" ]]; then
    mkdir -p /etc/sddm.conf.d
    cat > /etc/sddm.conf.d/nova.conf <<EOF
[Autologin]
User=nova
Session=$SESSION_FILE
Relogin=false

[Theme]
Current=breeze
EOF
elif [[ "$DISPLAY_MANAGER" == "lightdm" ]]; then
    install -d -m 0755 /etc/lightdm/lightdm.conf.d
    cat > /etc/lightdm/lightdm.conf.d/50-nova.conf <<EOF
[Seat:*]
autologin-user=nova
autologin-user-timeout=0
autologin-session=${SESSION_FILE%.desktop}
user-session=${SESSION_FILE%.desktop}
greeter-session=lightdm-gtk-greeter
EOF

    # Give LightDM's GTK greeter NOVA's wallpaper and a dark GTK theme.
    install -d -m 0755 /etc/lightdm/lightdm-gtk-greeter.conf.d
    cat > /etc/lightdm/lightdm-gtk-greeter.conf.d/50-nova.conf <<'EOF'
[greeter]
background=/usr/share/wallpapers/Vibes/Nova Wallpaper.png
user-background=false
theme-name=Adwaita-dark
icon-theme-name=Adwaita
xft-antialias=true
EOF
elif [[ "$DISPLAY_MANAGER" == "gdm3" ]]; then
    # GDM does not use LightDM/SDDM autologin settings.
    if [[ ! -s /etc/gdm3/daemon.conf ]]; then
        install -d -m 0755 /etc/gdm3
        printf '[daemon]\n' > /etc/gdm3/daemon.conf
    fi
    if grep -q '^\[daemon\]' /etc/gdm3/daemon.conf; then
        sed -i '/^AutomaticLoginEnable=/d; /^AutomaticLogin=/d' /etc/gdm3/daemon.conf
        sed -i '/^\[daemon\]/a\
AutomaticLoginEnable=True\
AutomaticLogin=nova' /etc/gdm3/daemon.conf
    else
        cat >> /etc/gdm3/daemon.conf <<'EOF'
[daemon]
AutomaticLoginEnable=True
AutomaticLogin=nova
EOF
    fi
fi

if [[ "$NOVA_DESKTOP" == "xfce" || "$NOVA_DESKTOP" == "cinnamon" ]]; then
    install -d -m 0755 /etc/xdg/autostart
    cat > /etc/xdg/autostart/nova-polkit-agent.desktop <<'EOF'
[Desktop Entry]
Type=Application
Name=PolicyKit Authentication Agent
Exec=lxpolkit
NoDisplay=true
EOF
fi

if [[ "$NOVA_DESKTOP" == "kde" ]]; then
    echo "==> Setting the default KDE appearance to Breeze Dark"
    mkdir -p /etc/xdg /etc/skel/.config /home/nova/.config
    cat > /etc/xdg/kdeglobals <<'EOF'
[General]
ColorScheme=BreezeDark

[KDE]
LookAndFeelPackage=org.kde.breezedark.desktop
widgetStyle=Breeze
EOF
    install -D -m 0644 /etc/xdg/kdeglobals /etc/skel/.config/kdeglobals
    install -D -m 0644 /etc/xdg/kdeglobals /home/nova/.config/kdeglobals
    cat > /etc/xdg/plasmarc <<'EOF'
[Theme]
name=breeze-dark
EOF
    install -D -m 0644 /etc/xdg/plasmarc /etc/skel/.config/plasmarc
    install -D -m 0644 /etc/xdg/plasmarc /home/nova/.config/plasmarc
fi
# Ensure the live user's home and config directories exist for every desktop.
# Use install -d so ownership is applied at creation time, including on Cinnamon.
install -d -m 0755 -o nova -g nova /home/nova
install -d -m 0755 -o nova -g nova /home/nova/.config
test -d /home/nova/.config
test "$(stat -c '%U:%G' /home/nova/.config)" = "nova:nova"

echo "==> Configuring Fastfetch"

mkdir -p /usr/share/fastfetch /etc/xdg/fastfetch

cat > /usr/share/fastfetch/nova.txt <<'EOF'
             .-=========-.
          .-'   .---.     '-.
        .'     /  N  \       '.
       /      |  O   |         \
      |       |  V   |          |
      |       |  A   |          |
       \       \____/          /
        '.                   .'
          '-._____________.-'
EOF

cat > /etc/xdg/fastfetch/config.jsonc <<'EOF'
{
  "$schema": "https://github.com/fastfetch-cli/fastfetch/raw/dev/doc/json_schema.json",
  "logo": {
    "type": "file",
    "source": "/usr/share/fastfetch/nova.txt"
  },
  "display": {
    "separator": "  "
  },
  "modules": [
    "title",
    "separator",
    "os",
    "host",
    "kernel",
    "uptime",
    "packages",
    "shell",
    "display",
    "de",
    "wm",
    "terminal",
    "cpu",
    "gpu",
    "memory",
    {
      "type": "custom",
      "format": "OS made by: Mert Şahin Yazgaç."
    }
  ]
}
EOF

echo "==> Configuring NetworkManager"

# Ensure NetworkManager can manage interfaces on live hardware and in QEMU.
install -d -m 0755 /etc/NetworkManager/conf.d
cat > /etc/NetworkManager/conf.d/10-nova-managed.conf <<'EOF'
[ifupdown]
managed=true
EOF

if [[ "$NOVA_INIT" == "openrc" ]]; then
    # Register OpenRC services without starting them inside the chroot.
    rc-update add dbus default
    rc-update add elogind default
    rc-update add network-manager default
    rc-update add bluetooth default
    test -x /etc/init.d/network-manager
    test -x /etc/init.d/bluetooth
    test -L /etc/runlevels/default/network-manager
    test -L /etc/runlevels/default/bluetooth
    rc-update add "$DISPLAY_MANAGER_SERVICE" default
else
    systemctl --root=/ enable dbus.service NetworkManager.service bluetooth.service "$DISPLAY_MANAGER_SERVICE.service"
fi


# Fail the image build if Chrome or its desktop launcher is missing.
echo "==> Verifying Google Chrome installation"
dpkg-query -W -f='${Status}' google-chrome-stable | grep -q "install ok installed"
test -x /usr/bin/google-chrome-stable
test -s /usr/share/applications/google-chrome.desktop
google-chrome-stable --version

echo "==> Verifying selected init system"
command -v /sbin/init >/dev/null 2>&1
if [[ "$NOVA_INIT" == "openrc" ]]; then
    command -v rc-update >/dev/null 2>&1
    if readlink -f /sbin/init | grep -q systemd; then
        echo "ERROR: systemd is still selected as PID 1." >&2
        exit 1
    fi
else
    readlink -f /sbin/init | grep -q systemd
    systemctl --version
fi


echo "==> Cleaning package cache"
apt-get clean
rm -rf /var/lib/apt/lists/*

rm -f /usr/sbin/policy-rc.d

echo "==> Chroot configuration complete"
CHROOT

echo "==> Preparing Calamares launcher"

mkdir -p "$ROOTFS/usr/share/applications"

CALAMARES_DESKTOP="$ROOTFS/usr/share/applications/nova-installer.desktop"

if [[ -s "$CALAMARES_DESKTOP" ]]; then
    mkdir -p "$ROOTFS/home/nova/Desktop"
    cp "$CALAMARES_DESKTOP" "$ROOTFS/home/nova/Desktop/Install NOVA Linux.desktop"
    chmod 0755 "$ROOTFS/home/nova/Desktop/Install NOVA Linux.desktop"

    NOVA_UID="$(chroot "$ROOTFS" id -u nova)"
    NOVA_GID="$(chroot "$ROOTFS" id -g nova)"
    chown -R "$NOVA_UID:$NOVA_GID" "$ROOTFS/home/nova"
else
    echo "ERROR: NOVA Calamares desktop entry was not created." >&2
    exit 1
fi

echo "==> Installing wallpaper"

if [[ -f "$PWD/Nova Wallpaper.png" ]]; then
    install -D -m 0644 \
        "$PWD/Nova Wallpaper.png" \
        "$ROOTFS/usr/share/wallpapers/Vibes/Nova Wallpaper.png"

    # Provide a tray-based Wi-Fi control on lightweight desktops.
    if [[ "$DESKTOP" == "xfce" || "$DESKTOP" == "cinnamon" || "$DESKTOP" == "mate" || "$DESKTOP" == "lxde" || "$DESKTOP" == "lxqt" ]]; then
        install -d -m 0755 "$ROOTFS/etc/xdg/autostart"
        cat > "$ROOTFS/etc/xdg/autostart/nm-applet.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=Network Connections
Comment=Manage wired and wireless network connections
Exec=nm-applet
Terminal=false
X-GNOME-Autostart-enabled=true
EOF
    fi

    # Seed wallpaper settings for the live user and future users. The ISO
    # uses --no-install-recommends, so PCManFM managers are installed above.
    case "$DESKTOP" in
        lxde)
            install -d -m 0755 "$ROOTFS/home/nova/.config/pcmanfm/LXDE"
            cat > "$ROOTFS/home/nova/.config/pcmanfm/LXDE/desktop-items-0.conf" <<'EOF'
[*]
wallpaper_mode=stretch
wallpaper=/usr/share/wallpapers/Vibes/Nova Wallpaper.png
desktop_bg=#10131b
desktop_fg=#ffffff
desktop_shadow=#000000
show_wm_menu=1
EOF
            install -D -m 0644 "$ROOTFS/home/nova/.config/pcmanfm/LXDE/desktop-items-0.conf" \
                "$ROOTFS/etc/skel/.config/pcmanfm/LXDE/desktop-items-0.conf"
            ;;
        lxqt)
            install -d -m 0755 "$ROOTFS/home/nova/.config/pcmanfm-qt/lxqt"
            cat > "$ROOTFS/home/nova/.config/pcmanfm-qt/lxqt/settings.conf" <<'EOF'
[Desktop]
WallpaperMode=stretch
Wallpaper=/usr/share/wallpapers/Vibes/Nova Wallpaper.png
BgColor=#10131b
FgColor=#ffffff
ShadowColor=#000000
EOF
            install -D -m 0644 "$ROOTFS/home/nova/.config/pcmanfm-qt/lxqt/settings.conf" \
                "$ROOTFS/etc/skel/.config/pcmanfm-qt/lxqt/settings.conf"
            ;;
    esac
else
    echo "NOTICE: Nova Wallpaper.png not found."
fi

chroot "$ROOTFS" chown -R nova:nova /home/nova/.config

echo "==> Preparing the live root mount points"

# live-boot mounts /dev, /proc, /sys and /run into the mounted SquashFS
# root. Keep these directories in the image: excluding the directories
# themselves removes the mount points and makes /init fail before switch_root.
for mountpoint in \
    "$ROOTFS/dev/pts" \
    "$ROOTFS/dev" \
    "$ROOTFS/proc" \
    "$ROOTFS/sys"; do
    if mountpoint -q "$mountpoint"; then
        umount "$mountpoint"
    fi
done

mkdir -p "$ROOTFS/dev/pts" "$ROOTFS/proc" "$ROOTFS/sys" "$ROOTFS/run" "$ROOTFS/tmp"
chmod 0755 "$ROOTFS/dev" "$ROOTFS/dev/pts" "$ROOTFS/proc" "$ROOTFS/sys" "$ROOTFS/run" "$ROOTFS/tmp"

echo "==> Building SquashFS"

# Do not exclude dev/proc/sys/run/tmp: live-boot needs their empty
# mount-point directories to exist inside the SquashFS root.
mksquashfs \
    "$ROOTFS" \
    "$ISO_ROOT/live/filesystem.squashfs" \
    -comp xz \
    -b 1M \
    -noappend

echo "==> Finding kernel and initramfs"

KERNEL="$(basename "$(find "$ROOTFS/boot" -maxdepth 1 -name 'vmlinuz-*' | sort -V | tail -n1)")"
INITRD="$(basename "$(find "$ROOTFS/boot" -maxdepth 1 -name 'initrd.img-*' | sort -V | tail -n1)")"

if [[ -z "$KERNEL" || -z "$INITRD" ]]; then
    echo "ERROR: Kernel or initramfs not found." >&2
    exit 1
fi

cp "$ROOTFS/boot/$KERNEL" "$ISO_ROOT/live/vmlinuz"
cp "$ROOTFS/boot/$INITRD" "$ISO_ROOT/live/initrd.img"

echo "==> Writing GRUB configuration"

cat > "$ISO_ROOT/boot/grub/grub.cfg" <<'EOF'
set timeout=5
set default=0

menuentry "NOVA Linux Live" {
    linux /live/vmlinuz boot=live components quiet splash username=nova hostname=nova console=tty0 console=ttyS0,115200n8 rw
    initrd /live/initrd.img
}
EOF

echo "==> Creating hybrid BIOS/UEFI ISO"

ISO="$OUT_DIR/NOVA-Linux-${VERSION}-${INIT}-${DESKTOP}-amd64.iso"

grub-mkrescue -o "$ISO" "$ISO_ROOT"

echo "==> Creating checksum"
sha256sum "$ISO" > "$ISO.sha256"

echo "==> NOVA Linux ${INIT}/${DESKTOP} ISO created"

ls -lh "$ISO" "$ISO.sha256"
