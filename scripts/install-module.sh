#!/usr/bin/env bash
# Install/refresh the cachyos-terminal KernelSU module on a connected device.
#
# - Pushes module files to /data/adb/modules/cachyos-terminal/
# - Builds the static sparsecopy helper and pushes it
# - Snapshots the device's current Terminal app root_part into payload/root_part.img
#   (unless it already exists; set FORCE=1 to refresh it)
# - Marks the installed payload with .cachyos_payload
#
# Requires: adb with root shell (KernelSU), gcc on the host, and a device whose
# Linux Terminal app already runs the CachyOS payload.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ADB="${ADB:-adb}"
[ -n "${ANDROID_SERIAL:-}" ] && ADB="$ADB -s $ANDROID_SERIAL"
M=/data/adb/modules/cachyos-terminal
P=/data/user/10/com.android.virtualization.terminal/files/linux

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "==> building sparsecopy (static)"
gcc -O2 -static -o "$TMP/sparsecopy" "$ROOT/module/bin/sparsecopy.c"

echo "==> pushing module files"
$ADB shell "mkdir -p $M/bin $M/payload"
$ADB push "$ROOT/module/module.prop" "$ROOT/module/service.sh" "$ROOT/module/uninstall.sh" "$M/" >/dev/null
$ADB push "$ROOT/module/payload/vm_config.json" "$M/payload/vm_config.json" >/dev/null
$ADB push "$TMP/sparsecopy" "$M/bin/sparsecopy" >/dev/null

echo "==> configuring module on device"
$ADB shell "set -e
  chmod 755 $M/service.sh $M/uninstall.sh $M/bin/sparsecopy
  chmod 644 $M/module.prop $M/payload/vm_config.json
  chown -R root:root $M
  if [ ! -f $P/.cachyos_payload ]; then
    echo 'ERROR: Terminal app payload is not CachyOS (marker $P/.cachyos_payload missing)' >&2
    exit 1
  fi
  if [ ! -s $M/payload/root_part.img ] || [ \"\${FORCE:-0}\" = 1 ]; then
    echo '==> snapshotting root_part (sparse copy)...'
    rm -f $M/payload/root_part.img
    $M/bin/sparsecopy $P/root_part $M/payload/root_part.img
  fi
  ls -ls $M/payload/root_part.img
  OWNER=\$(stat -c '%u:%g' $P/cidata.iso 2>/dev/null || echo 1010205:1010205)
  touch $P/.cachyos_payload
  chown \$OWNER $P/.cachyos_payload
  chmod 600 $P/.cachyos_payload
  CTX=\$(stat -c %C $P/cidata.iso 2>/dev/null)
  [ -n \"\$CTX\" ] && chcon \"\$CTX\" $P/root_part $P/vm_config.json $P/.cachyos_payload 2>/dev/null || true
  sync
  echo '==> module installed: cachyos-terminal'
"
