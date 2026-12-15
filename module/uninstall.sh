#!/system/bin/sh
# Runs when the module is removed: put the stock Debian rootfs back if a backup exists.
P=/data/user/10/com.android.virtualization.terminal/files/linux
if [ -f "$P/root_part.dist-backup" ]; then
    am force-stop --user 10 com.android.virtualization.terminal >/dev/null 2>&1
    sleep 2
    rm -f "$P/root_part"
    mv "$P/root_part.dist-backup" "$P/root_part"
    rm -f "$P/.cachyos_payload"
    OWNER="$(stat -c %u:%g "$P/cidata.iso" 2>/dev/null)"
    [ -n "$OWNER" ] || OWNER=1010205:1010205
    chown "$OWNER" "$P/root_part" 2>/dev/null
    chmod 600 "$P/root_part"
    sync
fi
