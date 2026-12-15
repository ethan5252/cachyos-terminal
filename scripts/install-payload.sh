#!/system/bin/sh
# Install a CachyOS rootfs image into the stock Android Linux Terminal app.
# Run from adb or an Android root shell — NOT from inside the Terminal VM
# (force-stopping the app kills the VM hosting that session).
#
# Usage (on device): sh install-payload.sh [rootfs-image]
# Default image: /data/local/tmp/arch-root_part
# Optional ttyd-mode config: /data/local/tmp/vm_config_arch_ttyd.json
set -e
P=/data/user/10/com.android.virtualization.terminal/files/linux
SRC="${1:-/data/local/tmp/arch-root_part}"
CFG=/data/local/tmp/vm_config_arch_ttyd.json
[ -f "$CFG" ] || CFG=/data/local/tmp/vm_config.json

echo "Stopping Terminal app (this kills its current VM)..."
am force-stop --user 10 com.android.virtualization.terminal
sleep 3

echo "Backing up current root_part -> root_part.dist-backup"
if [ -f "$P/root_part" ]; then
    if [ ! -f "$P/root_part.dist-backup" ]; then
        mv "$P/root_part" "$P/root_part.dist-backup"
    fi
fi

echo "Installing CachyOS root filesystem ($SRC)"
rm -f "$P/root_part"
if [ "$(dirname "$SRC")" = "$(dirname "$P")" ] || [ "$(dirname "$SRC")" = "/data/local/tmp" ]; then
    mv "$SRC" "$P/root_part"
else
    cp "$SRC" "$P/root_part"
fi

OWNER="$(stat -c %u:%g "$P/cidata.iso" 2>/dev/null)"
[ -n "$OWNER" ] || OWNER=1010205:1010205
chown "$OWNER" "$P/root_part"
chmod 600 "$P/root_part"

echo "Installing VM config ($CFG)"
cp "$CFG" "$P/vm_config.json"
chown "$OWNER" "$P/vm_config.json"
chmod 600 "$P/vm_config.json"
touch "$P/.cachyos_payload"
chown "$OWNER" "$P/.cachyos_payload"
chmod 600 "$P/.cachyos_payload"
CTX="$(stat -c %C "$P/cidata.iso" 2>/dev/null)"
[ -n "$CTX" ] && chcon "$CTX" "$P/root_part" "$P/vm_config.json" "$P/.cachyos_payload" 2>/dev/null

# Keep cidata.iso, completed, build_id, cidata.build_id untouched.
ls -l "$P"

echo "Starting Terminal app"
am start -n com.android.virtualization.terminal/.new2.ui.MainActivity --user 10
echo "Done. Grow the filesystem inside the guest: sudo resize2fs /dev/vda1"
