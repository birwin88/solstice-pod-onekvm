# Agent Guide (`AGENTS.md`) — `solstice-pod-onekvm`

Instructions and deep technical reference for AI coding agents assisting with building, deploying, debugging, or releasing **One-KVM on the Mersive Solstice Pod Gen3 (`SP8096` / Inforce `MER-6641` / `APQ8096`)**.

---

## 1. Repository Map

| Path | Purpose |
| :--- | :--- |
| `Dockerfile` | Multi-stage ARM64 build: cross-compiles `mofeng-git/ustreamer` + `patches/ustreamer-uyvy-v4l2m2m.patch`, applies `patches/kvmd-mouse-coalesce.patch` onto `silentwind0/kvmd:latest`, and patches `/kvmd/init.sh` (replaces `mv /etc/kvmd_backup/* /etc/kvmd/` with a mountpoint-skipping `rm -rf` + `cp -a` loop and guards `sed -i` on bind-mounted `/etc/kvmd/override.yaml`) so fresh `kvmd-data` volumes never crash-loop with `Device or resource busy` |
| `.github/workflows/build-release.yml` | Three-job release pipeline: `build-and-push` (publishes ARM64 `ghcr.io/birwin88/solstice-pod-onekvm` as `latest`, `YYYYMMDD-HHMM`, and `sha-<short>`), `build-kernel` (runs `scripts/build-kernel.sh` on tags or `workflow_dispatch`), and `publish-release` (creates/updates a GitHub Pre-release attaching `ustreamer-venus`, signed `729mhz` & `1250mhz-75c` KVM `boot` images, `modules-6.12.22-kvm.tar.gz`, `kernel-6.12.22-kvm.config`, and unified `SHA256SUMS.txt`) |
| `scripts/install-on-pod.sh` | Idempotent on-Pod installer: runs driver-aware pre-flight checks (`/sys/class/video4linux/video*/name` for `msm_vfe*` and `qcom-venus-encoder` on any `/dev/video*` node, `v4l-subdev*/name` for `tc358840*`, `/sys/class/udc/7600000.usb/function`, `/proc/config.gz`), installs host packages + Docker CE, auto-installs the anonymous 1080p60+LPCM EDID at `/usr/local/share/sp8096-audio-test-edid.bin`, configures `userdata` -> `/srv/data` with `defaults,noatime,nofail,x-systemd.device-timeout=5s 0 0` (healing existing entries too), disables `sp8096-cpufreq-cap.service`, pins the factory `AR8151` MAC from read-only `/dev/disk/by-partlabel/persist` (`/eth.txt`, falling back to deterministic SoC-serial `02:...`; supports `--force-mac` / `--skip-mac`), auto-heals incomplete `kvmd-data` volumes lacking `.init_flag`, and pulls/starts Compose |
| `scripts/build-kernel.sh` | Reproducible mainline Linux `6.12.22` (`LOCALVERSION=""`) KVM kernel + blob-free Alpine `v3.20` BusyBox `initramfs.gz` builder; enables media/V4L2 parent Kconfig options, strips & packs root-owned (`0:0`) `/lib/modules/6.12.22` into initramfs for first-boot auto-sync, and outputs signed `pod-linux612-kvm-729mhz-boot-signed.img` + `pod-linux612-kvm-1250mhz-75c-boot-signed.img`, `modules-6.12.22-kvm.tar.gz`, `kernel-6.12.22-kvm.config`, and `SHA256SUMS.txt` |
| `scripts/pack-sp8096-boot.py` | Packs and signs SP8096 Android `v0` boot images with VerifiedBoot `v1` DER signatures using the public Apache-2.0 AOSP `verity` keypair fetched at build time |
| `scripts/hdmi-watch.sh` | Host `systemd` daemon: loads `TC358840` EDID (re-asserting HPD on cold-plug when `+5V` is present with `Hotplug enabled: no`), scans all `/sys/class/video4linux/video*` matching `qcom-venus*` to disable runtime-PM autosuspend (`power/control=on`), switches CPU governors dynamically (`performance` while HDMI is active, `schedutil` on sleep/idle), debounces HDMI lock (1.5s) while `ustreamer` is idle, reconfigures `qcom-camss`, writes `/run/solstice-kvm/.hdmi-ready`, runs `tune-priorities.sh`, and auto-recovers wedged `i2c-qcom-cci` |
| `scripts/ustreamer-wrapper.sh` | Wrapper inside `kvmd` that waits cleanly for `.hdmi-ready`, drops `--persistent`, passes `--exit-on-device-error`, forwards `SIGUSR2` (`--notify-parent`) to `kvmd`, waits cleanly on `SIGTERM` so live UI sliders never orphan `ustreamer-venus`, pins `ustreamer-venus` to cores `1–3` (`nice -n 10`), and clears `.hdmi-ready` only on unexpected exit |
| `scripts/tune-priorities.sh` | Pins `kvmd/main`, `kvmd/hid-mouse`, `kvmd/hid-keyboard`, and `dwc3` IRQ to CPU 0 (`nice -10`) and fences `kvmd-media` / `ustreamer-venus` to cores `1–3` |
| `scripts/build-ustreamer.sh` | Optional local Docker cross-compile script for ARM64 Debian 12 `ustreamer-venus` outside CI |
| `systemd/solstice-kvm-hdmi.service` | `systemd` unit supervising `scripts/hdmi-watch.sh` |
| `configs/docker-compose.yml` | Compose stack for `ghcr.io/birwin88/solstice-pod-onekvm:latest` (`privileged`, `network_mode: host`, `/run/solstice-kvm`, `/opt/solstice-kvm/override.yaml`, `kvmd-data`) |
| `configs/override.yaml` | SP8096 One-KVM config (`otg.devices.hid.mouse_alt.start: false`, `desired_fps: 45`, `h264_bitrate: 12000`, `h264_gop: 60`, `--h264-hwenc=v4l2m2m`, `--workers=3`, `select_timeout: 0.5`) |
| `patches/ustreamer-uyvy-v4l2m2m.patch` | Direct V4L2 M2M Qualcomm Venus H.264 encoder + ARM64 NEON `UYVY->NV12` / `YUYV->NV12` + affinity-aware `libx264` fallback |
| `patches/kvmd-mouse-coalesce.patch` | Coalesces consecutive `MouseMoveEvent` items in `/kvmd/plugins/hid/otg/device.py` |
| `patches/kernel-venus-h264-3xx-guard.patch` | Guards `HFI_PROPERTY_PARAM_VENC_H264_TRANSFORM_8X8` away from `MSM8996` (`HFI_VERSION_3XX`) and sets `idrp.idr_period = 1` in `venc.c` |
| `patches/dts-usb2-gadget-lpm-disable.patch` | Adds `snps,usb2-gadget-lpm-disable;` on `&usb2_dwc3` (`7600000.usb`) to prevent USB 2.01 LPM `Sleep` HID stalls |
| `patches/tc358840-rfc-v2.patch` | Verbatim upstream `GPL-2.0-only` 2016 `TC358840` RFC v2 driver by Armin Weiss & Hans Verkuil, ported to Linux `6.12` by `Solstice-Pod-Linux` during `build-kernel.sh` |

---

## 2. Hard Safety & Hygiene Rules

1. **Mandatory Factory Backup First:** Never flash kernel/rootfs on a Pod unless full factory partition backups (`boot`, `recovery`, `persist`, `modem`, `bluetooth`, `aboot`, `abootbak`) have already been pulled via `Pod-Patcher`.
2. **Untouchable Partitions:** **Never** format, overwrite, or mount read-write `persist`, `modem`, `bluetooth`, `aboot`, or `abootbak`. Each Pod carries unique calibration/RF/TZ/MAC data there.
3. **Boot Image Verification & RAM-Testing:**
   - Never flash an unsigned or unverified `boot` image (`scripts/pack-sp8096-boot.py` packs Android `v0` + VerifiedBoot `v1` DER signature, and images must be RAM-tested first).
   - Always test a newly built or downloaded kernel/DTB via `fastboot boot <boot-signed.img>` in RAM before flashing `/dev/disk/by-partlabel/boot`.
   - When flashing over SSH (`dd if=... of=/dev/disk/by-partlabel/boot bs=1M conv=fsync`), verify `sha256sum` on the Pod matches the local signed image immediately before `dd`.
4. **No Secrets or Proprietary Blobs in Git:** Never commit Qualcomm/Mersive firmware blobs (`modem`/`venus.mbn`), partition dumps, `verity.pem`, private SSH keys, personal IPs, MAC addresses, or non-default passwords.
5. **Confirm Before Changing Target Network / Live State:** Ask or confirm explicitly before rebooting a Pod, flashing `boot`, or changing user passwords / tailnet / WoL MACs.

---

## 3. SP8096 Hardware Gotchas & Architecture (Do Not Re-Introduce)

- **6-Endpoint USB OTG Limit (`7600000.usb`):** Keep `otg.devices.hid.mouse_alt.start: false` in `configs/override.yaml`. The APQ8096 front USB-C OTG controller only exposes 6 hardware endpoints; enabling a 4th USB gadget function (`hid.usb2` relative mouse alongside `hid.usb0` keyboard, `hid.usb1` absolute mouse, and `mass_storage.usb0`) exceeds the limit and fails gadget binding (`-524` / `Device or resource busy`).
- **USB 2.01 LPM `Sleep` Stalls (`snps,usb2-gadget-lpm-disable;`):** Mainline `dwc3` enables `gadget->lpm_capable` by default, causing Linux `composite.c` to force `bcdUSB=0x0201` (overriding `override.yaml`'s `otg.usb_version`). `usb@7600000` enters `link_state=Sleep` within milliseconds of idle and stalls HID reports for up to `~1000 ms`, dropping keystrokes and causing stuck repeats. Always ensure `patches/dts-usb2-gadget-lpm-disable.patch` (`snps,usb2-gadget-lpm-disable;`) is in the DTB so `bcdUSB=0x0200` and `link_state=On` with consistent `~1 ms` HID latency.
- **Qualcomm Venus H.264 & Runtime-PM Teardown Lockups (`qcom-venus`):**
  - **Dynamic `/dev/video*` Node Allocation:** Depending on async module probe order, `qcom-venus-encoder` can probe on `/dev/video6` **or** `/dev/video7` (since `qcom-camss` occupies `video0..5`). Never hardcode `/dev/video6`: `ustreamer-venus` discovers the encoder dynamically, `install-on-pod.sh` scans `/sys/class/video4linux/video*/name` for `qcom-venus-encoder`, and `hdmi-watch.sh` scans all `qcom-venus*` sysfs nodes.
  - **Kernel & Direct V4L2 M2M Path:** Requires `patches/kernel-venus-h264-3xx-guard.patch` (`HFI_VERSION_3XX` guard for `HFI_PROPERTY_PARAM_VENC_H264_TRANSFORM_8X8` + `idrp.idr_period = 1`). FFmpeg's generic `h264_v4l2m2m` wrapper sets `HEADER_MODE=SEPARATE` (missing inline SPS/PPS) and `SIGSEGV`s on Venus's 32-row-aligned `1088` macroblock height. `patches/ustreamer-uyvy-v4l2m2m.patch` uses a direct V4L2 M2M path (`NV12` 32-row aligned, `S_SELECTION` crop, inline SPS/PPS + `FORCE_KEY_FRAME`, ARM64 NEON `UYVY->NV12`) and falls back automatically to `sched_getaffinity()`-aware NEON `libx264` if Venus is absent.
  - **Runtime-PM Autosuspend Lockup Prevention:** Venus defaults to `power/control = auto` with `autosuspend_delay_ms = 2000`. If `ustreamer-venus` sits idle >2s (e.g., 0 viewers or HDMI sleep), Venus autosuspends and calling `VIDIOC_STREAMOFF(OUTPUT)` during teardown hard-locks the SoC. Prevent this with all four safeguards together: `disable_venus_autosuspend` (`power/control=on` in `hdmi-watch.sh`), lazy Venus device opening on the first encoded frame, strict LIFO teardown (`qcom-venus` before `qcom-camss`), and `--exit-on-device-error` (so HDMI sleep cleanly exits capture and lets the Pod idle cool at `~54 °C`).
- **Dynamic CPU Governor & Live Bitrate/GOP Sliders:** Because Venus encodes off-CPU (`poll()` waits), Linux `schedutil` downclocks Kryo cores as low as `~403 MHz` mid-stream, causing `26–60 FPS` sawtooth dips. `scripts/hdmi-watch.sh` switches `cpu0`/`cpu2` to `performance` while HDMI is locked and back to `schedutil` on sleep/unplug (`~48–55 °C` idle). Meanwhile, `scripts/ustreamer-wrapper.sh` traps and forwards `SIGUSR2` (`--notify-parent`) to `kvmd/main` and waits cleanly on `SIGTERM` without clearing `.hdmi-ready`, preventing orphaned `ustreamer-venus` processes when adjusting bitrate/GOP sliders in the UI.
- **High-Polling-Rate Gaming Mice (500–1000 Hz):** High-polling mice can flood One-KVM's WebSocket -> `/dev/hidg1` FIFO queue. Keep `scripts/tune-priorities.sh` (core 0 `nice -10` + `dwc3` IRQ pinning for `kvmd/main`, `kvmd/hid-mouse`, `kvmd/hid-keyboard`; cores `1–3` for video) paired with `patches/kvmd-mouse-coalesce.patch` (`MouseMoveEvent` coalescing in `kvmd/plugins/hid/otg/device.py`). Setting **System → Mouse → Mouse rate** to `25–50 ms` also helps if needed.
- **TC358840 / `qcom-camss` CCI Lockups & Cold-Plug HPD:** Never pass `--persistent` to `ustreamer`, and never probe `/dev/v4l-subdev*` over I²C while `ustreamer-venus` is actively streaming. Use `hdmi-watch.sh` + `ustreamer-wrapper.sh` gating via `/run/solstice-kvm/.hdmi-ready`. When `+5V` is present at boot/cold-plug with `Hotplug enabled: no`, `hdmi-watch.sh` reloads EDID to re-assert HPD, debounces lock (`1.5s`) while `ustreamer` is idle, and reloads `qcom_camss`/`tc358840`/`i2c_qcom_cci` if CCI wedges (`Chip ID: 0x00`).
- **CPU Clocks (`729 MHz` Universal Baseline vs `1.25 GHz` Silicon Lottery):**
  - **`729.6 MHz` (`pod-linux612-kvm-729mhz-boot-signed.img`):** Recommended universal default across all SP8096 silicon bins; sustains `~56–60 FPS` @ `1080p` `12 Mbps` WebRTC (`~34–50%` total CPU across 4 cores, `61–64 °C` CPU / `~60 °C` Venus).
  - **`1.25 GHz / 75 °C` (`pod-linux612-kvm-1250mhz-75c-boot-signed.img`):** Applies `Solstice-Pod-Linux`'s `1228.8 / 1248.0 MHz` OPP (`VDD_APCC` fixed at `980 mV` without CPR3) and raises `cpu0`–`cpu3` passive thermal trip to `75 °C` (`75000`) for heavy software `libx264` fallback. Silicon-dependent: lower-binned Pods can freeze mid-boot at `980 mV`, so always RAM-test via `fastboot boot` first. Stock `Solstice-Pod-Linux` boots `sp8096-cpufreq-cap.service` (`729.6 MHz`), which `install-on-pod.sh` disables when using an unlocked DTB.
- **16 GB eMMC Storage, `nofail` `fstab`, & Android Reversibility:** Rootfs `system` is `~2.5 GiB` (too small for Docker images + ISOs). `install-on-pod.sh` formats/uses the `~7 GiB` `userdata` partition (`/dev/disk/by-partlabel/userdata`) as `ext4` (`POD_DATA`), mounts it at `/srv/data` with `defaults,noatime,nofail,x-systemd.device-timeout=5s 0 0` (so erasing or reformatting `userdata` via `Pod-Patcher` never drops Debian into `systemd` emergency mode), and symlinks `/var/lib/docker`, `/var/lib/containerd`, and `/opt/solstice-kvm/isos` onto `/srv/data/`. Note: if switching back from Linux to Android, run `fastboot erase userdata` before booting Android.
- **Factory Ethernet MAC Pinning (`/persist/eth.txt`):** `install-on-pod.sh` temporarily mounts `/dev/disk/by-partlabel/persist` strictly read-only (`mount -t ext4 -o ro,noload`), reads `/eth.txt` (the real factory Mersive sticker MAC), unmounts immediately, and pins it in `/etc/systemd/network/10-sp8096-eth-mac.link` with `NamePolicy=keep kernel database onboard slot path` (fallback: deterministic SoC-serial `02:...` MAC if `/persist/eth.txt` is missing).
- **Fresh-Install `kvmd-data` Bind-Mount Init Fix (`Dockerfile` & `install-on-pod.sh`):** Because `override.yaml` is bind-mounted at `/etc/kvmd/override.yaml`, upstream `/kvmd/init.sh`'s `mv /etc/kvmd_backup/* /etc/kvmd/` fails with `Device or resource busy` and `sed -i` fails to rename across the mountpoint. `Dockerfile` patches `/kvmd/init.sh` to skip mountpoints cleanly, and `install-on-pod.sh` resets incomplete `kvmd-data` volumes lacking `.init_flag` before starting Compose.
- **Blob-Free Kernel & Initramfs Build (`scripts/build-kernel.sh`):** Compiles mainline Linux `6.12.22` with `LOCALVERSION=""`, ensures required media/V4L2 parent Kconfig options (`MEDIA_CAMERA_SUPPORT`, `MEDIA_PLATFORM_DRIVERS`, `V4L_PLATFORM_DRIVERS`, `V4L2_FWNODE`, `V4L2_ASYNC`) are enabled and verified before compiling, packs root-owned (`0:0`) stripped `/lib/modules/6.12.22` into an Alpine `v3.20` static BusyBox `initramfs.gz` (Debian's `busybox-static` lacks `blkid`) that auto-syncs modules into `/newroot/lib/modules/6.12.22` on boot, and signs boot images with the public Apache-2.0 AOSP `verity` keys fetched at build time.
- **Debian 12 (`bookworm`) Packages:** Stock minimal `Solstice-Pod-Linux` has no `git` and Debian 12 has no `docker-compose-v2` package (`Ubuntu`-only). Let `scripts/install-on-pod.sh` detect `docker` / `docker compose` or install Docker CE cleanly; never blindly `apt-get install docker.io` on a host running Docker CE.
- **No HDCP:** `TC358840` captures unencrypted HDMI sources only (PCs, servers, BIOS/UEFI, devices with HDCP disabled).

---

## 4. Standard Deployment & Verification

### Deploy on Pod (`arm64`)
```bash
sudo apt-get update && sudo apt-get install -y git
git clone https://github.com/birwin88/solstice-pod-onekvm.git
cd solstice-pod-onekvm
sudo ./scripts/install-on-pod.sh
```
*(Useful installer flags: `--force-config` overwrites `/opt/solstice-kvm/override.yaml`; `--force-mac` refreshes `/etc/systemd/network/10-sp8096-eth-mac.link`; `--skip-mac` leaves MAC configuration untouched; `--skip-storage` skips `/srv/data` migration. `install-on-pod.sh` automatically installs `/usr/local/share/sp8096-audio-test-edid.bin` if not already present.)*

### Post-Deploy Verification Checklist
Run on the Pod after deployment or changes:
1. **Container & Baked Code:**
   ```bash
   sudo docker inspect kvmd --format '{{.Config.Image}}'
   sudo docker exec kvmd /usr/local/bin/ustreamer-venus --version
   sudo docker exec kvmd grep -n "MouseMoveEvent" /kvmd/plugins/hid/otg/device.py
   ```
2. **USB HID & No-LPM Health (`state=configured`, `bcdUSB=0x0200`, `link_state=On`):**
   ```bash
   cat /sys/class/udc/7600000.usb/state
   cat /sys/kernel/config/usb_gadget/kvmd/bcdUSB
   sudo cat /sys/kernel/debug/usb/7600000.usb/link_state
   sudo docker exec kvmd curl -s --unix-socket /run/kvmd/kvmd.sock http://localhost/hid
   ```
   Confirm `"keyboard": {..., "online": true}` and `"mouse": {..., "online": true}`.
3. **HDMI & Venus H.264 Stream:**
   ```bash
   cat /run/solstice-kvm/.hdmi-ready
   sudo docker exec kvmd curl -s --unix-socket /run/kvmd/ustreamer.sock http://localhost/state
   sudo docker logs kvmd 2>&1 | grep -E "HWENC:|Capturing started" | tail -n 10
   dmesg | grep -iE "venus|smmu|fault|cci" | tail -n 15
   ```
   Confirm `Direct V4L2 M2M encoder created successfully (qcom-venus @ /dev/video[67], ...)` and `"h264": {..., "online": true}` with zero SMMU/CCI faults.

---

## 5. Conventions & Releases

- **Shell & Python scripts:** Keep `scripts/install-on-pod.sh`, `scripts/hdmi-watch.sh`, `scripts/tune-priorities.sh`, `scripts/build-ustreamer.sh`, and `scripts/build-kernel.sh` idempotent; validate edits with `bash -n scripts/*.sh && sh -n scripts/ustreamer-wrapper.sh && python3 -m py_compile scripts/pack-sp8096-boot.py`.
- **Releases:** Use `YYYYMMDD-HHMM` tags in CST (`TZ=America/Chicago date +%Y%m%d-%H%M`). Pushing that tag triggers `.github/workflows/build-release.yml` to publish `ghcr.io/birwin88/solstice-pod-onekvm:<YYYYMMDD-HHMM>` and automatically create a GitHub Pre-release attaching `ustreamer-venus` (`GPLv3`), signed KVM `boot` images (`729mhz` & `1250mhz-75c`, `GPLv2`), `modules-6.12.22-kvm.tar.gz`, `kernel-6.12.22-kvm.config`, and `SHA256SUMS.txt` (100% open-source, zero proprietary blobs). Use `gh workflow run build-release.yml -f build_kernel=true` to test kernel builds on `main` without cutting a tag.
- **README Audit on Every Release:** Always review and update `README.md` (pinned release tag example, warnings, and user-facing quick-start notes) whenever cutting a new `YYYYMMDD-HHMM` release.
