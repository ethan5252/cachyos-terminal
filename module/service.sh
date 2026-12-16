#!/system/bin/sh
# KernelSU module: restore the CachyOS payload of the stock Linux Terminal app.
# Runs once per boot; only acts if the payload marker is missing (fresh install
# or the app/APEX update replaced files/linux with stock Debian).

MODDIR=${0%/*}
P=/data/user/10/com.android.virtualization.terminal/files/linux
MARKER="$P/.cachyos_payload"
VERSION_FILE="$P/.cachyos_payload_version"
PAYLOAD_VERSION=v1.3
LOG=/data/adb/cachyos-terminal.log

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG"; }

# Wait for CE storage of user 10 (and boot) to be ready.
i=0
while [ $i -lt 120 ]; do
    [ -d "$P" ] && [ -f "$P/cidata.iso" ] && break
    sleep 1
    i=$((i+1))
done
[ -d "$P" ] || { log "payload dir not present; nothing to do"; exit 0; }

# Already installed at this payload version and using the ttyd terminal config? Nothing to do.
if [ -f "$MARKER" ] && [ -f "$P/root_part" ] && grep -q '"use_virtio_console"[[:space:]]*:[[:space:]]*false' "$P/vm_config.json" 2>/dev/null && [ "$(cat "$VERSION_FILE" 2>/dev/null)" = "$PAYLOAD_VERSION" ]; then
    exit 0
fi

log "restoring CachyOS payload into $P"
am force-stop --user 10 com.android.virtualization.terminal >/dev/null 2>&1
sleep 2

# Preserve the stock Debian image the first time, otherwise drop the clobbered one.
if [ -f "$P/root_part" ]; then
    if [ ! -f "$P/root_part.dist-backup" ]; then
        mv "$P/root_part" "$P/root_part.dist-backup"
        log "moved existing root_part -> root_part.dist-backup"
    else
        rm -f "$P/root_part"
    fi
fi

rm -f "$P/root_part"
if [ -f "$MODDIR/payload/root_part.img" ]; then
    # Local sparse snapshot (built by scripts/install-module.sh)
    "$MODDIR/bin/sparsecopy" "$MODDIR/payload/root_part.img" "$P/root_part" >/dev/null 2>&1
    if [ ! -s "$P/root_part" ]; then
        log "sparsecopy failed; falling back to byte copy"
        rm -f "$P/root_part"
        cat "$MODDIR/payload/root_part.img" > "$P/root_part"
    fi
fi
if [ ! -s "$P/root_part" ] && [ -f "$MODDIR/payload/root_part.img.gz" ]; then
    # Release zip payload: gzip-compressed 8G ext4 image. The app truncates
    # root_part to 215G on launch and the guest's fstab (x-systemd.growfs)
    # grows the filesystem to fill it on boot.
    log "decompressing payload/root_part.img.gz"
    if [ -x /system/bin/gzip ]; then
        /system/bin/gzip -dc "$MODDIR/payload/root_part.img.gz" > "$P/root_part"
    elif [ -x /data/adb/magisk/busybox ]; then
        /data/adb/magisk/busybox gunzip -c "$MODDIR/payload/root_part.img.gz" > "$P/root_part"
    else
        /data/adb/ksu/bin/busybox gunzip -c "$MODDIR/payload/root_part.img.gz" > "$P/root_part"
    fi
fi
if [ ! -s "$P/root_part" ]; then
    log "ERROR: no usable payload found in $MODDIR/payload"
    exit 1
fi

cp -f "$MODDIR/payload/vm_config.json" "$P/vm_config.json"

OWNER="$(stat -c %u:%g "$P/cidata.iso" 2>/dev/null)"
[ -n "$OWNER" ] || OWNER=1010205:1010205
chown "$OWNER" "$P/root_part" "$P/vm_config.json" 2>/dev/null
chmod 600 "$P/root_part" "$P/vm_config.json"
touch "$P/.cachyos_payload"
chown "$OWNER" "$P/.cachyos_payload" 2>/dev/null
chmod 600 "$P/.cachyos_payload"
# Match the stock payload files' SELinux context (including MCS categories) so
# the app can open root_part/vm_config.json even if SELinux is enforcing.
CTX="$(stat -c %C "$P/cidata.iso" 2>/dev/null)"
[ -n "$CTX" ] && chcon "$CTX" "$P/root_part" "$P/vm_config.json" "$P/.cachyos_payload" 2>/dev/null
echo "$PAYLOAD_VERSION" > "$VERSION_FILE"
chown "$OWNER" "$VERSION_FILE" 2>/dev/null
chmod 600 "$VERSION_FILE"
[ -n "$CTX" ] && chcon "$CTX" "$VERSION_FILE" 2>/dev/null
sync
log "CachyOS payload restored ($(stat -c %s "$P/root_part") bytes)"
