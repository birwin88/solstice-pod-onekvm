#!/usr/bin/env bash
# Reproducible mainline Linux 6.12 KVM kernel + blob-free initramfs builder for Solstice Pod Gen3 (SP8096).
# Produces signed 729 MHz and 1.25 GHz (75 C) Android v0 boot images, stripped modules tarball, and .config.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="${REPO_ROOT}/dist/kernel"
WORK_DIR="${REPO_ROOT}/.kernel-build"
BUSYBOX_BIN=""

KERNEL_VERSION="${KERNEL_VERSION:-6.12.22}"
SOLSTICE_POD_LINUX_REPO="${SOLSTICE_POD_LINUX_REPO:-https://github.com/NotADevIAmaMeatPopsicle/Solstice-Pod-Linux.git}"
SOLSTICE_POD_LINUX_REF="${SOLSTICE_POD_LINUX_REF:-5b0f49696fe31e7a92dbfae8491c492292cf0883}"

# Public AOSP Apache-2.0 VerifiedBoot v1 test keys (used for SP8096 boot footer signing)
AOSP_VERITY_BASE="https://raw.githubusercontent.com/aosp-mirror/platform_build/nougat-mr2-release/target/product/security"
VERITY_PK8_SHA256="75b2553350ae99867440c036edfb6262d34f878a733bc1a82990c01ef3e44145"
VERITY_CERT_SHA256="ea9e433bb502a3ddef2c85460b499ab1bf8b2ff3f776b468199e5aa358932d9c"

while [ "$#" -gt 0 ]; do
    case "$1" in
        --out)
            OUT_DIR="$2"
            shift 2
            ;;
        --work)
            WORK_DIR="$2"
            shift 2
            ;;
        --busybox)
            BUSYBOX_BIN="$2"
            shift 2
            ;;
        -h|--help)
            echo "Usage: $0 [--out DIR] [--work DIR] [--busybox PATH]"
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            exit 1
            ;;
    esac
done

log() {
    echo "[sp8096-kernel-build] $*"
}

mkdir -p "$OUT_DIR" "$WORK_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"
WORK_DIR="$(cd "$WORK_DIR" && pwd)"
DL_DIR="${WORK_DIR}/downloads"
mkdir -p "$DL_DIR"

for cmd in aarch64-linux-gnu-gcc make patch curl git python3 fdtput cpio gzip xz tar sha256sum; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "Missing required host tool: $cmd" >&2
        exit 1
    fi
done
if ! python3 -c "import cryptography" >/dev/null 2>&1; then
    echo "Missing Python package: cryptography (install python3-cryptography)" >&2
    exit 1
fi

log "1/7 Fetching upstream sources..."
KERNEL_TARBALL="${DL_DIR}/linux-${KERNEL_VERSION}.tar.xz"
KERNEL_MAJOR="${KERNEL_VERSION%%.*}"
KERNEL_URL="https://cdn.kernel.org/pub/linux/kernel/v${KERNEL_MAJOR}.x/linux-${KERNEL_VERSION}.tar.xz"
if [ ! -s "$KERNEL_TARBALL" ]; then
    curl -fsSL "$KERNEL_URL" -o "${KERNEL_TARBALL}.tmp"
    mv "${KERNEL_TARBALL}.tmp" "$KERNEL_TARBALL"
fi

SPL_DIR="${DL_DIR}/Solstice-Pod-Linux"
if [ ! -d "$SPL_DIR/.git" ]; then
    git clone "$SOLSTICE_POD_LINUX_REPO" "$SPL_DIR"
else
    git -C "$SPL_DIR" fetch --all --tags
fi
git -C "$SPL_DIR" checkout --force "$SOLSTICE_POD_LINUX_REF"

VERITY_PK8="${DL_DIR}/verity.pk8"
VERITY_CERT="${DL_DIR}/verity.x509.pem"
if [ ! -s "$VERITY_PK8" ]; then
    curl -fsSL "${AOSP_VERITY_BASE}/verity.pk8" -o "${VERITY_PK8}.tmp"
    mv "${VERITY_PK8}.tmp" "$VERITY_PK8"
fi
echo "${VERITY_PK8_SHA256}  ${VERITY_PK8}" | sha256sum -c -

if [ ! -s "$VERITY_CERT" ]; then
    curl -fsSL "${AOSP_VERITY_BASE}/verity.x509.pem" -o "${VERITY_CERT}.tmp"
    mv "${VERITY_CERT}.tmp" "$VERITY_CERT"
fi
echo "${VERITY_CERT_SHA256}  ${VERITY_CERT}" | sha256sum -c -

if [ -z "$BUSYBOX_BIN" ]; then
    BUSYBOX_BIN="${DL_DIR}/busybox-arm64-static"
    if [ ! -x "$BUSYBOX_BIN" ]; then
        log "Downloading static aarch64 BusyBox (Alpine v3.20, includes blkid + switch_root)..."
        python3 - "$BUSYBOX_BIN" <<'PYEOF'
import gzip
import io
import os
import struct
import sys
import tarfile
import urllib.request

out_path = sys.argv[1]
base = "https://dl-cdn.alpinelinux.org/alpine/v3.20/main/aarch64"
idx_raw = urllib.request.urlopen(f"{base}/APKINDEX.tar.gz", timeout=30).read()
with tarfile.open(fileobj=io.BytesIO(idx_raw), mode="r:gz") as tf:
    idx_txt = tf.extractfile("APKINDEX").read().decode("utf-8", "replace")

ver = None
for block in idx_txt.split("\n\n"):
    fields = dict(line.split(":", 1) for line in block.splitlines() if ":" in line)
    if fields.get("P") == "busybox-static":
        ver = fields["V"]
        break
if not ver:
    raise RuntimeError("Could not locate busybox-static in Alpine v3.20 APKINDEX")

apk_raw = urllib.request.urlopen(f"{base}/busybox-static-{ver}.apk", timeout=30).read()
dec = gzip.decompress(apk_raw)
bb_bytes = None
with tarfile.open(fileobj=io.BytesIO(dec), mode="r:", ignore_zeros=True) as tf:
    for member in tf.getmembers():
        if member.name.rstrip("/") in ("bin/busybox.static", "./bin/busybox.static"):
            bb_bytes = tf.extractfile(member).read()
            break
if not bb_bytes or bb_bytes[:4] != b"\x7fELF":
    raise RuntimeError("Extracted busybox-static is missing or invalid ELF")
e_machine = struct.unpack_from("<H", bb_bytes, 18)[0]
if e_machine != 183:
    raise RuntimeError(f"Expected AArch64 ELF (183), got e_machine={e_machine}")

tmp_path = out_path + ".tmp"
with open(tmp_path, "wb") as f:
    f.write(bb_bytes)
os.chmod(tmp_path, 0o755)
os.replace(tmp_path, out_path)
print(f"Extracted busybox-static {ver} ({len(bb_bytes)} bytes)")
PYEOF
    fi
fi

log "2/7 Unpacking and patching Linux ${KERNEL_VERSION}..."
SRC_DIR="${WORK_DIR}/linux-${KERNEL_VERSION}"
BUILD_DIR="${WORK_DIR}/build-${KERNEL_VERSION}"
MOD_ROOT="${WORK_DIR}/modules-${KERNEL_VERSION}"
rm -rf "$SRC_DIR" "$BUILD_DIR" "$MOD_ROOT"
tar -xf "$KERNEL_TARBALL" -C "$WORK_DIR"

cd "$SRC_DIR"

# Board DTS + HDMI-IN overlays
cp "$SPL_DIR/dts/apq8096-mersive-sp8096.dts" arch/arm64/boot/dts/qcom/
cp "$SPL_DIR/hdmi-capture/bridge-diagnostic.dtsi" arch/arm64/boot/dts/qcom/
cp "$SPL_DIR/hdmi-capture/camss-diagnostic.dtsi" arch/arm64/boot/dts/qcom/
if ! grep -q 'apq8096-mersive-sp8096.dtb' arch/arm64/boot/dts/qcom/Makefile; then
    echo 'dtb-$(CONFIG_ARCH_QCOM) += apq8096-mersive-sp8096.dtb' >> arch/arm64/boot/dts/qcom/Makefile
fi
printf '\n#include "bridge-diagnostic.dtsi"\n#include "camss-diagnostic.dtsi"\n' \
    >> arch/arm64/boot/dts/qcom/apq8096-mersive-sp8096.dts

# Baseline SP8096 patches (0001-0004; 0005 is superseded by apq8096-quat-mi2s-tx-wip.patch below)
for p in "$SPL_DIR"/patches/000[1-4]-*.patch; do
    patch -p1 < "$p"
done

# HDMI-IN (qcom-camss + QUAT_MI2S_TX audio) patches
patch -p1 < "$SPL_DIR/hdmi-capture/camss-vfe-domain-refcount.patch"
patch -p1 < "$SPL_DIR/hdmi-capture/camss-csiphy-domain-wip.patch"
patch -p1 < "$SPL_DIR/hdmi-capture/camss-bridge-and-cleanup-wip.patch"
patch -p1 < "$SPL_DIR/hdmi-capture/apq8096-quat-mi2s-tx-wip.patch"

# Extract verbatim GPLv2 TC358840 RFC v2 files and apply Linux 6.12 port patch
python3 - "$REPO_ROOT/patches/tc358840-rfc-v2.patch" "$SRC_DIR/drivers/media/i2c" <<'PYEOF'
import os
import sys

patch_path, dst_dir = sys.argv[1], sys.argv[2]
text = open(patch_path, "r", encoding="utf-8", errors="replace").read()
targets = {
    "drivers/media/i2c/tc358840.c": "tc358840.c",
    "drivers/media/i2c/tc358840_regs.h": "tc358840_regs.h",
    "include/media/i2c/tc358840.h": "tc358840.h",
}
found = set()
for sec in text.split("diff --git ")[1:]:
    first_line = sec.splitlines()[0]
    bpath = first_line.split(" b/")[-1].strip()
    if bpath in targets:
        hunk = sec.split("\n@@ ", 1)[1].split("\n", 1)[1]
        out_lines = [line[1:] for line in hunk.splitlines() if line.startswith("+")]
        out_file = os.path.join(dst_dir, targets[bpath])
        with open(out_file, "w", encoding="utf-8") as f:
            f.write("\n".join(out_lines) + "\n")
        found.add(bpath)
if len(found) != len(targets):
    raise RuntimeError(f"Expected 3 TC358840 files, extracted {found}")
PYEOF

(cd drivers/media/i2c && patch -p1 < "$SPL_DIR/hdmi-capture/tc358840-rfc-linux612-wip.patch")
if ! grep -q 'CONFIG_VIDEO_TC358840' drivers/media/i2c/Makefile; then
    echo 'obj-$(CONFIG_VIDEO_TC358840) += tc358840.o' >> drivers/media/i2c/Makefile
fi
if ! grep -q 'config VIDEO_TC358840' drivers/media/i2c/Kconfig; then
    cat >> drivers/media/i2c/Kconfig <<'EOF'

config VIDEO_TC358840
	tristate "Toshiba TC358840 HDMI-to-CSI2 bridge"
	depends on VIDEO_DEV && I2C
	select MEDIA_CONTROLLER
	select VIDEO_V4L2_SUBDEV_API
	select V4L2_FWNODE
	select V4L2_ASYNC
	select REGMAP_I2C
	select HDMI
	help
	  Support for the Toshiba TC358840 HDMI-to-MIPI CSI-2 bridge.

config VIDEO_TC358840_CEC
	bool "Enable Toshiba TC358840 CEC support"
	depends on VIDEO_TC358840 && MEDIA_CEC_SUPPORT
	select CEC_CORE
	default n
EOF
fi

# KVM-specific patches (Venus H.264 HFI_VERSION_3XX guard + USB2 LPM disable)
patch -p1 < "$REPO_ROOT/patches/kernel-venus-h264-3xx-guard.patch"
patch -p1 < "$REPO_ROOT/patches/dts-usb2-gadget-lpm-disable.patch"

log "3/7 Configuring kernel (USB ConfigFS HID/MassStorage/ACM + CAMSS/TC358840 + Venus)..."
mkdir -p "$BUILD_DIR"
cp "$SPL_DIR/config/sp8096_mainline_defconfig" "$BUILD_DIR/.config"
./scripts/config --file "$BUILD_DIR/.config" \
    --disable USB_G_SERIAL \
    --enable USB_CONFIGFS \
    --enable USB_CONFIGFS_F_HID \
    --enable USB_CONFIGFS_MASS_STORAGE \
    --enable USB_CONFIGFS_ACM \
    --enable USB_CONFIGFS_ECM \
    --enable MEDIA_SUPPORT \
    --enable MEDIA_SUPPORT_FILTER \
    --enable MEDIA_CAMERA_SUPPORT \
    --enable MEDIA_CONTROLLER \
    --enable VIDEO_V4L2_SUBDEV_API \
    --enable MEDIA_PLATFORM_DRIVERS \
    --enable V4L_PLATFORM_DRIVERS \
    --module I2C_QCOM_CCI \
    --module VIDEO_QCOM_CAMSS \
    --module VIDEO_QCOM_VENUS \
    --module VIDEO_TC358840 \
    --disable VIDEO_TC358840_CEC

make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- O="$BUILD_DIR" LOCALVERSION="" olddefconfig

for req in \
    "CONFIG_VIDEO_QCOM_CAMSS=m" \
    "CONFIG_VIDEO_TC358840=m" \
    "CONFIG_VIDEO_QCOM_VENUS=m" \
    "CONFIG_I2C_QCOM_CCI=m" \
    "CONFIG_V4L2_FWNODE=y" \
    "CONFIG_V4L2_ASYNC=y" \
    "CONFIG_USB_CONFIGFS_F_HID=y" \
    "CONFIG_USB_CONFIGFS_MASS_STORAGE=y" \
    "# CONFIG_USB_G_SERIAL is not set"
do
    if ! grep -Fxq "$req" "$BUILD_DIR/.config"; then
        echo "ERROR: Missing required config after olddefconfig: $req" >&2
        exit 1
    fi
done

log "4/7 Compiling Image.gz, DTB, and modules..."
make -j"$(nproc)" ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- O="$BUILD_DIR" LOCALVERSION="" \
    Image.gz qcom/apq8096-mersive-sp8096.dtb modules

make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- O="$BUILD_DIR" LOCALVERSION="" \
    INSTALL_MOD_PATH="$MOD_ROOT" INSTALL_MOD_STRIP=1 modules_install

KVER="$(cat "$BUILD_DIR/include/config/kernel.release")"
rm -f "${MOD_ROOT}/lib/modules/${KVER}/build" "${MOD_ROOT}/lib/modules/${KVER}/source"

MODULES_TGZ="${OUT_DIR}/modules-${KVER}-kvm.tar.gz"
tar -C "${MOD_ROOT}/lib/modules" --owner=0 --group=0 -czf "$MODULES_TGZ" "$KVER"
log "Created stripped modules tarball: $MODULES_TGZ ($(du -h "$MODULES_TGZ" | cut -f1))"

log "5/7 Building blob-free BusyBox initramfs with auto-module-sync..."
INITRAMFS_ROOT="${WORK_DIR}/initramfs-root"
INITRAMFS_GZ="${WORK_DIR}/initramfs.gz"
rm -rf "$INITRAMFS_ROOT"
mkdir -p "$INITRAMFS_ROOT"/{bin,sbin,usr/bin,usr/sbin,dev,proc,sys,tmp,run,newroot}
chmod 1777 "$INITRAMFS_ROOT/tmp"

install -m 0755 "$BUSYBOX_BIN" "$INITRAMFS_ROOT/bin/busybox"
for cmd in sh mount mkdir blkid grep rm cat tar sync switch_root sleep uname modprobe ip awk ls; do
    ln -sf busybox "$INITRAMFS_ROOT/bin/$cmd"
done

cp "$MODULES_TGZ" "$INITRAMFS_ROOT/mods.tar.gz"
sha256sum "$MODULES_TGZ" | awk '{print $1}' > "$INITRAMFS_ROOT/mods.sha256"

python3 - "$SPL_DIR/initramfs/initramfs-init.sh" "$INITRAMFS_ROOT/init" <<'PYEOF'
import sys

src = open(sys.argv[1], "r", encoding="utf-8").read()
src = src.replace(
    "export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
    "export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin\n/bin/busybox --install -s /bin 2>/dev/null || true",
    1,
)
src = src.replace(
    'HAVE="$(cat /newroot/lib/modules/6.12.22-dirty/.mods.sha256 2>/dev/null || true)"',
    'KVER="$(uname -r)"\n            HAVE="$(cat /newroot/lib/modules/${KVER}/.mods.sha256 2>/dev/null || true)"',
    1,
)
src = src.replace("6.12.22-dirty", "${KVER}")
with open(sys.argv[2], "w", encoding="utf-8") as f:
    f.write(src)
PYEOF
chmod 0755 "$INITRAMFS_ROOT/init"

(
    cd "$INITRAMFS_ROOT"
    find . -print0 | LC_ALL=C sort -z | cpio --null -o -H newc --owner=0:0 2>/dev/null | gzip -9 > "$INITRAMFS_GZ"
)

log "6/7 Generating DTBs and signing 729 MHz + 1.25 GHz boot images..."
BASE_DTB="${BUILD_DIR}/arch/arm64/boot/dts/qcom/apq8096-mersive-sp8096.dtb"
PERF_DTB="${BUILD_DIR}/apq8096-mersive-sp8096-1250-75c.dtb"

python3 "$SPL_DIR/experimental/cpu-opp-thermal/build-cpu-trial-dtb.py" "$BASE_DTB" "$PERF_DTB"
for z in cpu0-thermal cpu1-thermal cpu2-thermal cpu3-thermal; do
    fdtput -t i "$PERF_DTB" "/thermal-zones/${z}/trips/trip-point0" temperature 75000
done

BOOT_729="${OUT_DIR}/pod-linux612-kvm-729mhz-boot-signed.img"
BOOT_1250="${OUT_DIR}/pod-linux612-kvm-1250mhz-75c-boot-signed.img"

python3 "$REPO_ROOT/scripts/pack-sp8096-boot.py" \
    --kernel "${BUILD_DIR}/arch/arm64/boot/Image.gz" \
    --dtb "$BASE_DTB" \
    --ramdisk "$INITRAMFS_GZ" \
    --key "$VERITY_PK8" \
    --cert "$VERITY_CERT" \
    --out "$BOOT_729"

python3 "$REPO_ROOT/scripts/pack-sp8096-boot.py" \
    --kernel "${BUILD_DIR}/arch/arm64/boot/Image.gz" \
    --dtb "$PERF_DTB" \
    --ramdisk "$INITRAMFS_GZ" \
    --key "$VERITY_PK8" \
    --cert "$VERITY_CERT" \
    --out "$BOOT_1250"

# Sanity check against 64 MiB eMMC boot partition limit
for img in "$BOOT_729" "$BOOT_1250"; do
    sz="$(wc -c < "$img")"
    if [ "$sz" -ge 62914560 ]; then
        echo "ERROR: $img exceeds safe 60 MiB size ($sz bytes)" >&2
        exit 1
    fi
done

log "7/7 Writing config and SHA256SUMS.txt..."
cp "$BUILD_DIR/.config" "${OUT_DIR}/kernel-${KVER}-kvm.config"
(
    cd "$OUT_DIR"
    sha256sum \
        "pod-linux612-kvm-1250mhz-75c-boot-signed.img" \
        "pod-linux612-kvm-729mhz-boot-signed.img" \
        "modules-${KVER}-kvm.tar.gz" \
        "kernel-${KVER}-kvm.config" > SHA256SUMS.txt
)

log "Done! Artifacts in $OUT_DIR:"
ls -lh "$OUT_DIR"
