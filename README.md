# Solstice Pod Gen3 (`SP8096`) → PoE+ IP-KVM with One-KVM

Turn a retired **Mersive Solstice Pod Gen3** (`SP8096` / Snapdragon 820, PoE+ Gigabit Ethernet, front **HDMI-IN**, front **USB-C OTG**) into a self-contained **PoE+ 1080p IP-KVM** running **[One-KVM](https://github.com/mofeng-git/One-KVM)** on Mainline Linux `6.12.22`.

> [!WARNING]
> - **Use a USB Power Blocker:** When powered over PoE+, the Pod's front USB-C port can backfeed 5V VBUS (especially during boot or lockups). Always connect the target PC through an inline **USB-A data-only / power-blocker adapter** — avoid unisolated hubs or direct USB-C↔USB-C cables.
> - **Experimental / WIP:** Expect rough edges and active churn; the optional `1.25 GHz` clock image is silicon-dependent and can lock up some Pods.
> - **Back up before flashing:** Always take a full factory backup with **[Pod-Patcher](https://github.com/NotADevIAmaMeatPopsicle/Pod-Patcher)** first, and **never** overwrite `persist`, `modem`, `bluetooth`, `aboot`, or `abootbak`.
> - **RAM-test before flashing `boot`:** Always test a kernel with `fastboot boot` before running `fastboot flash boot`.
> - **Avoid stacking multiple units on top of one another:**  The cases act as the heat sink and will cause temperature spikes and performance impacts.  

> **100% Open Source — Zero Proprietary Blobs:** Contains only configs, scripts, docs, and source patches — no Qualcomm/Mersive firmware blobs, partition dumps, or signing keys.

---

## Live Demo (1080p60 WebRTC H.264)

https://github.com/user-attachments/assets/5bfc1fb1-a964-4bec-8343-8ba3ac08a19b

---

## What You Get

- **Single PoE+ Gigabit Cable:** Power + Gigabit Ethernet (`AR8151`) over one drop.
- **1080p60 Hardware H.264 / WebRTC:** Direct Qualcomm Venus V4L2 M2M H.264 + ARM64 NEON `UYVY→NV12` sustains `~56–60 FPS` at `1080p` (`12 Mbps` default) even on the universal `729 MHz` clock, with automatic `libx264` software fallback.
- **USB-C Keyboard, Mouse & Virtual ISO:** High-Speed USB 2.0 (`nolpm`) ConfigFS gadget (`hid.usb0`, `hid.usb1`, `mass_storage.usb0`) with core-0 IRQ pinning and mouse-move coalescing.
- **Hands-Off Recovery & Setup:** Automatic 1080p60 EDID loading, HDMI hotplug / `qcom-camss` CCI auto-recovery, dynamic `performance`/`schedutil` CPU governor, and automatic factory Ethernet MAC pinning from `/persist/eth.txt`.

---

## Quick Start

### 1. Back Up Stock Partitions
Use **[Pod-Patcher](https://github.com/NotADevIAmaMeatPopsicle/Pod-Patcher)** to pull a full factory backup (`persist`, `modem`, `bluetooth`, `aboot`, `abootbak`, `boot`, `recovery`) before flashing anything.

### 2. Flash Linux + KVM Boot Image
1. Flash the stock **[Solstice-Pod-Linux](https://github.com/NotADevIAmaMeatPopsicle/Solstice-Pod-Linux)** Debian 12 server rootfs (`pod-linux612-server-rootfs.simg`) via Pod-Patcher (or `fastboot flash system`).
2. Download **`pod-linux612-kvm-729mhz-boot-signed.img`** from **[GitHub Releases](https://github.com/birwin88/solstice-pod-onekvm/releases)** *(recommended universal image; an optional `pod-linux612-kvm-1250mhz-75c-boot-signed.img` build is available, though `1.25 GHz` is silicon-dependent)*.  
3. Boot into `fastboot` (`S3`/`VOL-` while powering on) and **RAM-test first** (its built-in BusyBox initramfs automatically syncs matching kernel modules on boot):
   ```bash
   fastboot boot pod-linux612-kvm-729mhz-boot-signed.img
   ```
4. Once SSH (`pod@sp8096-server.local`) works cleanly, reboot back to `fastboot` and flash permanently:
   ```bash
   fastboot flash boot pod-linux612-kvm-729mhz-boot-signed.img
   fastboot reboot
   ```

### 3. Install One-KVM on the Pod
SSH into the Pod and run the idempotent installer:
```bash
sudo apt-get update && sudo apt-get install -y git
git clone https://github.com/birwin88/solstice-pod-onekvm.git
cd solstice-pod-onekvm
sudo ./scripts/install-on-pod.sh
```
This installs dependencies and Docker CE, installs the 1080p60 EDID, configures `userdata` → `/srv/data` safely (`nofail`), pins the Pod's factory Ethernet MAC, enables the HDMI watcher service, and starts `ghcr.io/birwin88/solstice-pod-onekvm:latest`.

*(Useful flags: `--force-config`, `--force-mac`, `--skip-mac`, `--skip-storage`. If you ever switch back to Android, run `fastboot erase userdata` first.)*

### 4. Connect & Secure
1. Plug the target PC's HDMI output into the Pod's front **HDMI-IN**, and connect front **USB-C** to a target PC **USB-A** port through an inline **USB-A Power Blocker (Data Only)**.
2. Open **`https://<pod-ip>:4430`** (default login: `admin` / `admin`), select **`WebRTC H.264`** under **System → Video**, and **change the default `pod` (SSH) and `admin` (One-KVM) passwords immediately**.

---

## Building from Source & Technical Internals

- **Build kernel & signed boot images locally (`x86_64` Debian/Ubuntu):** `./scripts/build-kernel.sh --out dist/kernel`
- **Build `ustreamer-venus` / Docker image locally:** `./scripts/build-ustreamer.sh` or `docker build -t solstice-pod-onekvm .`
- **Pinned container tags:** `YYYYMMDD-HHMM` releases publish matching GHCR tags (e.g., `ghcr.io/birwin88/solstice-pod-onekvm:20261217-2012`) alongside binaries and `SHA256SUMS.txt` on **[GitHub Releases](https://github.com/birwin88/solstice-pod-onekvm/releases)**.
- **HDCP:** `TC358840` captures unencrypted HDMI only (no HDCP).

For the full repository map, SP8096 hardware internals (Venus runtime-PM, 6-endpoint OTG, LPM, CCI recovery, dynamic governor), and post-deploy verification commands, see **[AGENTS.md](AGENTS.md)**.

---

## Credits

- **[NotADevIAmaMeatPopsicle](https://github.com/NotADevIAmaMeatPopsicle)** — [Solstice-Pod-Linux](https://github.com/NotADevIAmaMeatPopsicle/Solstice-Pod-Linux), [Solstice-Pod-Android](https://github.com/NotADevIAmaMeatPopsicle/Solstice-Pod-Android), [Pod-Patcher](https://github.com/NotADevIAmaMeatPopsicle/Pod-Patcher), and [Solstice-Pod-Hub](https://github.com/NotADevIAmaMeatPopsicle/Solstice-Pod-Hub)
- **[erikb-lab](https://github.com/erikb-lab)** — [solstice-pod-gen3-androidtv](https://github.com/erikb-lab/solstice-pod-gen3-androidtv) VerifiedBoot v1 packing/signing format
- **Armin Weiss & Hans Verkuil** — Upstream GPLv2 `tc358840` RFC v2 driver ([LWN 706370](https://lwn.net/Articles/706370/))
- **[mofeng-git](https://github.com/mofeng-git) / silentwind0** — [One-KVM](https://github.com/mofeng-git/One-KVM) and [mofeng-git/ustreamer](https://github.com/mofeng-git/ustreamer)
- **Maxim Devaev & the [PiKVM](https://github.com/pikvm) Team** — [kvmd](https://github.com/pikvm/kvmd) and [ustreamer](https://github.com/pikvm/ustreamer) (`GPLv3`)
