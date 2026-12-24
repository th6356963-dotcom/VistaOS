#!/usr/bin/env bash
# Builds a bootable live ISO (LiteOS) based on Ubuntu 24.04 (amd64)
# Usage on an Ubuntu 24.04 machine: sudo bash build-liteos-iso.sh
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Run with sudo"; exit 1; }

WORK=/var/tmp/liteos
ROOT=$WORK/root
ISO=$WORK/iso
OUT=$PWD/liteos.iso
MIRROR=http://archive.ubuntu.com/ubuntu

apt-get update
apt-get install -y debootstrap squashfs-tools xorriso mtools grub-pc-bin grub-efi-amd64-bin grub-common

cleanup() { for m in dev/pts dev proc sys; do umount -l "$ROOT/$m" 2>/dev/null || true; done; }
trap cleanup EXIT
cleanup
rm -rf --one-file-system "$WORK"
mkdir -p "$ROOT" "$ISO/casper" "$ISO/boot/grub"

debootstrap --arch=amd64 noble "$ROOT" "$MIRROR"

for s in noble noble-updates noble-security; do
  echo "deb $MIRROR $s main restricted universe multiverse"
done > "$ROOT/etc/apt/sources.list"

mount --bind /dev "$ROOT/dev"
mount --bind /dev/pts "$ROOT/dev/pts"
mount -t proc proc "$ROOT/proc"
mount -t sysfs sys "$ROOT/sys"
cp -L /etc/resolv.conf "$ROOT/etc/resolv.conf"

cat > "$ROOT/tmp/setup.sh" <<'CHROOT'
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive LANG=C
apt-get update
apt-get install -y --no-install-recommends \
  linux-generic casper sudo network-manager network-manager-gnome \
  xserver-xorg xinit x11-xkb-utils openbox lightdm lightdm-gtk-greeter \
  tint2 lxterminal pcmanfm pavucontrol pipewire-audio dbus-x11 policykit-1-gnome \
  fonts-noto-core zram-tools pciutils mesa-utils ubuntu-drivers-common \
  ca-certificates curl

# Firefox as a deb from Mozilla (no snap)
install -d -m 0755 /etc/apt/keyrings
curl -fsSL https://packages.mozilla.org/apt/repo-signing-key.gpg -o /etc/apt/keyrings/mozilla.asc
echo "deb [signed-by=/etc/apt/keyrings/mozilla.asc] https://packages.mozilla.org/apt mozilla main" > /etc/apt/sources.list.d/mozilla.list
printf 'Package: *\nPin: origin packages.mozilla.org\nPin-Priority: 1000\n' > /etc/apt/preferences.d/mozilla
apt-get update
apt-get install -y firefox

cat > /usr/local/bin/gpu-run <<'EOF'
#!/bin/sh
if command -v nvidia-smi >/dev/null 2>&1; then
  export __NV_PRIME_RENDER_OFFLOAD=1 __GLX_VENDOR_LIBRARY_NAME=nvidia __VK_LAYER_NV_optimus=NVIDIA_only
else
  export DRI_PRIME=1
fi
exec "$@"
EOF
chmod +x /usr/local/bin/gpu-run

cat > /etc/xdg/openbox/autostart <<'EOF'
setxkbmap -layout us,ara -option grp:alt_shift_toggle &
tint2 &
nm-applet &
/usr/lib/policykit-1-gnome/polkit-gnome-authentication-agent-1 &
EOF

cat > /etc/xdg/openbox/menu.xml <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<openbox_menu xmlns="http://openbox.org/3.4/menu">
  <menu id="root-menu" label="LiteOS">
    <item label="Firefox"><action name="Execute"><command>firefox</command></action></item>
    <item label="Files"><action name="Execute"><command>pcmanfm</command></action></item>
    <item label="Terminal"><action name="Execute"><command>lxterminal</command></action></item>
    <item label="Sound"><action name="Execute"><command>pavucontrol</command></action></item>
    <item label="Reboot"><action name="Execute"><command>systemctl reboot</command></action></item>
    <item label="Shutdown"><action name="Execute"><command>systemctl poweroff</command></action></item>
  </menu>
</openbox_menu>
EOF

printf 'network:\n  version: 2\n  renderer: NetworkManager\n' > /etc/netplan/01-nm.yaml
chmod 600 /etc/netplan/01-nm.yaml
echo liteos > /etc/hostname
systemctl set-default graphical.target
update-initramfs -u
apt-get clean
CHROOT
chroot "$ROOT" bash /tmp/setup.sh
rm -f "$ROOT/tmp/setup.sh"
truncate -s 0 "$ROOT/etc/machine-id"
cleanup

cp "$(ls -v "$ROOT"/boot/vmlinuz-* | tail -1)" "$ISO/casper/vmlinuz"
cp "$(ls -v "$ROOT"/boot/initrd.img-* | tail -1)" "$ISO/casper/initrd"
mksquashfs "$ROOT" "$ISO/casper/filesystem.squashfs" -comp xz

cat > "$ISO/boot/grub/grub.cfg" <<'EOF'
set timeout=5
menuentry "LiteOS" {
  linux /casper/vmlinuz boot=casper quiet ---
  initrd /casper/initrd
}
EOF

grub-mkrescue -o "$OUT" "$ISO"
echo "Done: $OUT"
