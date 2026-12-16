# CachyOS Terminal
> Notice: This entire project was made with a combination of DeepSeek v4.1 Flash 1017 and 1214. It has been tested on a single device. There will be bugs. You have been warned.

The goal of this project is to replace the Debian image that the Terminal app uses with a custom one, with full feature parity. At the moment, most things work, like network, terminal shell, port forwarding, files app integration. However, there will be a few small things that don't work. If you find anything thats broken or want to make a suggestion, add an issue and I'll take a look. At the moment, it only works on x86 devices, excluding the Snapdragon based Googlebooks, however I will try and support them soon.

Boots a full **CachyOS Linux** userspace in the stock Android **Linux Terminal** app
(`com.android.virtualization.terminal`) on the **Surface Go 2 running gbOS86 (`lapis`)**, by
replacing the Debian payload of the app's AVF/crosvm virtual machine. No app
modification, no APK patching — the stock app is used as-is.

Includes a **KernelSU module** (`cachyos-terminal`) that snapshots the configured
payload on `/data` and restores it automatically if a Terminal app / APEX update
clobbers it.

> Tested on: Surface Go 2 running gbOS86 (`lapis`), Android 17 (SDK 37/37.1), gbOS86 build
> `CL3B.260622.276.R5`, `ro.debuggable=0`, KernelSU root adb, SELinux permissive.
> Guest kernel is the stock app-supplied Linux 6.12 (`6.12.93-android16`).
<img width="1920" height="1280" alt="Screenshot_20261215-201151" src="https://github.com/user-attachments/assets/82b0ad7a-2bcd-4888-969f-83bd1a1ccca6" />


---

## How it works

The preinstalled Terminal app is a thin Android front-end around Android's
Virtualization Framework (AVF / crosvm + KVM). It does **not** embed a Linux
root filesystem. On every launch it reads a payload directory in its app data:

```
/data/user/10/com.android.virtualization.terminal/files/linux/
├── root_part        # raw ext4 filesystem image, attached as /dev/vda1 (label ROOT)
├── vmlinuz          # guest kernel
├── initrd.img       # guest initramfs
├── vm_config.json   # VM definition: params, disks, memory, console mode, ...
├── cidata.iso       # cloud-init NoCloud seed ISO (user droid, guest services)
├── build_id         # payload build string (upgrade gate)
├── cidata.build_id  # seed build id, compared with the APEX asset (upgrade gate)
└── completed        # install marker — its presence means "installed"
```

The app stops the VM, edits nothing in the rootfs, and generates the crosvm config
from `vm_config.json` each launch.

```
┌──────────────────────────── Android 17 (host) ────────────────────────────┐
│  com.android.virtualization.terminal (stock APK, user 10)                 │
│     │                                                                      │
│     ├─ VirtualizationService (AVF) ── crosvm ── KVM                        │
│     │        │                                                             │
│     │        │  payload dir: vmlinuz + initrd.img + root_part + cidata.iso │
│     │        ▼                                                             │
│     │   ┌──────────── guest VM (CachyOS userspace, Linux 6.12) ─────────┐  │
│     │   │ /dev/vda1 = root_part (ext4)   /dev/vdb = cidata.iso         │  │
│     │   │ systemd → ttyd on /run/ttyd/ttyd.sock                        │  │
│     │   │ socat VSOCK-LISTEN:7681 → ttyd.sock                           │  │
│     │   └───────────────────────────────────────────────────────────────┘  │
│     │                                                                      │
│     └─ AndroidToVmBridge: 127.0.0.1:<port>  ── vsock 7681 ──► ttyd        │
│           ▲                                                                │
│           └─ WebView (ttyd web terminal)  ← the tabbed terminal UI         │
└────────────────────────────────────────────────────────────────────────────┘
```

### Terminal UI: two paths, use ttyd

* **Serial console** (`"use_virtio_console": true`): the app shows `ConsoleView`,
  reading the VM's serial console. **Avoid this on this image**: with a getty on
  `hvc0` and the app's console on `ttyS0`, input/output get mangled (dropped
  characters, garbled prompts).
* **ttyd over vsock** (`"use_virtio_console": false`, the config shipped here):
  the guest runs [`ttyd`](https://github.com/tsl0922/ttyd) on a unix socket,
  `socat` exposes it on vsock port 7681, and the app bridges a local WebView to
  it. You get a normal tabbed terminal that drops straight into `droid`'s shell —
  no login prompt.

> **`chsh` note:** the stock `ttyd_uds.service` from `cidata.iso` hardcodes
> `/usr/bin/setpriv … /bin/bash -l` (and exports `SHELL=/bin/bash`), so changing
> `droid`'s login shell with `chsh` has no effect in the app terminal — only the
> serial getty/login honors `/etc/passwd`. This image replaces that `ExecStart`
> with `/usr/local/bin/ttyd-login-shell`, which reads `droid`'s shell from
> `/etc/passwd` and sets `SHELL` accordingly (see `guest/ttyd-login-shell` and
> `guest/ttyd_uds.service`). So `sudo chsh -s /usr/bin/zsh droid` takes effect
> on the next terminal session.

### The guest contract (cidata.iso)

The app's `cidata.iso` is a cloud-init NoCloud seed taken from the APEX. Its
`user-data` creates user **`droid`** (uid 1000, password `droid`, NOPASSWD sudo),
then mounts `/dev/vdb` and runs `init.sh`, which copies `root_files/` into `/`
and enables:

* `linux_vm_manager.service` — guest agent (`/usr/bin/linux_vm_manager` + libs)
* `ttyd_uds.service`, `ttyd_vsock_bridge.path`, `ttyd_vsock_bridge.service`
* `attach-cidata.service`, `backup_mount.service`, `mnt-shared.automount`
* `sommelier.service`, `weston` user units, `url_forwarder_wrapper`

The CachyOS image already has all of this pre-baked (the user, the agent binary
and libs from the seed, the systemd units), so the seed is kept only for
appearance and for the guest agent.

### Upgrade gates (from the stock APK)

The app decides to reinstall stock Debian if any of these hold:

* `/sdcard/linux/force_upgrade` exists;
* `build_id` timestamp year < 2026;
* `cidata.build_id` is missing or differs from the APK asset (`16043602`).

Keep `completed`, `build_id`, `cidata.build_id` and `cidata.iso` untouched when
swapping `root_part`/`vm_config.json`. Because an app/APEX update can install new
stock files, the KernelSU module re-applies the payload if the marker file is
gone.

### What is inside the CachyOS image

* Arch Linux official bootstrap + `pacman -Syu`, with the **CachyOS repo,
  keyring, mirrorlist and `cachyos-settings`** configured
  (`/etc/os-release` reads `NAME="CachyOS Linux"`).
* Guest tools: `cloud-init`, `socat`, `ttyd 1.7.7`, `sudo`, `dbus`, `iproute2`,
  `iputils`, `e2fsprogs`, `util-linux`, `python`, `ca-certificates`, `nano`,
  `less`, `procps-ng`, `kmod`, `dhcpcd`, `openssh`, `wl-clipboard`,
  `systemd-networkd` config, `weston` + `xorg-xwayland`.
* Pre-baked guest agent libs/binaries and systemd units from the app's
  `cidata.iso`; user `droid` (uid 1000, gid `users`, wheel/video, NOPASSWD sudo).
* Host-integration fixes for Android 17: `/usr/sbin/tcpstates-libbpf` (the
  `guest/tcpstates-libbpf` replacement script — port discovery), and
  `/usr/libexec/openssh/sftp-server` + `/usr/lib/openssh/sftp-server` symlinks
  to `/usr/lib/ssh/sftp-server` (app SFTP file access). See "Host integration"
  below.
* GUI support: the stock image's `/usr/local/bin/sommelier` Wayland proxy
  (copied from the stock Debian rootfs), `sommelier.service` enabled for the
  user, plus `vulkan-swrast`, `vulkan-virtio`, `vulkan-gfxstream`, `vulkan-tools`
  and `mesa-utils` from the Arch repos (lavapipe/zink path used by
  `enable_display`).
* `/etc/fstab`: `/dev/vda1 / ext4 rw,relatime 0 1`.
* 212 GB ext4 after online `resize2fs` (the app ftruncates `root_part` to the
  stock 215 GB on launch).
* Locale `en_GB.UTF-8`, timezone `Europe/London`, DHCP on `enp0s14`.

Note: the kernel is still the stock app kernel (`vmlinuz`/`initrd.img` from the
Terminal app payload) — this is a CachyOS **userspace**, not a CachyOS kernel.

---

## Install from the GitHub release (KernelSU module zip)

1. Download `cachyos-terminal-v1.1.zip` from the
   [Releases page](https://github.com/ethan5252/cachyos-terminal/releases)
   (~772 MB — it bundles the CachyOS payload).
2. In **KernelSU Manager → Modules → Install from storage**, pick the zip, then
   reboot.
3. Open the Linux Terminal app. On boot `service.sh` decompressed the bundled
   `root_part.img.gz` (8 GB ext4 image, ~77 s), backed up stock Debian as
   `root_part.dist-backup`, installed the ttyd `vm_config.json` and marked the
   payload. The app truncates the image to 215 GB at launch and the guest's
   `/etc/fstab` (`x-systemd.growfs`) grows it to 212 GB on boot.
4. Log in as `droid` / `droid` only for the serial console; the ttyd terminal
   opens straight into `droid`'s shell.

The release module uses `payload/root_part.img.gz` (compressed 8 GB image).
The working tree's `scripts/install-module.sh` builds an alternative sparse
`payload/root_part.img` snapshot from the connected device; `service.sh`
supports both.

### Magisk compatibility

The release zip is a standard Magisk/KernelSU module (v1.2 adds
`META-INF/com/google/android/update-binary` + `updater-script`):

* **KernelSU** ignores `META-INF` and uses its built-in installer.
* **Magisk** (v20.4+) uses the standard `update-binary` (`install_module`),
  extracts the module to `/data/adb/modules/cachyos-terminal`, runs
  `customize.sh`, and executes `service.sh` at late_start service as root.
  `uninstall.sh` is honored the same way.
* The module scripts contain no KernelSU-only APIs; the gzip decompressor
  fallback checks `/system/bin/gzip`, then `/data/adb/magisk/busybox`, then
  `/data/adb/ksu/bin/busybox`.
* Caveat: the module has only been exercised on KernelSU on this ROM; Magisk
  compatibility follows from the standard module format and has not been
  hardware-tested here. On an enforcing-SELinux device the `chcon` call in
  `service.sh` also needs to be permitted for Magisk's root domain.

## Quick start (manual install)

Prereqs: rooted adb (KernelSU) on the device, and a CachyOS rootfs image
(`arch-root_part`, ext4, label `ROOT`, built as described in
[docs/how-it-works.md](docs/how-it-works.md)).

```sh
# 1. push payload files & scripts to the device
adb push arch-root_part /data/local/tmp/
adb push vm_config.json install-arch.sh /data/local/tmp/

# 2. install from adb (NOT from inside the VM)
adb shell sh /data/local/tmp/install-arch.sh

# 3. in the Terminal app (or via the ttyd bridge), grow the fs once:
#    sudo resize2fs /dev/vda1
```

`install-arch.sh` force-stops the Terminal app, moves the existing `root_part` to
`root_part.dist-backup`, moves the CachyOS image in, sets owner
`u10_a205:u10_a205` / mode `0600`, copies `vm_config.json`, keeps
`cidata.iso`/`completed`/`build_id`, and restarts the app.

Rollback to stock Debian:

```sh
adb shell sh /data/local/tmp/rollback-arch.sh
```

---

## KernelSU module

`module/` is a KernelSU module (id `cachyos-terminal`) that protects the install:

* `module.prop` — module metadata.
* `service.sh` — runs at boot. Waits for user 10's app data dir. If
  `.cachyos_payload` exists, `root_part` exists, and `vm_config.json` asks for
  ttyd mode, it exits silently. Otherwise it force-stops the Terminal app,
  preserves any non-CachyOS `root_part` as `root_part.dist-backup`, restores
  `payload/root_part.img` (sparse snapshot, ~3 GB physical / 212 GB apparent;
  takes ~10 s), restores `payload/vm_config.json`, fixes owner/mode using the
  uid of `cidata.iso`, and creates the marker. Logs to
  `/data/adb/cachyos-terminal.log` only when it acts.
* `bin/sparsecopy.c` — small static helper using `SEEK_DATA`/`SEEK_HOLE` for
  hole-preserving copies (toybox `dd conv=sparse` is rejected on this build).
  Compiled binary is not committed; `scripts/install-module.sh` builds it.
* `payload/vm_config.json` — the ttyd-mode VM config (committed).
* `payload/root_part.img` — **not committed** (multi-GB snapshot). Generated on
  the device from the installed `root_part` by `scripts/install-module.sh`.
* `uninstall.sh` — when the module is removed via KernelSU, puts
  `root_part.dist-backup` (stock Debian) back.

### Install

Connect adb and run:

```sh
scripts/install-module.sh
```

This pushes the module files to `/data/adb/modules/cachyos-terminal/`, builds &
pushes `sparsecopy`, snapshots the current `root_part` into
`payload/root_part.img`, writes `payload/vm_config.json`, and marks the payload
installed.

### Test

```sh
# idempotent path: prints nothing, changes nothing
adb shell sh /data/adb/modules/cachyos-terminal/service.sh

# restore path: move the marker away to simulate a stock reinstall
adb shell 'P=/data/user/10/com.android.virtualization.terminal/files/linux; \
  mv $P/.cachyos_payload /data/local/tmp/marker.bak; \
  sh /data/adb/modules/cachyos-terminal/service.sh; cat /data/adb/cachyos-terminal.log'
```

Verified restore takes ~10 s and produces an e2fsck-clean image that boots with
all guest changes (timezone, locale, network, weston, 212 GB fs) intact.

> Note: the snapshot is a point-in-time copy. If you later install packages
> inside the guest, an app update restore returns to the snapshot state; re-run
> `scripts/install-module.sh` (or refresh `payload/root_part.img`) to update it.

---

## Host integration (port forwarding, files, clipboard)

Android 17's `virtmgr` only starts the host vsock RPC service that
`linux_vm_manager` connects to when the VM config name is `debian` or
`microdroid`:

```rust
VirtualMachineConfig::RawConfig(config) =>
    config.name == "microdroid" || config.name == "debian"
```

A payload with `"name": "arch"` therefore leaves the agent dead with
`Failed to set up vsock client with CID 2 and port <guest CID> DEAD_OBJECT`,
disabling port forwarding, SFTP file access, clipboard sync, URL forwarding and
storage-balloon reclamation. Keep `"name": "debian"` in `vm_config.json` (the
guest is still CachyOS; `name` also becomes `hostname=debian`).

With the agent running, two things the stock Debian image ships are still needed
on CachyOS:

* **Port discovery** — `linux_vm_manager` spawns
  `/usr/bin/stdbuf -oL /usr/sbin/tcpstates-libbpf`. Install
  `guest/tcpstates-libbpf` at `/usr/sbin/tcpstates-libbpf` (mode 0755). It polls
  `/proc/net/tcp{,6}` and emits the `COMM LPORT RPORT NEWSTATE` /
  `LISTEN|CLOSE` lines that `forwarder_guest_launcher` parses. Without it the
  host port-forwarding list looks populated (old entries in
  `PORTS.xml`) but never binds `127.0.0.1:<port>`.
* **SFTP file access** — run `pacman -S openssh wl-clipboard` and symlink
  `/usr/lib/ssh/sftp-server` to both `/usr/libexec/openssh/sftp-server` and
  `/usr/lib/openssh/sftp-server`. `wl-copy` (wl-clipboard) enables agent
  clipboard sync.

Port forwarding is vsock-based (`127.0.0.1:<port>` on Android → app forwarder
→ vsock → guest `socat` → guest `127.0.0.1:<port>`); the guest NIC name/NAT does
not matter.

### GUI apps

The stock image displays each Wayland client as its own Android window
(`.WaylandActivity`) through `/usr/local/bin/sommelier` on
`$XDG_RUNTIME_DIR/wayland-proxy-0`. On CachyOS:

* copy `/usr/local/bin/sommelier` (3.7 MB, AOSP Rust Wayland proxy) from the
  stock Debian rootfs (`root_part.dist-backup`) — it depends only on libc, libm,
  libgcc_s, libdrm, libgbm and libexpat, available from Arch `mesa`/`libdrm`;
* `pacman -S vulkan-swrast vulkan-virtio vulkan-gfxstream vulkan-tools mesa-utils`
  — `vulkan-swrast` provides `/usr/share/vulkan/icd.d/lvp_icd.json`, required by
  `/usr/local/bin/enable_display` (`MESA_LOADER_DRIVER_OVERRIDE=zink`,
  `VK_ICD_FILENAMES=.../lvp_icd.json`); without it zink/EGL fails;
* `systemctl --global enable sommelier.service` (unit comes from `cidata.iso`
  and is conditioned on `wayland_bridge` in the kernel cmdline).

Keep the Terminal app visible/foreground when launching GUI apps: Android blocks
background starts of `.WaylandActivity` (`BAL_BLOCK`) when the app has no visible
activity. Verify inside the guest with
`WAYLAND_DISPLAY=wayland-proxy-0 XDG_RUNTIME_DIR=/run/user/1000 weston-terminal`.

---

## Known limitations

* The app injects `hostname=debian` (from the VM config `name`) into the guest
  kernel cmdline, so the hostname stays `debian` regardless of `/etc/hostname`.
  Keep `"name": "debian"` — renaming it to `arch`/`cachyos` breaks host
  integration (see above).
* The app's own custom-image route (`/sdcard/linux/images.tar.gz`) is gated on
  `Build.isDebuggable()` and is closed on this `user` build — payload swap is the
  supported path here.
* Patching the Terminal app inside `com.android.virt` APEX is not possible
  (signed APEX, read-only `/system`); this repo never modifies the app.
* Device-specific: paths assume the Terminal app runs as user 10 (this ROM sets
  `ro.fw.mu.headless_system_user=true`), uid `u10_a205`.

---

## Repository layout

```
.
├── README.md
├── docs/
│   └── how-it-works.md      # deeper technical notes, payload build & guest contract
├── module/
│   ├── module.prop
│   ├── customize.sh
│   ├── service.sh
│   ├── uninstall.sh
│   ├── bin/sparsecopy.c
│   └── payload/vm_config.json
├── guest/                   # guest-side fixes
│   ├── tcpstates-libbpf     # port-discovery helper -> /usr/sbin/tcpstates-libbpf
│   ├── ttyd-login-shell
│   └── ttyd_uds.service
└── scripts/
    ├── install-module.sh    # build/push module + snapshot device root_part
    ├── install-payload.sh   # manual payload swap into Terminal app
    └── rollback-payload.sh  # restore stock Debian root_part
```

## Acknowledgements

* Guest contract files and the `linux_vm_manager` agent come from the stock
  Android Terminal app's `cidata.iso` inside `com.android.virt`; the closest open
  reference sources are AOSP `packages/modules/Virtualization` (`android/TerminalApp`
  and `vmconfig`).
* [ttyd](https://github.com/tsl0922/ttyd), [socat](https://github.com/3ndG4me/socat),
  and the Arch Linux / CachyOS projects.
