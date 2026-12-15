#!/system/bin/sh
# Roll the Terminal app payload back to the stock Debian rootfs.
# Run from adb or an Android root shell — NOT from inside the VM.
set -e
P=/data/user/10/com.android.virtualization.terminal/files/linux

echo "Stopping Terminal app..."
am force-stop --user 10 com.android.virtualization.terminal
sleep 3

if [ -f "$P/root_part.dist-backup" ]; then
    echo "Restoring stock Debian rootfs (CachyOS image kept as root_part.cachyos)"
    rm -f "$P/root_part.cachyos"
    [ -f "$P/root_part" ] && mv "$P/root_part" "$P/root_part.cachyos"
    mv "$P/root_part.dist-backup" "$P/root_part"
    rm -f "$P/.cachyos_payload"
    OWNER="$(stat -c %u:%g "$P/cidata.iso" 2>/dev/null)"
    [ -n "$OWNER" ] || OWNER=1010205:1010205
    chown "$OWNER" "$P/root_part"
    chmod 600 "$P/root_part"
else
    echo "No root_part.dist-backup found; nothing to restore."
fi

am start -n com.android.virtualization.terminal/.new2.ui.MainActivity --user 10
echo "Rollback done."
