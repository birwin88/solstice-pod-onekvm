# Agent Guide (`AGENTS.md`) — `solstice-pod-onekvm`

Instructions for AI coding agents assisting with building, deploying, debugging, or releasing **One-KVM on the Mersive Solstice Pod Gen3 (`SP8096` / Inforce `MER-6641` / `APQ8096`)**.

---

## 1. Repository Map

| Path | Purpose |
| :--- | :--- |
| `Dockerfile` | Multi-stage ARM64 build: cross-compiles `mofeng-git/ustreamer` + `patches/ustreamer-uyvy-v4l2m2m.patch` and applies `patches/kvmd-mouse-coalesce.patch` onto `silentwind0/kvmd:latest` |
| `.github/workflows/build-release.yml` | Builds and pushes `ghcr.io/birwin88/solstice-pod-onekvm` (`latest`, `YYYYMMDD-HHMM`, `sha-<short>`) on `main` / tag pushes |
| `scripts/install-on-pod.sh` | Idempotent on-Pod installer (packages, Docker CE, `userdata` -> `/srv/data`, `sp8096-cpufreq-cap` disable, host scripts/unit, Compose pull & start) |
| `scripts/hdmi-watch.sh` | Host watcher (`systemd`): loads TC358840 EDID, disables Venus runtime-PM autosuspend, switches CPU governors dynamically (`performance` on active HDMI, `schedutil` on sleep/idle), locks `qcom-camss` pipeline, writes `/run/solstice-kvm/.hdmi-ready`, runs `tune-priorities.sh`, auto-recovers `i2c-qcom-cci` |
| `scripts/ustreamer-wrapper.sh` | Wrapper inside `kvmd` that waits for `.hdmi-ready`, drops `--persistent`, forwards `SIGUSR2` (`--notify-parent`) to `kvmd`, waits cleanly on `SIGTERM` so UI sliders never orphan `ustreamer-venus`, pins `ustreamer-venus` to cores `1–3` (`nice -n 10`), clears `.hdmi-ready` only on unexpected exit |
| `scripts/tune-priorities.sh` | Pins `kvmd/main`, `kvmd/hid-mouse`, `kvmd/hid-keyboard`, and `dwc3` IRQ to CPU 0 (`nice -10`) and fences `kvmd-media` / `ustreamer-venus` to cores `1–3` |
| `configs/docker-compose.yml` | Compose stack for `ghcr.io/birwin88/solstice-pod-onekvm:latest` (`privileged`, `network_mode: host`, `/run/solstice-kvm`, `/opt/solstice-kvm/override.yaml`) |
| `configs/override.yaml` | SP8096 One-KVM config (`otg.devices.hid.mouse_alt.start: false`, `desired_fps: 45`, `h264_bitrate: 12000`, `h264_gop: 60`, `--h264-hwenc=v4l2m2m`, `select_timeout: 0.5`) |
| `patches/ustreamer-uyvy-v4l2m2m.patch` | Direct V4L2 M2M Qualcomm Venus H.264 (`/dev/video6`) + ARM64 NEON `UYVY->NV12` / `YUYV->NV12` + affinity-aware `libx264` fallback |
| `patches/kvmd-mouse-coalesce.patch` | Coalesces consecutive `MouseMoveEvent`s in `/kvmd/plugins/hid/otg/device.py` |
| `patches/kernel-venus-h264-3xx-guard.patch` | Guards `HFI_PROPERTY_PARAM_VENC_H264_TRANSFORM_8X8` away from `MSM8996` (`HFI_VERSION_3XX`) and sets `idrp.idr_period = 1` in `venc.c` |
| `patches/dts-usb2-gadget-lpm-disable.patch` | Adds `snps,usb2-gadget-lpm-disable;` on `&usb2_dwc3` (`7600000.usb`) to prevent USB 2.01 LPM `Sleep` HID stalls |

---

## 2. Hard Safety & Hygiene Rules

1. **Mandatory Factory Backup First:** Never flash kernel/rootfs on a Pod unless full factory partition backups (`boot`, `recovery`, `persist`, `modem`, `bluetooth`, `aboot`, `abootbak`) have already been pulled via `Pod-Patcher`.
2. **Untouchable Partitions:** **Never** format, overwrite, or mount read-write `persist`, `modem`, `bluetooth`, `aboot`, or `abootbak`. Each Pod carries unique calibration/RF/TZ data there.
3. **Boot Image Verification & RAM-Testing:**
   - Never flash an unsigned or unverified `boot` image (`pack-pod-boot.py` + `check-image-layout.py` + `verify-packed-diagnostic.py` must all pass first).
   - Always test a newly built kernel/DTB via `fastboot boot` in RAM before flashing `/dev/disk/by-partlabel/boot`.
   - When flashing over SSH (`dd if=... of=/dev/disk/by-partlabel/boot bs=1M conv=fsync`), verify `sha256sum` on the Pod matches the local signed image immediately before `dd`.
4. **No Secrets or Proprietary Blobs in Git:** Never commit Qualcomm/Mersive firmware blobs (`modem`/`venus.mbn`), partition dumps, `verity.pem`, private SSH keys, personal IPs, MAC addresses, or non-default passwords.
5. **Confirm Before Changing Target Network / Live State:** Ask or confirm explicitly before rebooting a Pod, flashing `boot`, or changing user passwords / tailnet / WoL MACs.

---

## 3. SP8096 Hardware Gotchas (Do Not Re-Introduce)

- **6-Endpoint USB OTG Limit (`7600000.usb`):** Keep `otg.devices.hid.mouse_alt.start: false` in `configs/override.yaml`. Enabling a 4th USB gadget function (`hid.usb2`) exceeds the 6 hardware endpoints and fails gadget binding (`-524` / `Device or resource busy`).
- **USB 2.01 LPM `Sleep` Stalls (~1s Key Drops/Repeats):** Mainline `dwc3` enables `gadget->lpm_capable` by default, causing Linux `composite.c` to force `bcdUSB=0x0201` (overriding `override.yaml`'s `otg.usb_version`). `usb@7600000` enters `link_state=Sleep` within milliseconds of idle and stalls HID reports for `~1000 ms`. Always ensure `patches/dts-usb2-gadget-lpm-disable.patch` (`snps,usb2-gadget-lpm-disable;`) is in the DTB.
- **Qualcomm Venus H.264 (`/dev/video6`):**
  - Requires `patches/kernel-venus-h264-3xx-guard.patch` in the kernel (`HFI_VERSION_3XX` guard + `idr_period = 1`).
  - FFmpeg's generic `h264_v4l2m2m` wrapper sets `HEADER_MODE=SEPARATE` (missing inline SPS/PPS) and `SIGSEGV`s on Venus's 32-row-aligned `1088` buffer height. Always use our patched `ustreamer-venus` direct V4L2 M2M path (`--h264-hwenc=v4l2m2m`, which falls back cleanly to NEON `libx264` if `/dev/video6` is unavailable).
- **TC358840 / `qcom-camss` CCI Lockups:** Never pass `--persistent` to `ustreamer`, and never probe `/dev/v4l-subdev*` over I²C while `ustreamer-venus` is actively streaming. Use `hdmi-watch.sh` + `ustreamer-wrapper.sh` gating via `/run/solstice-kvm/.hdmi-ready`.
- **CPU Clocks & Thermal Trip:** Stock `Solstice-Pod-Linux` boots `sp8096-cpufreq-cap.service` (capping clocks to `729.6 MHz`). `install-on-pod.sh` disables it so `1.25 GHz` DTB clocks (`1228.8 / 1248.0 MHz`) remain active. Raising `cpu{0..3}-thermal` passive `trip-point0` to `75000` (`75 °C`) avoids premature throttling during software `libx264` fallback.
- **Debian 12 (`bookworm`) Packages:** Stock minimal `Solstice-Pod-Linux` has no `git` and Debian 12 has no `docker-compose-v2` package (`Ubuntu`-only). Let `scripts/install-on-pod.sh` detect `docker` / `docker compose` or install Docker CE cleanly; never blindly `apt-get install docker.io` on a host running Docker CE.

---

## 4. Standard Deployment & Verification

### Deploy on Pod (`arm64`)
```bash
sudo apt-get update && sudo apt-get install -y git
git clone https://github.com/birwin88/solstice-pod-onekvm.git
cd solstice-pod-onekvm
sudo ./scripts/install-on-pod.sh
```
*(Pass `--force-config` to overwrite an existing `/opt/solstice-kvm/override.yaml`, or `--skip-storage` to skip `/srv/data` migration. Ensure `/usr/local/share/sp8096-audio-test-edid.bin` is present from `Solstice-Pod-Linux`.)*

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
   Confirm `Direct V4L2 M2M encoder created successfully (qcom-venus @ /dev/video6, ...)` and `"h264": {..., "online": true}` with zero SMMU/CCI faults.

---

## 5. Conventions & Releases

- **Shell & Python scripts:** Keep `scripts/install-on-pod.sh`, `scripts/hdmi-watch.sh`, `scripts/tune-priorities.sh`, `scripts/build-ustreamer.sh`, and `scripts/build-kernel.sh` idempotent; validate edits with `bash -n scripts/*.sh && sh -n scripts/ustreamer-wrapper.sh && python3 -m py_compile scripts/pack-sp8096-boot.py`.
- **Releases:** Use `YYYYMMDD-HHMM` tags in CST (`TZ=America/Chicago date +%Y%m%d-%H%M`). Pushing that tag triggers `.github/workflows/build-release.yml` to publish `ghcr.io/birwin88/solstice-pod-onekvm:<YYYYMMDD-HHMM>` and automatically create a GitHub Pre-release attaching `ustreamer-venus` (`GPLv3`), signed KVM `boot` images (`1250mhz-75c` & `729mhz`, `GPLv2`), `modules-6.12.22-kvm.tar.gz`, `kernel-6.12.22-kvm.config`, and `SHA256SUMS.txt` (100% open-source, zero proprietary blobs). Use `gh workflow run build-release.yml -f build_kernel=true` to test kernel builds on `main` without cutting a tag.
- **README Audit on Every Release:** Always review and update `README.md` (pinned release tag example, hardware adaptations, script descriptions, and setup/safety notes) whenever cutting a new `YYYYMMDD-HHMM` release.
