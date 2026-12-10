# Solstice Pod Gen3 (`SP8096`) → PoE+ IP-KVM with One-KVM

Turn a retired **Mersive Solstice Pod Gen3** (`SP8096` / Inforce `MER-6641`, Qualcomm Snapdragon 820 `APQ8096`, 4 GB RAM, 16 GB eMMC, PoE+ Gigabit Ethernet, front **HDMI-IN**, front **USB-C OTG**) into a self-contained **PoE+ 1080p IP-KVM** running **[One-KVM](https://github.com/mofeng-git/One-KVM)** on Mainline Linux `6.12.22`.

> **Redistributability & Blobs Notice:** This repository contains **only** original configuration files, helper scripts, documentation, and small source patches. It contains **zero** proprietary Qualcomm/Mersive firmware blobs, partition dumps, signing keys, or prebuilt OS images.

---

## Features & Verified Status

| Capability | Status | Notes |
| --- | --- | --- |
| **Power & Network** | Verified | Single PoE+ Gigabit Ethernet cable (`AR8151`) |
| **Front HDMI-IN (`TC358840` → `qcom-camss`)** | Verified | `1920×1080p60` UYVY capture with automatic EDID loading (`SP8096` 1080p60 EDID) |
| **Hotplug & Resolution Auto-Config** | Verified | `solstice-kvm-hdmi.service` + signal-gated `ustreamer-wrapper.sh` prevent `qcom-camss`/CCI I²C lockups on cable unplug/replug and auto-heal CCI if needed |
| **Front USB-C OTG (`7600000.usb`)** | Verified | High-Speed USB 2.0 (`bcdUSB=0x0200` via `snps,usb2-gadget-lpm-disable;`) Keyboard (`hid.usb0`) + Absolute Mouse (`hid.usb1`) + Virtual ISO Mass Storage (`mass_storage.usb0`) with `link_state=On` and `~1 ms` HID latency |
| **Video Streaming (Direct H.264 / WebRTC / MJPEG)** | Verified | Patched `mofeng-git/ustreamer` using direct V4L2 M2M Qualcomm **Venus** hardware H.264 (`/dev/video6`) + ARM64 NEON `UYVY→NV12` (`~57 FPS` live @ `1080p`, `5000 kbps`, ~41% of 1 core, `65–68 °C`), with automatic NEON `libx264` fallback |
| **Low-Latency Mouse/Keyboard** | Verified | `tune-priorities.sh` dedicates CPU core 0 (`nice -10`) + `dwc3` USB IRQ to `kvmd/main`, `kvmd/hid-mouse`, and `kvmd/hid-keyboard` while fencing video encoding to cores 1–3 (`nice 5`/`10`), paired with `MouseMoveEvent` coalescing and `snps,usb2-gadget-lpm-disable;` |
| **1.25 GHz Kryo CPU OPP + 75 °C Thermal Guard** | Verified | Uses `Solstice-Pod-Linux`'s `experimental/cpu-opp-thermal/build-cpu-trial-dtb.py` (`1,228.8 / 1,248.0 MHz`) with `cpu0`–`cpu3` passive thermal trip tuned to `75 °C` (`75000`) so encoder cores don't prematurely throttle |

---

## Repository Contents

| Path | License | Purpose |
| --- | --- | --- |
| `scripts/hdmi-watch.sh` | MIT | Systemd daemon that manages `TC358840` EDID, polls HDMI lock only when `ustreamer` is idle, reconfigures `qcom-camss` on resolution changes, and auto-recovers `i2c-qcom-cci` |
| `scripts/ustreamer-wrapper.sh` | MIT | Signal-gated wrapper inside `One-KVM` that waits quietly until HDMI locks (preventing `VIDIOC_STREAMON` loops on unplug), drops `--persistent`, and launches `ustreamer` at the exact locked resolution |
| `scripts/tune-priorities.sh` | MIT | Pins USB HID processes (`kvmd/main`, `kvmd/hid-mouse`, `kvmd/hid-keyboard`) and `dwc3` IRQ to CPU core 0 (`nice -10`), and pins video processes (`ustreamer-venus`, `kvmd-media`) to cores 1–3 (`nice 10`/`5`) |
| `scripts/build-ustreamer.sh` | MIT | Reproducible Docker cross-compile script for ARM64 Debian 12 `ustreamer` with `UYVY` input support |
| `systemd/solstice-kvm-hdmi.service` | MIT | Systemd unit for `hdmi-watch.sh` |
| `configs/docker-compose.yml` | MIT | `One-KVM` (`silentwind0/kvmd:latest`) Docker Compose configuration |
| `configs/override.yaml` | MIT | `One-KVM` configuration tuned for SP8096's 6-endpoint USB OTG controller and `FFMPEG-VIDEO` `--h264-hwenc=v4l2m2m` (`45 FPS` target, `--workers=3`) |
| `patches/ustreamer-uyvy-v4l2m2m.patch` | GPL-3.0-or-later | Adds direct V4L2 M2M Qualcomm Venus H.264 encoding (`NV12` 32-row aligned, `S_SELECTION` crop, inline SPS/PPS + `FORCE_KEY_FRAME`), ARM64 NEON `UYVY→NV12` / `YUYV→NV12` conversion, and `sched_getaffinity()` `libx264` fallback to `mofeng-git/ustreamer` |
| `patches/kvmd-mouse-coalesce.patch` | GPL-3.0-or-later | Coalesces consecutive `MouseMoveEvent` items in `kvmd/plugins/hid/otg/device.py` so high-polling-rate mice cannot queue-bloat `/dev/hidg1` |
| `patches/kernel-venus-h264-3xx-guard.patch` | GPL-2.0-only | Linux 6.12 `venc.c` patch guarding `HFI_PROPERTY_PARAM_VENC_H264_TRANSFORM_8X8` away from `HFI_VERSION_3XX` (`MSM8996`) and enabling `idr_period = 1` for periodic IDR+SPS/PPS frames |
| `patches/dts-usb2-gadget-lpm-disable.patch` | GPL-2.0-only | Adds `snps,usb2-gadget-lpm-disable;` on `usb2_dwc3` (`7600000.usb`) so USB 2.01 LPM `link_state=Sleep` stalls never drop/repeat HID keystrokes |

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

---

## Setup Guide

### 1. Back Up Stock Partitions (Mandatory!)
Before flashing anything, back up your Pod's unique factory partitions (`boot`, `recovery`, `persist`, `modem`, `bluetooth`, `aboot`, `abootbak`) using **[Pod-Patcher](https://github.com/NotADevIAmaMeatPopsicle/Pod-Patcher)**. **Never** overwrite `persist`, `modem`, or `bluetooth`.

### 2. Build & Flash Mainline Linux `6.12.22` Kernel + Debian 12 Rootfs
Follow **[Solstice-Pod-Linux](https://github.com/NotADevIAmaMeatPopsicle/Solstice-Pod-Linux)** (including `hdmi-capture/`):
- Include **both** `dts/bridge-diagnostic.dtsi` and `hdmi-capture/camss-diagnostic.dtsi` in `apq8096-mersive-sp8096.dts` so `qcom-camss` (`/dev/media0`, `/dev/video0`) and `TC358840` (`/dev/v4l-subdev17`) both enumerate at boot.
- In the kernel `.config`, disable `CONFIG_USB_G_SERIAL` and enable:
  - `CONFIG_USB_CONFIGFS=y`
  - `CONFIG_USB_CONFIGFS_F_HID=y`
  - `CONFIG_USB_CONFIGFS_MASS_STORAGE=y`
  - `CONFIG_USB_CONFIGFS_ACM=y`
- Apply `patches/kernel-venus-h264-3xx-guard.patch` (for `qcom-venus` hardware H.264 on `MSM8996`) and `patches/dts-usb2-gadget-lpm-disable.patch` (for `~1 ms` USB HID without LPM `Sleep` stalls) before building the kernel & DTB.
- Generate the 1080p60 EDID with `Solstice-Pod-Linux/hdmi-id-probe/make-audio-test-edid.py` and place it at `/usr/local/share/sp8096-audio-test-edid.bin` on the Pod.
- *(Optional, recommended)* Apply `Solstice-Pod-Linux/experimental/cpu-opp-thermal/build-cpu-trial-dtb.py` to your built DTB (`1.25 GHz` + passive thermal cooling), optionally raise `/thermal-zones/cpu{0..3}-thermal/trips/trip-point0` `temperature` to `75000` (`75 °C`) with `fdtput`, sign with `pack-pod-boot.py`, and **always RAM-test via `fastboot boot` first** before flashing to `boot`. Then disable `Solstice-Pod-Linux`'s default `729.6 MHz` boot cap service so it doesn't clock the Pod back down after boot:
  ```bash
  sudo systemctl disable --now sp8096-cpufreq-cap.service
  ```

### 3. Prepare Storage & Install Packages on the Pod
```bash
sudo apt-get update && sudo apt-get install -y v4l-utils i2c-tools docker.io docker-compose-v2

# Format unused ~7 GiB userdata partition for Docker + ISO storage
sudo mkfs.ext4 -L POD_DATA /dev/disk/by-partlabel/userdata
sudo mkdir -p /srv/data
echo 'LABEL=POD_DATA /srv/data ext4 defaults,noatime 0 2' | sudo tee -a /etc/fstab
sudo mount -a

sudo systemctl stop docker containerd
sudo mkdir -p /srv/data/docker /srv/data/containerd /srv/data/isos
sudo rm -rf /var/lib/docker /var/lib/containerd
sudo ln -s /srv/data/docker /var/lib/docker
sudo ln -s /srv/data/containerd /var/lib/containerd
sudo mkdir -p /opt/solstice-kvm
sudo ln -s /srv/data/isos /opt/solstice-kvm/isos
sudo systemctl start containerd docker
```

### 4. Cross-Compile Patched `ustreamer` (on your x86_64 Linux host)
```bash
./scripts/build-ustreamer.sh
```
This clones `mofeng-git/ustreamer`, applies `patches/ustreamer-uyvy-v4l2m2m.patch`, and builds the ARM64 binary `./ustreamer-venus`.

### 5. Deploy Scripts, Service, and One-KVM on the Pod
```bash
# Copy scripts, systemd unit, and configs to the Pod
sudo install -m 0755 scripts/hdmi-watch.sh /opt/solstice-kvm/hdmi-watch.sh
sudo install -m 0755 scripts/tune-priorities.sh /opt/solstice-kvm/tune-priorities.sh
sudo install -m 0644 configs/docker-compose.yml /opt/solstice-kvm/docker-compose.yml
sudo install -m 0644 systemd/solstice-kvm-hdmi.service /etc/systemd/system/solstice-kvm-hdmi.service
sudo systemctl daemon-reload
sudo systemctl enable --now solstice-kvm-hdmi

# Start One-KVM once to initialize the kvmd-data volume
cd /opt/solstice-kvm && sudo docker compose up -d
sleep 5 && sudo docker stop kvmd

# Install override.yaml, ustreamer-wrapper.sh, and patched ustreamer-venus into the volume
KVMD_VOL="/srv/data/docker/volumes/solstice-kvm_kvmd-data/_data"
sudo install -m 0644 configs/override.yaml "${KVMD_VOL}/override.yaml"
sudo install -m 0755 scripts/ustreamer-wrapper.sh "${KVMD_VOL}/ustreamer-wrapper.sh"
sudo install -m 0755 ustreamer-venus "${KVMD_VOL}/ustreamer-venus"

sudo docker start kvmd

# Optional: apply mouse move coalescing inside the running kvmd container
sudo docker cp patches/kvmd-mouse-coalesce.patch kvmd:/tmp/
sudo docker exec kvmd patch -d / -p1 -i /tmp/kvmd-mouse-coalesce.patch
sudo docker exec kvmd rm -f /tmp/kvmd-mouse-coalesce.patch
sudo docker restart kvmd
```

### 6. Connect & Secure
1. Plug the target PC's HDMI output into the Pod's **front `HDMI-IN`** port (use a quality HDMI cable with intact DDC pins) and a USB-C data cable from the Pod's **front USB-C** port to the target PC.
2. Open **`https://<pod-ip>:4430`** (default One-KVM login: `admin` / `admin`), switch **System → Video** to **`Direct H.264`**, and set **System → Mouse → Mouse rate** to `25–50 ms` if using a high-polling mouse.
3. **Change the default SSH (`pod`) and One-KVM (`admin`) passwords immediately.**

---

## Known Hardware Caveats

- **Qualcomm Venus Hardware H.264 (`qcom-venus` `/dev/video6`):**
  Mainline Linux `6.12.22` requires `patches/kernel-venus-h264-3xx-guard.patch` (`HFI_VERSION_3XX` guard + `idr_period = 1`), and FFmpeg's `h264_v4l2m2m` wrapper defaults to `HEADER_MODE=SEPARATE` and crashes on Venus's `1088` macroblock-aligned height. `patches/ustreamer-uyvy-v4l2m2m.patch` bypasses FFmpeg's `v4l2_m2m` wrapper with a direct V4L2 M2M path + ARM64 NEON `UYVY→NV12` (`~57 FPS` live @ `1080p`, `~41%` of one core, `65–68 °C`). If your kernel lacks `kernel-venus-h264-3xx-guard.patch`, `ustreamer` automatically falls back to ARMv8 NEON `libx264` (or set `--h264-hwenc=disabled` in `configs/override.yaml`).
- **No HDCP:** `TC358840` captures unencrypted HDMI sources only (PCs, servers, BIOS/UEFI, consoles with HDCP off).

---

## Credits & Upstream Attribution

This project stands on the shoulders of awesome open-source reverse-engineering and IP-KVM work:

- **[NotADevIAmaMeatPopsicle](https://github.com/NotADevIAmaMeatPopsicle)** — **[Solstice-Pod-Linux](https://github.com/NotADevIAmaMeatPopsicle/Solstice-Pod-Linux)**, **[Solstice-Pod-Android](https://github.com/NotADevIAmaMeatPopsicle/Solstice-Pod-Android)**, **[Pod-Patcher](https://github.com/NotADevIAmaMeatPopsicle/Pod-Patcher)**, and **[Solstice-Pod-Hub](https://github.com/NotADevIAmaMeatPopsicle/Solstice-Pod-Hub)**: Mainline Linux `6.12.22` SP8096 DTS/kernel port, `TC358840` + `qcom-camss` capture patches, `sp8096-audio-test-edid` generator, and `cpu-opp-thermal` DTB tooling.
- **[erikb-lab](https://github.com/erikb-lab)** — **[solstice-pod-gen3-androidtv](https://github.com/erikb-lab/solstice-pod-gen3-androidtv)**: SP8096 VerifiedBoot v1 boot image packing/signing (`pack-pod-boot.py`) and layout verification scripts.
- **Armin Weiss & Hans Verkuil** — Upstream GPLv2 `tc358840` RFC v2 V4L2 driver ([LWN 706370](https://lwn.net/Articles/706370/)).
- **[mofeng-git](https://github.com/mofeng-git) / silentwind0** — **[One-KVM](https://github.com/mofeng-git/One-KVM)** and **[mofeng-git/ustreamer](https://github.com/mofeng-git/ustreamer)** (FFmpeg H.264 `ustreamer` fork and Dockerized `kvmd`).
- **Maxim Devaev & the [PiKVM](https://github.com/pikvm) Team** — **[kvmd](https://github.com/pikvm/kvmd)** and **[ustreamer](https://github.com/pikvm/ustreamer)** (GPLv3).
