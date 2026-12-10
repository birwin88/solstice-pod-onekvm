#!/usr/bin/env bash
# Idempotent installer for Solstice Pod Gen3 (SP8096) One-KVM deployment.
# Run directly on the Pod (Debian 12 arm64) after flashing Mainline Linux 6.12.22.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FORCE_CONFIG=0
SKIP_STORAGE=0

for arg in "$@"; do
    case "$arg" in
        --force-config)
            FORCE_CONFIG=1
            ;;
        --skip-storage)
            SKIP_STORAGE=1
            ;;
        -h|--help)
            echo "Usage: sudo $0 [--force-config] [--skip-storage]"
            echo "  --force-config  Overwrite /opt/solstice-kvm/override.yaml even if it already exists"
            echo "  --skip-storage  Skip userdata -> /srv/data partitioning/Docker symlink migration"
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

if [ "$SKIP_STORAGE" -eq 0 ] && [ -e /dev/disk/by-partlabel/userdata ]; then
    log "2/6 Configuring /srv/data storage on userdata partition..."
    if ! mountpoint -q /srv/data; then
        mkdir -p /srv/data
        if ! blkid -o value -s TYPE /dev/disk/by-partlabel/userdata >/dev/null 2>&1; then
            log "Formatting empty userdata partition as ext4 (POD_DATA)..."
            mkfs.ext4 -F -L POD_DATA /dev/disk/by-partlabel/userdata
        fi
        if ! grep -q '/srv/data' /etc/fstab; then
            echo 'LABEL=POD_DATA /srv/data ext4 defaults,noatime 0 2' >> /etc/fstab
        fi
        mount /srv/data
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

if [ ! -f /opt/solstice-kvm/override.yaml ] || [ "$FORCE_CONFIG" -eq 1 ]; then
    install -m 0644 "$REPO_ROOT/configs/override.yaml" /opt/solstice-kvm/override.yaml
    log "Installed /opt/solstice-kvm/override.yaml"
else
    log "Keeping existing /opt/solstice-kvm/override.yaml (use --force-config to overwrite)"
fi

log "5/6 Enabling solstice-kvm-hdmi.service..."
systemctl daemon-reload
systemctl enable --now solstice-kvm-hdmi.service
systemctl restart solstice-kvm-hdmi.service

if [ ! -s /usr/local/share/sp8096-audio-test-edid.bin ]; then
    echo ""
    echo "WARNING: /usr/local/share/sp8096-audio-test-edid.bin not found."
    echo "         Generate it with Solstice-Pod-Linux/hdmi-id-probe/make-audio-test-edid.py"
    echo "         so TC358840 advertises a 1080p60 EDID to HDMI sources."
    echo ""
fi

log "6/6 Pulling and starting One-KVM container..."
"${COMPOSE_CMD[@]}" -f /opt/solstice-kvm/docker-compose.yml pull
"${COMPOSE_CMD[@]}" -f /opt/solstice-kvm/docker-compose.yml up -d

echo ""
log "Done! Open https://$(hostname -I | awk '{print $1}'):4430 (default user/pass: admin/admin)."
log "Remember to change the default SSH ('pod') and One-KVM ('admin') passwords."
