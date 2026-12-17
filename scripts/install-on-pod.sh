#!/usr/bin/env bash
# Idempotent installer for Solstice Pod Gen3 (SP8096) One-KVM deployment.
# Run directly on the Pod (Debian 12 arm64) after flashing Mainline Linux 6.12.22.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FORCE_CONFIG=0
FORCE_MAC=0
SKIP_STORAGE=0
SKIP_PREFLIGHT=0
SKIP_MAC=0

for arg in "$@"; do
    case "$arg" in
        --force-config)
            FORCE_CONFIG=1
            ;;
        --force-mac)
            FORCE_MAC=1
            ;;
        --skip-storage)
            SKIP_STORAGE=1
            ;;
        --skip-preflight)
            SKIP_PREFLIGHT=1
            ;;
        --skip-mac)
            SKIP_MAC=1
            ;;
        -h|--help)
            echo "Usage: sudo $0 [--force-config] [--force-mac] [--skip-storage] [--skip-preflight] [--skip-mac]"
            echo "  --force-config    Overwrite /opt/solstice-kvm/override.yaml even if it already exists"
            echo "  --force-mac       Re-write /etc/systemd/network/10-sp8096-eth-mac.link (e.g. switch to factory /persist/eth.txt MAC)"
            echo "  --skip-storage    Skip userdata -> /srv/data partitioning/Docker symlink migration"
            echo "  --skip-preflight  Skip pre-flight kernel/device checks"
            echo "  --skip-mac        Skip writing persistent AR8151 Ethernet MAC (.link) file"
            exit 0
            ;;
        *)
            echo "Unknown option: $arg" >&2
            exit 1
            ;;
    esac
done

if [ "$(id -u)" -ne 0 ]; then
    echo "Please run as root (e.g. sudo $0)" >&2
    exit 1
fi

ARCH="$(uname -m)"
if [ "$ARCH" != "aarch64" ]; then
    echo "Error: expected aarch64 host (Solstice Pod Gen3), got $ARCH" >&2
    exit 1
fi

log() {
    echo "[solstice-kvm-install] $*"
}

preflight_checks() {
    log "0/6 Running pre-flight checks..."
    local warns=0
    local f vname camss_dev="" tc_subdev="" venus_dev=""
    local udc_func="" kcfg="" kcfg_gserial="" kcfg_hid="" kcfg_ms=""

    for f in /sys/class/video4linux/video*/name; do
        [ -r "$f" ] || continue
        vname=$(cat "$f" 2>/dev/null || true)
        case "$vname" in
            msm_vfe*)
                [ -z "$camss_dev" ] && camss_dev=$(basename "$(dirname "$f")")
                ;;
            qcom-venus-encoder)
                [ -z "$venus_dev" ] && venus_dev=$(basename "$(dirname "$f")")
                ;;
        esac
    done

    for f in /sys/class/video4linux/v4l-subdev*/name; do
        [ -r "$f" ] || continue
        vname=$(cat "$f" 2>/dev/null || true)
        case "$vname" in
            tc358840*)
                [ -z "$tc_subdev" ] && tc_subdev=$(basename "$(dirname "$f")")
                ;;
        esac
    done

    if [ -n "$camss_dev" ] && [ -n "$tc_subdev" ]; then
        log "  [OK]   /dev/$camss_dev + /dev/$tc_subdev (qcom-camss + TC358840 HDMI-IN)"
    elif [ -n "$camss_dev" ]; then
        log "  [WARN] TC358840 subdev missing — include bridge-diagnostic.dtsi + CONFIG_VIDEO_TC358840 (README Step 2)"
        warns=$((warns + 1))
    else
        log "  [WARN] qcom-camss HDMI capture missing — stock Solstice-Pod-Linux lacks qcom-camss/tc358840; build & flash the Step 2 KVM kernel in solstice-pod-onekvm README"
        warns=$((warns + 1))
    fi

    if [ -n "$venus_dev" ] && [ -n "$camss_dev" ]; then
        log "  [OK]   /dev/$venus_dev (qcom-venus-encoder hardware H.264)"
    elif [ -n "$venus_dev" ]; then
        log "  [WARN] qcom-venus-encoder is at /dev/$venus_dev, but qcom-camss is missing (stock kernel also lacks patches/kernel-venus-h264-3xx-guard.patch — README Step 2)"
        warns=$((warns + 1))
    else
        log "  [WARN] qcom-venus-encoder missing — enable CONFIG_VIDEO_QCOM_VENUS + patches/kernel-venus-h264-3xx-guard.patch (ustreamer will fall back to software libx264)"
        warns=$((warns + 1))
    fi

    if [ -r /sys/class/udc/7600000.usb/function ]; then
        udc_func=$(cat /sys/class/udc/7600000.usb/function 2>/dev/null || true)
    fi
    if [ -r /proc/config.gz ]; then
        kcfg=$(zcat /proc/config.gz 2>/dev/null || true)
        kcfg_gserial=$(printf '%s\n' "$kcfg" | grep -E '^CONFIG_USB_G_SERIAL=' | tail -n1 | cut -d= -f2 || true)
        kcfg_hid=$(printf '%s\n' "$kcfg" | grep -E '^CONFIG_USB_CONFIGFS_F_HID=' | tail -n1 | cut -d= -f2 || true)
        kcfg_ms=$(printf '%s\n' "$kcfg" | grep -E '^CONFIG_USB_CONFIGFS_MASS_STORAGE=' | tail -n1 | cut -d= -f2 || true)
    fi

    if [ "$udc_func" = "g_serial" ] || [ "$kcfg_gserial" = "y" ]; then
        log "  [WARN] 7600000.usb is claimed by g_serial (stock kernel) — disable CONFIG_USB_G_SERIAL and enable CONFIG_USB_CONFIGFS_F_HID=y + CONFIG_USB_CONFIGFS_MASS_STORAGE=y (README Step 2; kvmd cannot start USB OTG until the Step 2 KVM kernel is flashed)"
        warns=$((warns + 1))
    elif { mountpoint -q /sys/kernel/config 2>/dev/null || [ -d /sys/kernel/config/usb_gadget ]; } \
         && { [ -z "$kcfg" ] || { { [ "$kcfg_hid" = "y" ] || [ "$kcfg_hid" = "m" ]; } && { [ "$kcfg_ms" = "y" ] || [ "$kcfg_ms" = "m" ]; }; }; }; then
        log "  [OK]   /sys/kernel/config/usb_gadget + 7600000.usb ready (HID + Mass Storage)"
    else
        log "  [WARN] USB gadget configfs/f_hid incomplete — disable CONFIG_USB_G_SERIAL and enable CONFIG_USB_CONFIGFS=y, CONFIG_USB_CONFIGFS_F_HID=y, CONFIG_USB_CONFIGFS_MASS_STORAGE=y (README Step 2)"
        warns=$((warns + 1))
    fi

    if [ -s /usr/local/share/sp8096-audio-test-edid.bin ]; then
        log "  [OK]   /usr/local/share/sp8096-audio-test-edid.bin (1080p60 EDID)"
    else
        log "  [INFO] /usr/local/share/sp8096-audio-test-edid.bin missing — will be installed automatically in Step 4"
    fi

    if [ "$warns" -gt 0 ]; then
        log "Pre-flight completed with $warns warning(s); continuing installation..."
    fi
}

if [ "$SKIP_PREFLIGHT" -eq 0 ]; then
    preflight_checks
fi

log "1/6 Installing required host packages..."
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq v4l-utils i2c-tools curl ca-certificates >/dev/null

if ! command -v docker >/dev/null 2>&1; then
    log "Installing Docker Engine + Compose plugin..."
    curl -fsSL https://get.docker.com | sh
fi

COMPOSE_CMD=()
if docker compose version >/dev/null 2>&1; then
    COMPOSE_CMD=(docker compose)
elif command -v docker-compose >/dev/null 2>&1; then
    COMPOSE_CMD=(docker-compose)
else
    apt-get install -y -qq docker-compose-plugin >/dev/null 2>&1 || apt-get install -y -qq docker-compose >/dev/null
    if docker compose version >/dev/null 2>&1; then
        COMPOSE_CMD=(docker compose)
    else
        COMPOSE_CMD=(docker-compose)
    fi
fi

ensure_srv_data_fstab() {
    local fstab_line="/dev/disk/by-partlabel/userdata /srv/data ext4 defaults,noatime,nofail,x-systemd.device-timeout=5s 0 0"
    if grep -Fxq "$fstab_line" /etc/fstab; then
        return 0
    fi
    if grep -qE '^(LABEL=POD_DATA|/dev/disk/by-partlabel/userdata)[[:space:]]+/srv/data[[:space:]]' /etc/fstab; then
        sed -i -E "s|^(LABEL=POD_DATA\|/dev/disk/by-partlabel/userdata)[[:space:]]+/srv/data[[:space:]].*|$fstab_line|" /etc/fstab
        systemctl daemon-reload
    elif ! grep -qE '[[:space:]]/srv/data[[:space:]]' /etc/fstab; then
        printf '%s\n' "$fstab_line" >> /etc/fstab
        systemctl daemon-reload
    fi
}

if [ "$SKIP_STORAGE" -eq 0 ] && [ -e /dev/disk/by-partlabel/userdata ]; then
    log "2/6 Configuring /srv/data storage on userdata partition..."
    if ! mountpoint -q /srv/data; then
        mkdir -p /srv/data
        UD_DEV="/dev/disk/by-partlabel/userdata"
        UD_TYPE="$(blkid -o value -s TYPE "$UD_DEV" 2>/dev/null || true)"
        if [ -z "$UD_TYPE" ]; then
            log "Formatting empty userdata partition as ext4 (POD_DATA)..."
            mkfs.ext4 -F -L POD_DATA "$UD_DEV"
            udevadm settle 2>/dev/null || true
            UD_TYPE="ext4"
        elif [ "$UD_TYPE" != "ext4" ]; then
            log "ERROR: $UD_DEV has unexpected filesystem type '$UD_TYPE' (expected ext4 or blank)."
            log "  If it only contains old Android/stock data you do not need, format it first with:"
            log "    sudo mkfs.ext4 -F -L POD_DATA $UD_DEV"
            log "  Or re-run this installer with --skip-storage."
            exit 1
        fi
        ensure_srv_data_fstab
        if ! mount /srv/data; then
            log "ERROR: Failed to mount $UD_DEV at /srv/data (it may contain encrypted or corrupt old Android userdata)."
            log "  If you do not need the existing data on userdata, format it cleanly with:"
            log "    sudo mkfs.ext4 -F -L POD_DATA $UD_DEV"
            log "  Then re-run: sudo $0"
            exit 1
        fi
    else
        ensure_srv_data_fstab
    fi

    # Migrate /var/lib/docker and /var/lib/containerd onto /srv/data if not already symlinked
    if [ ! -L /var/lib/docker ] || [ ! -L /var/lib/containerd ]; then
        systemctl stop docker containerd 2>/dev/null || true
        mkdir -p /srv/data/docker /srv/data/containerd /srv/data/isos
        if [ -d /var/lib/docker ] && [ ! -L /var/lib/docker ]; then
            cp -a /var/lib/docker/. /srv/data/docker/ 2>/dev/null || true
            rm -rf /var/lib/docker
        fi
        if [ -d /var/lib/containerd ] && [ ! -L /var/lib/containerd ]; then
            cp -a /var/lib/containerd/. /srv/data/containerd/ 2>/dev/null || true
            rm -rf /var/lib/containerd
        fi
        ln -sfn /srv/data/docker /var/lib/docker
        ln -sfn /srv/data/containerd /var/lib/containerd
        systemctl start containerd docker
    fi
else
    log "2/6 Skipping userdata storage migration."
fi

log "3/6 Ensuring CPU clocks stay unlocked (disabling sp8096-cpufreq-cap.service if present)..."
if systemctl list-unit-files sp8096-cpufreq-cap.service >/dev/null 2>&1; then
    systemctl disable --now sp8096-cpufreq-cap.service >/dev/null 2>&1 || true
fi

log "4/6 Installing host scripts, systemd unit, and compose config..."
mkdir -p /opt/solstice-kvm /run/solstice-kvm
if [ -d /srv/data/isos ]; then
    ln -sfn /srv/data/isos /opt/solstice-kvm/isos
else
    mkdir -p /opt/solstice-kvm/isos
fi

install -m 0755 "$REPO_ROOT/scripts/hdmi-watch.sh" /opt/solstice-kvm/hdmi-watch.sh
install -m 0755 "$REPO_ROOT/scripts/tune-priorities.sh" /opt/solstice-kvm/tune-priorities.sh
install -m 0644 "$REPO_ROOT/configs/docker-compose.yml" /opt/solstice-kvm/docker-compose.yml
install -m 0644 "$REPO_ROOT/systemd/solstice-kvm-hdmi.service" /etc/systemd/system/solstice-kvm-hdmi.service

if [ ! -s /usr/local/share/sp8096-audio-test-edid.bin ]; then
    mkdir -p /usr/local/share
    # Anonymous 1080p60 + stereo LPCM test EDID (identical to Solstice-Pod-Linux/hdmi-id-probe/make-audio-test-edid.py)
    base64 -d <<'EOF' > /usr/local/share/sp8096-audio-test-edid.bin
AP///////wAN5JaAAAAAAAEkAQOAAAB4Bu6Ro1RMmSYPUFQAAAABAQEBAQEBAQEB
AQEBAQEBAjqAGHE4LUBYLEUAAAAAAAAeAAAA/ABTUDgwOTYgVEVTVAogAAAA/QAy
Sx5VEQAKICAgICAgAAAAEAAAAAAAAAAAAAAAAAAAAeoCAxjBQhABIwkHB4MBAABl
AwwAEADiAEoCOoAYcTgtQFgsRQAAAAAAAB4AAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAkA==
EOF
    chmod 0644 /usr/local/share/sp8096-audio-test-edid.bin
    log "Installed 1080p60 EDID at /usr/local/share/sp8096-audio-test-edid.bin"
fi

if [ ! -f /opt/solstice-kvm/override.yaml ] || [ "$FORCE_CONFIG" -eq 1 ]; then
    install -m 0644 "$REPO_ROOT/configs/override.yaml" /opt/solstice-kvm/override.yaml
    log "Installed /opt/solstice-kvm/override.yaml"
else
    log "Keeping existing /opt/solstice-kvm/override.yaml (use --force-config to overwrite)"
fi

read_persist_factory_mac() {
    local persist_dev="/dev/disk/by-partlabel/persist"
    local mnt="" mac=""
    [ -b "$persist_dev" ] || return 1
    mnt="$(mktemp -d)" || return 1
    if mount -t ext4 -o ro,noload "$persist_dev" "$mnt" 2>/dev/null || mount -o ro "$persist_dev" "$mnt" 2>/dev/null; then
        if [ -r "$mnt/eth.txt" ]; then
            mac="$(tr -d '[:space:]' < "$mnt/eth.txt" | tr '[:upper:]' '[:lower:]')"
        fi
        umount "$mnt" 2>/dev/null || true
    fi
    rmdir "$mnt" 2>/dev/null || true
    if echo "$mac" | grep -Eq '^[0-9a-f]{2}(:[0-9a-f]{2}){5}$' \
        && [ "$mac" != "00:00:00:00:00:00" ] \
        && [ "$mac" != "ff:ff:ff:ff:ff:ff" ]; then
        printf '%s\n' "$mac"
        return 0
    fi
    return 1
}

log "5/6 Configuring persistent AR8151 MAC and enabling solstice-kvm-hdmi.service..."
NEW_MAC_PINNED=""
if [ "$SKIP_MAC" -eq 0 ]; then
    MAC_LINK="/etc/systemd/network/10-sp8096-eth-mac.link"
    if [ ! -f "$MAC_LINK" ] || [ "$FORCE_MAC" -eq 1 ]; then
        PIN_MAC=""
        MAC_SRC=""
        PIN_MAC="$(read_persist_factory_mac || true)"
        if [ -n "$PIN_MAC" ]; then
            MAC_SRC="factory /persist/eth.txt"
        else
            SEED=""
            if [ -r /sys/devices/soc0/serial_number ]; then
                SEED=$(tr -d '[:space:]' < /sys/devices/soc0/serial_number)
            elif [ -r /etc/machine-id ]; then
                SEED=$(tr -d '[:space:]' < /etc/machine-id)
            fi
            if [ -n "$SEED" ]; then
                HEX=$(printf '%s' "$SEED" | sha256sum | cut -c1-10)
                PIN_MAC=$(printf '02:%s:%s:%s:%s:%s' \
                    "$(printf '%s' "$HEX" | cut -c1-2)" \
                    "$(printf '%s' "$HEX" | cut -c3-4)" \
                    "$(printf '%s' "$HEX" | cut -c5-6)" \
                    "$(printf '%s' "$HEX" | cut -c7-8)" \
                    "$(printf '%s' "$HEX" | cut -c9-10)")
                MAC_SRC="deterministic SoC serial"
            fi
        fi
        if [ -n "$PIN_MAC" ]; then
            mkdir -p /etc/systemd/network
            cat > "$MAC_LINK" <<EOF
[Match]
Driver=atl1c

[Link]
NamePolicy=keep kernel database onboard slot path
MACAddress=$PIN_MAC
EOF
            chmod 0644 "$MAC_LINK"
            NEW_MAC_PINNED="$PIN_MAC"
            log "Pinned AR8151 MAC ($PIN_MAC from $MAC_SRC) in $MAC_LINK (takes effect on next reboot)"
        else
            log "WARNING: Could not read /persist/eth.txt, SoC serial_number, or machine-id; skipping MAC pinning."
        fi
    else
        if ! grep -q '^NamePolicy=' "$MAC_LINK"; then
            if grep -q '^\[Link\]' "$MAC_LINK"; then
                sed -i '/^\[Link\]/a NamePolicy=keep kernel database onboard slot path' "$MAC_LINK"
            else
                printf '\n[Link]\nNamePolicy=keep kernel database onboard slot path\n' >> "$MAC_LINK"
            fi
            log "Updated $MAC_LINK with NamePolicy while preserving pinned MAC"
        else
            log "Keeping existing persistent MAC config: $MAC_LINK"
        fi
    fi
fi

cat > /etc/sysctl.d/99-solstice-kvm-udp.conf <<'EOF'
# Larger UDP socket buffers for 12-20 Mbps 1080p60 WebRTC (Janus) IDR bursts
net.core.rmem_default = 4194304
net.core.rmem_max = 4194304
net.core.wmem_default = 4194304
net.core.wmem_max = 4194304
EOF
chmod 0644 /etc/sysctl.d/99-solstice-kvm-udp.conf
if [ -x /lib/systemd/systemd-sysctl ]; then
    /lib/systemd/systemd-sysctl /etc/sysctl.d/99-solstice-kvm-udp.conf || true
elif [ -x /usr/lib/systemd/systemd-sysctl ]; then
    /usr/lib/systemd/systemd-sysctl /etc/sysctl.d/99-solstice-kvm-udp.conf || true
fi
for k in rmem_default rmem_max wmem_default wmem_max; do
    if [ -w "/proc/sys/net/core/$k" ] && [ "$(cat "/proc/sys/net/core/$k")" != "4194304" ]; then
        echo 4194304 > "/proc/sys/net/core/$k" 2>/dev/null || true
    fi
done

systemctl daemon-reload
systemctl enable --now solstice-kvm-hdmi.service
systemctl restart solstice-kvm-hdmi.service

log "6/6 Pulling and starting One-KVM container..."
"${COMPOSE_CMD[@]}" -f /opt/solstice-kvm/docker-compose.yml pull
KVMD_DATA_SRC="$(docker inspect kvmd --format '{{range .Mounts}}{{if eq .Destination "/etc/kvmd"}}{{.Source}}{{end}}{{end}}' 2>/dev/null || true)"
if [ -n "$KVMD_DATA_SRC" ] && [ ! -f "$KVMD_DATA_SRC/.init_flag" ]; then
    log "Resetting incomplete kvmd-data volume before container start..."
    "${COMPOSE_CMD[@]}" -f /opt/solstice-kvm/docker-compose.yml down -v || true
fi
"${COMPOSE_CMD[@]}" -f /opt/solstice-kvm/docker-compose.yml up -d

echo ""
log "Done! Open https://$(hostname -I | awk '{print $1}'):4430 (default user/pass: admin/admin)."
if [ -n "$NEW_MAC_PINNED" ]; then
    log "Note: Pinned Ethernet MAC ($NEW_MAC_PINNED) takes effect after reboot — the Pod's DHCP IP may change."
fi
log "Remember to change the default SSH ('pod') and One-KVM ('admin') passwords."
