#!/usr/bin/env bash
# Cross-compile mofeng-git/ustreamer (GPLv3) for ARM64 Debian 12 (bookworm)
# with UYVY input support for SP8096 qcom-camss + One-KVM Direct H.264.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK_DIR="${1:-/tmp/sp8096-ustreamer-build}"
OUT_BIN="${2:-$REPO_ROOT/ustreamer-venus}"

rm -rf "$WORK_DIR"
git clone --depth 1 https://github.com/mofeng-git/ustreamer.git "$WORK_DIR"
git -C "$WORK_DIR" apply "$REPO_ROOT/patches/ustreamer-uyvy-v4l2m2m.patch"

docker run --rm -v "$WORK_DIR:/src" debian:bookworm bash -c '
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
dpkg --add-architecture arm64
apt-get update -qq
apt-get install -y -qq gcc-aarch64-linux-gnu make pkg-config \
  libjpeg62-turbo-dev:arm64 libevent-dev:arm64 libbsd-dev:arm64 libx264-dev:arm64 \
  libavcodec-dev:arm64 libavformat-dev:arm64 libavutil-dev:arm64 libswscale-dev:arm64 libavfilter-dev:arm64 >/dev/null
cd /src
make -C src CC=aarch64-linux-gnu-gcc PKG_CONFIG=aarch64-linux-gnu-pkg-config \
  WITH_FFMPEG=1 WITH_SETPROCTITLE=1 WITH_PDEATHSIG=1 WITH_PTHREAD_NP=1 \
  -j"$(nproc)" ustreamer.bin
'

cp "$WORK_DIR/src/ustreamer.bin" "$OUT_BIN"
chmod 0755 "$OUT_BIN"
echo "Built ARM64 ustreamer binary: $OUT_BIN"
