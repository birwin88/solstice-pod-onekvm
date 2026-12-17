# Solstice Pod Gen3 (`SP8096`) → PoE+ IP-KVM with One-KVM

Turn a retired **Mersive Solstice Pod Gen3** (`SP8096` / Inforce `MER-6641`, Qualcomm Snapdragon 820 `APQ8096`, 4 GB RAM, 16 GB eMMC, PoE+ Gigabit Ethernet, front **HDMI-IN**, front **USB-C OTG**) into a self-contained **PoE+ 1080p IP-KVM** running **[One-KVM](https://github.com/mofeng-git/One-KVM)** on Mainline Linux `6.12.22`.

> [!WARNING]
> **Experimental Work in Progress — Stability & Brick Risk:**
> - **USB-C 5V VBUS backfeed risk (hub/port safety):** When powered by PoE+, the `SP8096` front USB-C port can backfeed/source 5V VBUS (especially during boot, bootloader, or a lockup), which can trip overcurrent protection on or damage USB hubs and prevent clean PoE power cycles. **Strongly recommended:** use an inline **USB data-only / power-blocker adapter** on the KVM USB-C cable, and do not plug a PoE-powered Pod into an unisolated USB hub.
> - **Not yet production-stable:** Sustained high-FPS Venus hardware H.264 encoding and the experimental `1.25 GHz` Kryo OPP clocks (without CPR3 voltage scaling) can cause hard lockups, crashes, or unexpected reboots. Expect rough edges and active churn.
> - **Risk of bricking your device:** Flashing custom `boot` images or modifying partitions on an `SP8096` can leave the Pod unbootable if anything goes wrong. Use strictly at your own risk.
> - **Mandatory precautions:** Always take a full factory partition backup with `Pod-Patcher` before flashing anything, never overwrite critical partitions (`persist`, `modem`, `bluetooth`, `aboot`, `abootbak`), and always RAM-test custom kernels first with `fastboot boot` before flashing `boot`.

> **Redistributability & Blobs Notice:** This repository contains **only** original configuration files, helper scripts, documentation, and small source patches. It contains **zero** proprietary Qualcomm/Mersive firmware blobs, partition dumps, signing keys, or prebuilt OS images.

---

## Live Demo (1080p60 WebRTC H.264)

*Live capture over PoE+ Gigabit Ethernet using Qualcomm Venus hardware H.264 (`1920×1080 @ 60 fps`):*

https://github.com/user-attachments/assets/5bfc1fb1-a964-4bec-8343-8ba3ac08a19b

---

## Features & Verified Status

| Capability | Status | Notes |
| --- | --- | --- |
| **Power & Network** | Verified | Single PoE+ Gigabit Ethernet cable (`AR8151`) |
| **Front HDMI-IN (`TC358840` → `qcom-camss`)** | Verified | `1920×1080p60` UYVY capture with automatic EDID loading (`SP8096` 1080p60 EDID) |
| **Hotplug & Resolution Auto-Config** | Verified | `solstice-kvm-hdmi.service` + signal-gated `ustreamer-wrapper.sh` prevent `qcom-camss`/CCI I²C lockups on cable unplug/replug and auto-heal CCI if needed |
| **Front USB-C OTG (`7600000.usb`)** | Verified | High-Speed USB 2.0 (`bcdUSB=0x0200` via `snps,usb2-gadget-lpm-disable;`) Keyboard (`hid.usb0`) + Absolute Mouse (`hid.usb1`) + Virtual ISO Mass Storage (`mass_storage.usb0`) with `link_state=On` and `~1 ms` HID latency |
| **Video Streaming (Direct H.264 / WebRTC / MJPEG)** | Verified | Patched `mofeng-git/ustreamer` using direct V4L2 M2M Qualcomm **Venus** hardware H.264 (`/dev/video6`) + ARM64 NEON `UYVY→NV12` (`59–60 FPS` live @ `1080p`, `12000 kbps`, `GOP 60`, `~60 °C` with dynamic `performance`/`schedutil` governor switching), with automatic NEON `libx264` fallback |
| **Low-Latency Mouse/Keyboard** | Verified | `tune-priorities.sh` dedicates CPU core 0 (`nice -10`) + `dwc3` USB IRQ to `kvmd/main`, `kvmd/hid-mouse`, and `kvmd/hid-keyboard` while fencing video encoding to cores 1–3 (`nice 5`/`10`), paired with `MouseMoveEvent` coalescing and `snps,usb2-gadget-lpm-disable;` |
| **1.25 GHz Kryo CPU OPP + 75 °C Thermal Guard** | Verified | Uses `Solstice-Pod-Linux`'s `experimental/cpu-opp-thermal/build-cpu-trial-dtb.py` (`1,228.8 / 1,248.0 MHz`) with `cpu0`–`cpu3` passive thermal trip tuned to `75 °C` (`75000`) so encoder cores don't prematurely throttle |

---

## Repository Contents

| Path | License | Purpose |
| --- | --- | --- |
| `Dockerfile` | MIT | Multi-stage image build: cross-compiles patched `ustreamer-venus` + patches `silentwind0/kvmd:latest` (`kvmd-mouse-coalesce.patch`) |
| `.github/workflows/build-release.yml` | MIT | GitHub Actions workflow publishing `ghcr.io/birwin88/solstice-pod-onekvm:latest` (`linux/arm64`) plus tagged Pre-releases (`ustreamer-venus`, signed KVM `boot` images, `modules-6.12.22-kvm.tar.gz`, `.config`, and `SHA256SUMS.txt`) |
| `scripts/install-on-pod.sh` | MIT | Idempotent one-command Pod installer (driver-aware pre-flight checks, packages, auto-EDID install, `/srv/data` storage, deterministic `AR8151` MAC `.link`, systemd service, `override.yaml`, Docker Compose) |
| `scripts/build-kernel.sh` | MIT | Reproducible Linux `6.12.22` KVM kernel + blob-free BusyBox initramfs builder (outputs signed `729 MHz` & `1.25 GHz / 75 °C` boot images, stripped modules, `.config`, `SHA256SUMS.txt`) |
| `scripts/pack-sp8096-boot.py` | MIT | Packs and signs SP8096 Android v0 boot images with VerifiedBoot v1 (using public AOSP `verity` keys) |
| `scripts/hdmi-watch.sh` | MIT | Systemd daemon that manages `TC358840` EDID (re-asserting HPD on cold-plug when `+5V` is present with `Hotplug enabled: no`), disables `qcom-venus` runtime-PM autosuspend (`power/control=on`), switches CPU governors dynamically (`performance` while HDMI is active, `schedutil` when asleep/idle), debounces HDMI lock (1.5s) only while `ustreamer` is idle, reconfigures `qcom-camss`, and auto-recovers `i2c-qcom-cci` |
| `scripts/ustreamer-wrapper.sh` | MIT | Signal-gated wrapper inside `One-KVM` that waits quietly until HDMI locks (preventing `VIDIOC_STREAMON` loops on unplug), drops `--persistent`, passes `--exit-on-device-error` for cool idle on HDMI sleep, forwards `SIGUSR2` (`--notify-parent`) to `kvmd`, waits cleanly on `SIGTERM` so live bitrate/GOP sliders never orphan `ustreamer-venus`, and launches capture at the exact locked resolution |
| `scripts/tune-priorities.sh` | MIT | Pins USB HID processes (`kvmd/main`, `kvmd/hid-mouse`, `kvmd/hid-keyboard`) and `dwc3` IRQ to CPU core 0 (`nice -10`), and pins video processes (`ustreamer-venus`, `kvmd-media`) to cores 1–3 (`nice 10`/`5`) |
| `scripts/build-ustreamer.sh` | MIT | Optional local Docker cross-compile script for ARM64 Debian 12 `ustreamer` (if building outside CI) |
| `systemd/solstice-kvm-hdmi.service` | MIT | Systemd unit for `hdmi-watch.sh` |
| `configs/docker-compose.yml` | MIT | `One-KVM` (`ghcr.io/birwin88/solstice-pod-onekvm:latest`) Docker Compose configuration |
| `configs/override.yaml` | MIT | `One-KVM` configuration tuned for SP8096's 6-endpoint USB OTG controller and `FFMPEG-VIDEO` `--h264-hwenc=v4l2m2m` (`45 FPS` target, `12000 kbps` default bitrate, `GOP 60`, `--workers=3`) |
| `patches/ustreamer-uyvy-v4l2m2m.patch` | GPL-3.0-or-later | Adds direct V4L2 M2M Qualcomm Venus H.264 encoding (`NV12` 32-row aligned, `S_SELECTION` crop, inline SPS/PPS + `FORCE_KEY_FRAME`, lazy-open `/dev/video6`, strict LIFO teardown before `qcom-camss` close), ARM64 NEON `UYVY→NV12` / `YUYV→NV12` conversion, and `sched_getaffinity()` `libx264` fallback to `mofeng-git/ustreamer` |
| `patches/kvmd-mouse-coalesce.patch` | GPL-3.0-or-later | Coalesces consecutive `MouseMoveEvent` items in `kvmd/plugins/hid/otg/device.py` so high-polling-rate mice cannot queue-bloat `/dev/hidg1` |
| `patches/kernel-venus-h264-3xx-guard.patch` | GPL-2.0-only | Linux 6.12 `venc.c` patch guarding `HFI_PROPERTY_PARAM_VENC_H264_TRANSFORM_8X8` away from `HFI_VERSION_3XX` (`MSM8996`) and enabling `idr_period = 1` for periodic IDR+SPS/PPS frames |
| `patches/dts-usb2-gadget-lpm-disable.patch` | GPL-2.0-only | Adds `snps,usb2-gadget-lpm-disable;` on `usb2_dwc3` (`7600000.usb`) so USB 2.01 LPM `link_state=Sleep` stalls never drop/repeat HID keystrokes |
| `patches/tc358840-rfc-v2.patch` | GPL-2.0-only | Verbatim upstream 2016 `TC358840` RFC v2 driver by Armin Weiss & Hans Verkuil ([LWN 706370](https://lwn.net/Articles/706370/)), ported to Linux `6.12` by `Solstice-Pod-Linux` during `build-kernel.sh` |

---

## Key SP8096 Hardware Adaptations

1. **6-Endpoint USB OTG Limit (`7600000.usb`):**
   The APQ8096 front USB-C OTG controller only exposes 6 hardware endpoints. Default `One-KVM` attempts to bind 4 USB gadget functions (`hid.usb0` keyboard, `hid.usb1` absolute mouse, `hid.usb2` relative mouse, `mass_storage.usb0`), which fails with `Device or resource busy` (`-524`). Disabling `mouse_alt` (`otg.devices.hid.mouse_alt.start: false`) in `configs/override.yaml` lets Keyboard + Absolute Mouse + Virtual ISO Mass Storage bind cleanly.
2. **Preventing `qcom-camss` / `i2c-qcom-cci` Lockups on Unplug:**
   If `ustreamer` calls `VIDIOC_STREAMON` repeatedly (`--persistent`) when no HDMI signal is locked, `tc358840` returns `-EIO` and `qcom-camss` can wedge the Qualcomm CCI I²C bus (`CCI reset timeout`, `Chip ID: 0x00`). Our `ustreamer-wrapper.sh` + `hdmi-watch.sh` pair keeps `ustreamer` completely off `/dev/video0` until `TC358840` locks a valid signal, stays off I²C while streaming, and automatically reloads `qcom_camss`/`tc358840`/`i2c_qcom_cci` if CCI ever wedges.
3. **Storage Layout (16 GB eMMC):**
   The `system` rootfs partition is ~2.5 GiB, which is too small for Docker images + ISOs. Format the unused ~7 GiB `userdata` partition (`/dev/disk/by-partlabel/userdata`) as `ext4`, mount it at `/srv/data`, and symlink `/var/lib/docker`, `/var/lib/containerd`, and `/opt/solstice-kvm/isos` onto `/srv/data/`.
4. **High-Polling-Rate Gaming Mice (500–1000 Hz):**
   High-polling mice (e.g. Glorious Model O at 1000 Hz) can flood One-KVM's WebSocket → `/dev/hidg1` FIFO queue. Combining `scripts/tune-priorities.sh` (dedicated core 0 at `nice -10` + `dwc3` IRQ pinning) with `patches/kvmd-mouse-coalesce.patch` (draining stale `MouseMoveEvent`s to the newest cursor position before writing to `/dev/hidg1`) and One-KVM's **System → Mouse → Mouse rate** slider gives smooth, lag-free tracking.
5. **Disabling USB 2.01 LPM on `7600000.usb` (`dwc3`):**
   Without `snps,usb2-gadget-lpm-disable;`, mainline `dwc3` enables USB 2.01 LPM (`bcdUSB=0x0201`), causing `7600000.usb` to drop into `link_state=Sleep` after milliseconds of idle and stall HID writes for up to ~1 second (dropping keystrokes and causing stuck repeats). Applying `patches/dts-usb2-gadget-lpm-disable.patch` forces `bcdUSB=0x0200` with `link_state=On` and consistent `~1 ms` keyboard/mouse latency.
6. **Preventing `qcom-venus` Runtime PM Teardown Lockups (`c00000.video-codec*`):**
   On `APQ8096`, Venus defaults to `power/control = auto` with `autosuspend_delay_ms = 2000`. If `ustreamer-venus` sits idle for >2s (e.g., 0 viewers or HDMI sleep), Venus autosuspends and calling `VIDIOC_STREAMOFF(OUTPUT)` on `/dev/video6` during teardown hard-locks the SoC. Combining `disable_venus_autosuspend` (`power/control=on` in `scripts/hdmi-watch.sh`), lazy `/dev/video6` opening on first encoded frame, strict LIFO teardown (`qcom-venus` before `qcom-camss`), and `--exit-on-device-error` keeps sleep/wake cycles crash-free and cool (`~54 °C` idle).
7. **Dynamic CPU Governor & Live Bitrate/GOP Sliders:**
   Because Venus encodes off-CPU (`poll()` waits), Linux `schedutil` downclocks Kryo cores as low as `~403 MHz` mid-stream, causing `26–60 FPS` sawtooth dips. `scripts/hdmi-watch.sh` automatically switches `cpu0`/`cpu2` to `performance` while HDMI is locked (flat `59–60 FPS` @ `~60 °C`) and back to `schedutil` on sleep/unplug (`~48–55 °C` idle). Meanwhile, `scripts/ustreamer-wrapper.sh` traps and forwards `SIGUSR2` (`--notify-parent`) to `kvmd/main` and waits for clean LIFO `SIGTERM` teardown without clearing `.hdmi-ready`, preventing orphaned `ustreamer-venus` processes when adjusting bitrate/GOP sliders in the UI.

---

## Setup Guide

### 1. Back Up Stock Partitions (Mandatory!)
Before flashing anything, back up your Pod's unique factory partitions (`boot`, `recovery`, `persist`, `modem`, `bluetooth`, `aboot`, `abootbak`) using **[Pod-Patcher](https://github.com/NotADevIAmaMeatPopsicle/Pod-Patcher)**. **Never** overwrite `persist`, `modem`, or `bluetooth`.

### 2. Flash Mainline Linux `6.12.22` KVM Kernel + Debian 12 Rootfs
First, flash the baseline **[Solstice-Pod-Linux](https://github.com/NotADevIAmaMeatPopsicle/Solstice-Pod-Linux)** Debian 12 rootfs (`pod-linux612-server-rootfs.simg`) via **[Pod-Patcher](https://github.com/NotADevIAmaMeatPopsicle/Pod-Patcher)** (or `fastboot flash system`), then replace `boot` with the KVM-enabled kernel (which enables `qcom-camss` + `TC358840`, replaces `g_serial` with USB ConfigFS `F_HID` + `MASS_STORAGE` + `ACM` + `nolpm`, and adds the `qcom-venus` `HFI_VERSION_3XX` guard):

- **Option A (Recommended — Prebuilt KVM Boot Image from GitHub Releases):**
  1. Download either **`pod-linux612-kvm-729mhz-boot-signed.img`** (universal safe baseline, verified across all SP8096 silicon bins) or **`pod-linux612-kvm-1250mhz-75c-boot-signed.img`** (optional `1.25 GHz` + `75 °C` boost for 60 FPS WebRTC — silicon-dependent at fixed `980 mV`, so test via `fastboot boot` first!) from **[GitHub Releases](https://github.com/birwin88/solstice-pod-onekvm/releases)**.
  2. Enter `fastboot` on the Pod (`S3`/`VOL-` while powering on) and **always RAM-test via `fastboot boot` first** (the built-in blob-free BusyBox initramfs automatically syncs matching `/lib/modules/6.12.22` onto `system` on first boot):
     ```bash
     fastboot boot pod-linux612-kvm-729mhz-boot-signed.img
     ```
  3. Once verified over SSH, reboot back to fastboot and flash permanently:
     ```bash
     fastboot flash boot pod-linux612-kvm-729mhz-boot-signed.img
     fastboot reboot
     ```
- **Option B (Build Kernel Locally from Source):**
  On an `x86_64` Debian/Ubuntu host (`gcc-aarch64-linux-gnu`, `device-tree-compiler`, `fdtput`, `python3-cryptography`, `cpio`, `xz-utils`), run:
  ```bash
  ./scripts/build-kernel.sh --out dist/kernel
  ```
  This automatically pulls Linux `6.12.22`, applies all `Solstice-Pod-Linux` + `solstice-pod-onekvm` patches, builds stripped `/lib/modules/6.12.22` + blob-free BusyBox initramfs, and outputs signed `1250mhz-75c` & `729mhz` boot images plus `kernel-6.12.22-kvm.config` and `SHA256SUMS.txt`. (`install-on-pod.sh` also installs `/usr/local/share/sp8096-audio-test-edid.bin` and disables `sp8096-cpufreq-cap.service` automatically in Step 3.)

### 3. One-Command Pod Install (`scripts/install-on-pod.sh`)
On the Pod (via SSH), clone this repo and run the idempotent installer:
```bash
sudo apt-get update && sudo apt-get install -y git
git clone https://github.com/birwin88/solstice-pod-onekvm.git
cd solstice-pod-onekvm
sudo ./scripts/install-on-pod.sh
```
This automatically runs driver-aware pre-flight kernel/device checks (`qcom-camss`/`tc358840`, `qcom-venus-encoder`, `7600000.usb` gadget/`configfs`, and EDID), installs host packages (`v4l-utils`, `i2c-tools`, Docker Engine + Compose if not already installed), automatically installs the 1080p60 EDID at `/usr/local/share/sp8096-audio-test-edid.bin`, formats/mounts `userdata` → `/srv/data` (if unformatted), migrates Docker/containerd storage, disables `sp8096-cpufreq-cap.service`, installs `hdmi-watch.sh` + `tune-priorities.sh` + `solstice-kvm-hdmi.service`, pins the Pod's factory `AR8151` Ethernet MAC from `/persist/eth.txt` (mounted read-only, falling back to a deterministic SoC-serial MAC; pass `--force-mac` to refresh or `--skip-mac` to skip) in `/etc/systemd/network/10-sp8096-eth-mac.link`, and pulls & starts the prebuilt **`ghcr.io/birwin88/solstice-pod-onekvm:latest`** image (with `ustreamer-venus` and `kvmd-mouse-coalesce.patch` baked in).

> **Releases & Pinned Tags:** Prebuilt `ustreamer-venus` binaries (`+ SHA256SUMS.txt`) are attached to **[GitHub Releases](https://github.com/birwin88/solstice-pod-onekvm/releases)** using `YYYYMMDD-HHMM` (CST) tags, and each release publishes a matching GHCR tag (e.g., `ghcr.io/birwin88/solstice-pod-onekvm:20261217-0942`) if you prefer pinning a specific build instead of `:latest`.

*(Re-run with `sudo ./scripts/install-on-pod.sh --force-config` if you want to overwrite an existing `/opt/solstice-kvm/override.yaml`.)*

### 4. *(Optional)* Manual Local Cross-Compile
If you prefer building `ustreamer-venus` locally on an `x86_64` Linux host instead of using the prebuilt GHCR image:
```bash
./scripts/build-ustreamer.sh
```
This clones `mofeng-git/ustreamer`, applies `patches/ustreamer-uyvy-v4l2m2m.patch`, and outputs `./ustreamer-venus` (`docker build -t solstice-pod-onekvm .` also builds the full derived image locally).

### 5. Connect & Secure
1. Plug the target PC's HDMI output into the Pod's **front `HDMI-IN`** port (use a quality HDMI cable with intact DDC pins). Connect the Pod's **front USB-C** port to a **USB-A port** on the target PC using a **USB-C → USB-A cable with an inline USB-A Power Blocker (Data Only)** — avoid direct `USB-C ↔ USB-C` connections into laptops or unisolated hubs to prevent 5V VBUS backfeed conflicts.
2. Open **`https://<pod-ip>:4430`** (default One-KVM login: `admin` / `admin`), switch **System → Video** to **`WebRTC H.264`** (recommended for smoothest 60 FPS frame pacing, or **`Direct H.264`**), tune the live H.264 bitrate (`12000 kbps` default, up to `20000`) and GOP (`60`) sliders if desired, and set **System → Mouse → Mouse rate** to `25–50 ms` if using a high-polling mouse.
3. **Change the default SSH (`pod`) and One-KVM (`admin`) passwords immediately.**

---

## Known Hardware Caveats

- **Qualcomm Venus Hardware H.264 (`qcom-venus` `/dev/video6`):**
  Mainline Linux `6.12.22` requires `patches/kernel-venus-h264-3xx-guard.patch` (`HFI_VERSION_3XX` guard + `idr_period = 1`), and FFmpeg's `h264_v4l2m2m` wrapper defaults to `HEADER_MODE=SEPARATE` and crashes on Venus's `1088` macroblock-aligned height. `patches/ustreamer-uyvy-v4l2m2m.patch` bypasses FFmpeg's `v4l2_m2m` wrapper with a direct V4L2 M2M path + ARM64 NEON `UYVY→NV12` (`59–60 FPS` live @ `1080p`, `12000 kbps`, `~60 °C`). If your kernel lacks `kernel-venus-h264-3xx-guard.patch`, `ustreamer` automatically falls back to ARMv8 NEON `libx264` (or set `--h264-hwenc=disabled` in `configs/override.yaml`).
- **No HDCP:** `TC358840` captures unencrypted HDMI sources only (PCs, servers, BIOS/UEFI, consoles with HDCP off).

---

## Credits & Upstream Attribution

This project stands on the shoulders of awesome open-source reverse-engineering and IP-KVM work:

- **[NotADevIAmaMeatPopsicle](https://github.com/NotADevIAmaMeatPopsicle)** — **[Solstice-Pod-Linux](https://github.com/NotADevIAmaMeatPopsicle/Solstice-Pod-Linux)**, **[Solstice-Pod-Android](https://github.com/NotADevIAmaMeatPopsicle/Solstice-Pod-Android)**, **[Pod-Patcher](https://github.com/NotADevIAmaMeatPopsicle/Pod-Patcher)**, and **[Solstice-Pod-Hub](https://github.com/NotADevIAmaMeatPopsicle/Solstice-Pod-Hub)**: Mainline Linux `6.12.22` SP8096 DTS/kernel port, `TC358840` + `qcom-camss` capture patches, `sp8096-audio-test-edid` generator, and `cpu-opp-thermal` DTB tooling.
- **[erikb-lab](https://github.com/erikb-lab)** — **[solstice-pod-gen3-androidtv](https://github.com/erikb-lab/solstice-pod-gen3-androidtv)**: SP8096 VerifiedBoot v1 boot image packing/signing (`pack-pod-boot.py`) and layout verification scripts.
- **Armin Weiss & Hans Verkuil** — Upstream GPLv2 `tc358840` RFC v2 V4L2 driver ([LWN 706370](https://lwn.net/Articles/706370/)).
- **[mofeng-git](https://github.com/mofeng-git) / silentwind0** — **[One-KVM](https://github.com/mofeng-git/One-KVM)** and **[mofeng-git/ustreamer](https://github.com/mofeng-git/ustreamer)** (FFmpeg H.264 `ustreamer` fork and Dockerized `kvmd`).
- **Maxim Devaev & the [PiKVM](https://github.com/pikvm) Team** — **[kvmd](https://github.com/pikvm/kvmd)** and **[ustreamer](https://github.com/pikvm/ustreamer)** (GPLv3).
