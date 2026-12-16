# How it works — technical notes

## 1. The Terminal app and the payload contract

`com.android.virtualization.terminal` (`VmTerminalAppGoogle` fork, v17, inside the
signed `com.android.virt` APEX) launches a **custom AVF VM** (crosvm, `/dev/kvm`,
not Microdroid) from:

```
/data/user/10/com.android.virtualization.terminal/files/linux/
```

| File | Role |
|---|---|
| `root_part` | bare ext4 image, label `ROOT`, attached as `/dev/vda1` |
| `vmlinuz` | guest kernel (`6.12.93-android16` here) |
| `initrd.img` | guest initramfs; honors `root=/dev/vda1` |
| `vm_config.json` | re-read every launch: kernel/initrd/params/disks/memory/GPU/console/network |
| `cidata.iso` | cloud-init NoCloud seed (10,313,728 bytes, byte-identical to the APEX asset) |
| `build_id` | `<target>-<build>-<date>` string (upgrade gate) |
| `cidata.build_id` | seed build id `16043602` (upgrade gate) |
| `completed` | empty marker; presence = installed |
| `root_part_backup` | previous rootfs kept by the app on upgrade |

`vm_config.json` schema accepted by both the app and the on-device CLI
`/apex/com.android.virt/bin/vm run <config.json>`. The app regenerates
`.../vm/<name>/config.xml` from it on each launch and injects `wayland_bridge=true`,
`console=ttyS0` and `earlycon` when absent. It also appends `hostname=<vm name>` to
the guest cmdline.

Ownership: the payload directory belongs to `u10_a205` (uid 1010205), files mode
`0600`. Use that uid/gid when replacing files.

### Launch log tags (`adb logcat`)

* `VmTerminalApp` — state machine, `VM is running (CID: ...)`, `Parsing VM config`,
  `Truncated space to: 230720274432 bytes`, terminal address & key.
* `AndroidToVmBridge` — `Bridge started on 127.0.0.1:<port> (Target VM: <cid>:7681)`,
  client connect/disconnect.
* `<vm name>-console` (e.g. `arch-console`) — full serial console output.

## 2. Terminal transports

1. **ttyd over vsock** — `/usr/local/bin/ttyd -i /run/ttyd/ttyd.sock -W … setpriv
   --reuid=droid --regid=users --init-groups /bin/bash -l`, plus
   `socat VSOCK-LISTEN:7681,fork,reuseaddr UNIX-CONNECT:/run/ttyd/ttyd.sock`.
   The app's `AndroidToVmBridge` listens on `127.0.0.1:<port>` and forwards to
   guest vsock 7681; the WebView loads `http://localhost:<port>/?access_token=<key>`
   and speaks ttyd's WebSocket protocol.
   The access token and port appear in logcat:
   `TerminalAddress(ipAddress=localhost, port=PORT, key=KEY)`.
   **This is the config shipped here** (`use_virtio_console: false`).
2. **Serial console** — `use_virtio_console: true` makes the app show `ConsoleView`
   reading/writing the VM serial port. With a getty on `hvc0` and the app's console
   on `ttyS0`, input and output get mangled; don't use it. The serial getty is
   still enabled in the image as a rescue path (`hvc0`, login `droid` / `droid`).

### Login shell vs `chsh`

`cidata.iso`'s `root_files` installs `ttyd_uds.service` with a hardcoded command:

```
ExecStart=/usr/local/bin/ttyd -i /run/ttyd/ttyd.sock -t disableLeaveAlert=true -W \
  /usr/bin/setpriv --reuid=droid --regid=users --init-groups /bin/bash -l
Environment=SHELL=/bin/bash
```

`chsh -s /usr/bin/zsh droid` correctly updates `/etc/passwd` and works for a
getty/login session, but the app terminal never invokes `login` — ttyd spawns
`/bin/bash -l` directly. Fix (applied in this image and captured in the module
snapshot):

* `/usr/local/bin/ttyd-login-shell` resolves `droid`'s login shell from
  `getent passwd droid` (fallback `/bin/bash`), exports `SHELL`, and execs
  `setpriv … "$SHELL" -l`.
* `ttyd_uds.service` `ExecStart` ends with `-W /usr/local/bin/ttyd-login-shell`
  and no longer sets `Environment=SHELL`.
* `systemctl daemon-reload && systemctl restart ttyd_uds` — restoring ttyd kills
  the active terminal connection, which makes the app stop the VM
  (`VM stopped. reason: 1`), so simply reopen/re-launch the Terminal app after
  the restart.

Files are in `guest/` at the repo root. Verified: `chsh` to zsh → next app
terminal session has `SHELL=/usr/bin/zsh`, `ZSH_VERSION=5.9.2`.

### Driving ttyd from the host (optional)

```sh
adb forward tcp:18080 tcp:<bridge_port>
# WebSocket: ws://127.0.0.1:18080/ws?access_token=<key>, subprotocol "tty"
# 1) send binary {"columns":120,"rows":40}  -> spawns the pty
# 2) send binary "0" + input
# 3) send binary "1" + {"columns":..,"rows":..} to resize
```

`module/`-independent helper: the controller script originally written for this
workflow is reproducible in ~60 lines of Python (websocket-client). A new
WebSocket gets its own `bash -l` as `droid`; the app's WebView keeps its own
session.

## 3. Guest contract from `cidata.iso`

`user-data` (cloud-config):

* creates user `droid` (uid 1000, password `droid`, groups `sudo, video, renderer`,
  `NOPASSWD` sudo, shell `/bin/bash`; note `no_user_group: true`, gid `users` = 982);
* writes `/home/droid/.bash_aliases`;
* `runcmd`: stops ssh, purges `openssh-server` (apt; harmless failure on Arch),
  mounts `/dev/vdb` at `/mnt/cidata`, runs `/mnt/cidata/init.sh`.

`init.sh` copies `root_files/` into `/` and enables:

| Unit | Purpose |
|---|---|
| `attach-cidata.service` | seeds cloud-init config |
| `backup_mount.service` | backup mount |
| `mnt-shared.automount` / `mnt-shared.mount` | virtiofs share of Android storage |
| `ttyd_uds.service` | ttyd on `/run/ttyd/ttyd.sock` |
| `ttyd_vsock_bridge.path` + `.service` | socat vsock 7681 → ttyd socket |
| `linux_vm_manager.service` | guest agent (`/usr/bin/linux_vm_manager` + `libbinder*`, `libbase`, etc. in `/usr/lib64`) |
| `sommelier.service` + user `weston.service`/`weston.socket` | GUI path (Wayland bridge) |
| `/usr/bin/url_forwarder_wrapper`, `/usr/share/applications/url_forwarder.desktop` | URL forwarding |

`root_files/` also installs `/etc/profile.d/activate_display.sh` and
`restore-backup.sh`. `activate_display.sh` sources
`/usr/local/bin/enable_display` on every interactive `droid` shell when
`wayland_bridge` is in `/proc/cmdline`; that spawns a `systemd-run` login session
on tty1 and starts the user `weston.service` after 3 s. If `weston` is not
installed this prints `Job for weston.service failed` on every shell — the image
ships `weston` + `xorg-xwayland` so it stays quiet and GUI apps can start.

## 4. Building the rootfs

Performed inside the device's own stock Debian VM (or any Arch-capable builder):

1. Arch Linux official bootstrap (`archlinux-bootstrap-x86_64.tar.zst`), chroot,
   `pacman -Syu`.
2. Add CachyOS repo + `cachyos-keyring`, `cachyos-mirrorlist`,
   `cachyos-settings`; install `cloud-init socat ttyd sudo dbus iproute2 iputils
   e2fsprogs util-linux python ca-certificates nano less procps-ng kmod dhcpcd
   openssh wl-clipboard vulkan-swrast vulkan-virtio vulkan-gfxstream vulkan-tools
   mesa-utils weston xorg-xwayland`.
   - copy `guest/tcpstates-libbpf` to `/usr/sbin/tcpstates-libbpf` (0755) — the
     stock Debian `/usr/sbin/tcpstates-libbpf` eBPF helper is not packaged on
     Arch, and `linux_vm_manager` needs it to report active TCP ports to Android.
   - symlink `/usr/lib/ssh/sftp-server` to `/usr/libexec/openssh/sftp-server`
     and `/usr/lib/openssh/sftp-server` for app SFTP file access.
   - copy the stock Debian `/usr/local/bin/sommelier` (Wayland proxy, not in
     cidata `root_files`) into the rootfs and `systemctl --global enable
     sommelier.service` so Wayland clients get Android windows (`wayland-proxy-0`).
   - create `/etc/cloud/cloud-init.disabled` so `cloud-init status --wait`
     returns immediately (cloud-init services are not enabled on this image and
     apps such as Antigravity wait on it before starting sshd).
3. Brand `/etc/os-release` and `/etc/lsb-release` as CachyOS Linux.
4. Copy `cidata.iso`'s `root_files/` (guest agent + libs, systemd units, profile
   scripts) into the rootfs; create `droid` (uid 1000, gid `users` = 982,
   wheel/video), set password `droid`, NOPASSWD sudo; enable `ttyd_uds`,
   `ttyd_vsock_bridge.path`, `linux_vm_manager`, `cloud-init` etc.
5. `/etc/fstab`: `/dev/vda1 / ext4 rw,relatime 0 1`; kernel params include `rw`
   (without it logind/cloud-init fail on read-only root). `vm_config.json` must
   keep `"name": "debian"`: Android 17 `virtmgr` only starts the host vsock RPC
   service (`IVirtualMachineService` on port = guest CID) when a raw VM config's
   name is `debian` or `microdroid`, otherwise `linux_vm_manager` dies with
   `DEAD_OBJECT` and port forwarding / SFTP / clipboard sync stop working.
6. Build the image: `truncate -s 3G root_part && mkfs.ext4 -L ROOT -d rootfs root_part`.
7. Guest-side config applied after first boot (or pre-baked): `/etc/systemd/network/20-wired.network`
   (`[Match] Name=en*` + `[Network] DHCP=yes`), `timedatectl set-timezone Europe/London`,
   `locale-gen` + `en_GB.UTF-8` in `/etc/locale.conf`, `resize2fs /dev/vda1`.

### Verification performed

* VM boots under the stock app to CachyOS Linux (`/etc/os-release`, uname
  `6.12.93-android16`), getty on `hvc0`, ttyd listens on `/run/ttyd/ttyd.sock`.
* ttyd over vsock bridge works; `droid` bash opens without login; `sudo -n true` → ok.
* After app restart: timezone/locale/network/212 GB root persist; app truncates
  `root_part` to 230,720,274,432 bytes; `resize2fs /dev/vda1` grows online to
  212 GB (202 GB free); `pacman -Sy` and `https://cachyos.org` work.
* KernelSU module: idempotent no-op when installed; simulated stock reinstall
  (marker removed) restores in ~10 s; restored image is e2fsck-clean (56,643
  files, 0.1% non-contiguous) and boots with all guest config intact.

## 5. Upgrade & persistence model

* The stock app treats `completed` as "installed"; `build_id`/`cidata.build_id`
  gates decide whether to reinstall stock files on launch.
* Keep `cidata.iso`, `completed`, `build_id`, `cidata.build_id` untouched.
* An app/APEX update that installs newer stock files will overwrite the payload
  directory; the KernelSU module's `service.sh` detects the missing
  `.cachyos_payload` marker and restores the snapshot at next boot (or run it
  manually after the update).
* The module's snapshot lives at
  `/data/adb/modules/cachyos-terminal/payload/root_part.img` (sparse, apparent
  230,720,274,432 bytes, ~3 GB physical). A marker file
  `/data/user/10/com.android.virtualization.terminal/files/linux/.cachyos_payload`
  records that the CachyOS payload is installed. `service.sh` logs only when it
  acts, to `/data/adb/cachyos-terminal.log`.

## 5b. Release zip payload (compressed 8 GB image)

The GitHub release ships a single KernelSU-flashable zip (~772 MB) containing
`module.prop`, `customize.sh`, `service.sh`, `uninstall.sh`, `bin/sparsecopy`,
`payload/vm_config.json` and `payload/root_part.img.gz`.

* The rootfs snapshot was shrunk offline to 8 GB with Android's
  `/system/bin/resize2fs` (fs used ~1.7 GB, 524288 inodes) and gzipped to
  808,458,599 bytes (sha256
  `35ba8bbc1df447bbfafc05878c2fb9d6d7c48719c69657c67023964e90eeecf7`).
* The guest's `/etc/fstab` root entry carries `x-systemd.growfs`, so after the
  app truncates `root_part` to 230,720,274,432 bytes the guest's
  `systemd-growfs-root.service` expands the filesystem to 212 GB during boot
  (verified: shrink to 8 GB → boot → 212 GB, 202-204 GB free).
* `service.sh` accepts either `payload/root_part.img` (sparse snapshot) or
  `payload/root_part.img.gz`; for the gz path it decompresses with
  `/system/bin/gzip -dc` (fallback `/data/adb/ksu/bin/busybox gunzip -c`) into
  `root_part` (~77 s on device), then fixes owner/mode and SELinux context.
* Verified on-device with KernelSU's installer:
  `/data/adb/ksud module install cachyos-terminal-v1.1.zip` extracts and reports
  "Module installed successfully!"; simulating a clobbered payload (marker
  removed) restores in 77 s, the restored image is e2fsck-clean
  (59285/524288 files, 443405/2097152 blocks) and the next boot grows it back to
  212 GB with zsh, sudo and network intact.

## 6. SELinux

The guest VM has its own kernel and none of Android's SELinux policy applies
inside it. On the Android side SELinux is **not inherently required to be
permissive** for the payload swap, but file contexts matter:

* The stock payload files are labelled
  `u:object_r:vmlauncher_app_data_file:s0:c205,c256,c522,c768`, matching the
  app process domain `u:r:vmlauncher_app:s0:c205,c256,c522,c768`. Files moved in
  from `/data/local/tmp` or created by a root/`ksu` process lose those MCS
  categories (`…:s0`).
* Under enforcing that mismatch can break the app's access to `root_part` /
  `vm_config.json`. The module and install scripts therefore copy the SELinux
  context from `cidata.iso` onto the installed files
  (`chcon "$(stat -c %C "$P/cidata.iso")" …`); `restorecon` is *not* a safe
  substitute here — on this build a dry run wanted to relabel `vm_config.json`
  to a different category (`c532`) than the app's own context (`c522`).
* The ROM itself is locked permissive (`androidboot.selinux=permissive
  gbos_permissive` on the kernel cmdline; `setenforce 1` and writing
  `/sys/fs/selinux/enforce` leave it at 0), so enforcing behaviour could not be
  exercised on this device. KernelSU's `su` domain handles the root writes;
  under enforcing it would also need permission to run `chcon`.

## 7. Device quirks worth knowing

* No `adb root` on the device — `adb shell` is already uid 0 via KernelSU
  (`u:r:ksu:s0`), and `adb` over Wi-Fi requires TLS pairing on Android 17:
  `adb pair <ip>:<pairing-port> <6-digit-code>` (pairing port from
  `adb mdns services` / `_adb-tls-pairing._tcp`).
* `/` is read-only erofs from the `super` partition; never try to patch the APEX
  or `/system` — everything here lives in `/data`.
* `android.os.Build.isDebuggable()` is false and `Build` is in
  `/system/etc/preloaded-classes`, so `resetprop ro.debuggable 1` can't open the
  app's `/sdcard/linux/images.tar.gz` path at runtime.
* Check disk usage with `du`, not `ls -l`: `root_part` is a sparse 215 GB file.
