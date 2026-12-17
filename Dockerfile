# Multi-stage Dockerfile producing the SP8096-ready One-KVM image:
# - Cross-compiles mofeng-git/ustreamer with patches/ustreamer-uyvy-v4l2m2m.patch
# - Applies patches/kvmd-mouse-coalesce.patch to silentwind0/kvmd:latest
# - Bundles /usr/local/bin/ustreamer-venus and /usr/local/bin/ustreamer-wrapper.sh

FROM --platform=$BUILDPLATFORM debian:bookworm AS ustreamer-builder

ARG DEBIAN_FRONTEND=noninteractive
RUN dpkg --add-architecture arm64 \
    && apt-get update -qq \
    && apt-get install -y -qq --no-install-recommends \
        ca-certificates \
        git \
        make \
        pkg-config \
        gcc-aarch64-linux-gnu \
        libc6-dev-arm64-cross \
        libevent-dev:arm64 \
        libjpeg62-turbo-dev:arm64 \
        libbsd-dev:arm64 \
        libx264-dev:arm64 \
        libavcodec-dev:arm64 \
        libavformat-dev:arm64 \
        libavutil-dev:arm64 \
        libswscale-dev:arm64 \
        libavfilter-dev:arm64 \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /src
COPY patches/ustreamer-uyvy-v4l2m2m.patch /tmp/ustreamer-uyvy-v4l2m2m.patch
RUN git clone --depth 1 https://github.com/mofeng-git/ustreamer.git /src/ustreamer \
    && git -C /src/ustreamer apply /tmp/ustreamer-uyvy-v4l2m2m.patch \
    && make -C /src/ustreamer/src \
        CC=aarch64-linux-gnu-gcc \
        PKG_CONFIG=aarch64-linux-gnu-pkg-config \
        WITH_FFMPEG=1 WITH_SETPROCTITLE=1 WITH_PDEATHSIG=1 WITH_PTHREAD_NP=1 \
        -j"$(nproc)" ustreamer.bin

FROM --platform=$TARGETPLATFORM silentwind0/kvmd:latest

ARG DEBIAN_FRONTEND=noninteractive
COPY patches/kvmd-mouse-coalesce.patch /tmp/kvmd-mouse-coalesce.patch
RUN apt-get update -qq \
    && apt-get install -y -qq --no-install-recommends patch \
    && patch -d / -p1 -i /tmp/kvmd-mouse-coalesce.patch \
    && python -c 'import re; p="/kvmd/init.sh"; s=open(p).read(); old="mv /etc/kvmd_backup/* /etc/kvmd/"; new="{ for _i in /etc/kvmd_backup/*; do _b=$(basename \"$_i\"); mountpoint -q \"/etc/kvmd/$_b\" && continue; rm -rf \"/etc/kvmd/$_b\" && cp -a \"$_i\" \"/etc/kvmd/$_b\"; done; }"; assert old in s; s=s.replace(old, new, 1); s,n=re.subn(r"sed -i [^\n]*?/etc/kvmd/override\.yaml", lambda m: "{ mountpoint -q /etc/kvmd/override.yaml || " + m.group(0) + "; }", s); assert n >= 1; open(p,"w").write(s)' \
    && bash -n /kvmd/init.sh \
    && rm -f /tmp/kvmd-mouse-coalesce.patch \
    && rm -rf /var/lib/apt/lists/*

COPY --from=ustreamer-builder --chmod=0755 /src/ustreamer/src/ustreamer.bin /usr/local/bin/ustreamer-venus
COPY --chmod=0755 scripts/ustreamer-wrapper.sh /usr/local/bin/ustreamer-wrapper.sh
