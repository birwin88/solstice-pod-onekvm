#!/bin/bash
# Solstice Pod Gen3 (SP8096) HDMI-IN (TC358840 + qcom-camss) Hotplug Watcher & Self-Healer
set -u

EDID_FILE="/usr/local/share/sp8096-audio-test-edid.bin"
READY_FILE="/run/solstice-kvm/.hdmi-ready"
MEDIA_DEV="/dev/media0"
VIDEO_DEV="/dev/video0"

log() {
    echo "[solstice-kvm-hdmi] $(date +%H:%M:%S) $*"
}

disable_venus_autosuspend() {
    # Prevent qcom-venus (c00000.video-codec*) from runtime-PM autosuspending after 2s idle,
    # which locks up APQ8096 when VIDIOC_STREAMOFF runs during ustreamer teardown.
    local d v
    for d in /sys/bus/platform/devices/*venus* /sys/bus/platform/devices/*video-codec*; do
        if [ -e "$d/power/control" ]; then
            echo on > "$d/power/control" 2>/dev/null || true
        fi
    done
    for v in /sys/class/video4linux/video*; do
        [ -r "$v/name" ] || continue
        case "$(cat "$v/name" 2>/dev/null || true)" in
            qcom-venus*)
                for d in "$v/device" "$v/device/.."; do
                    [ -e "$d/power/control" ] && echo on > "$d/power/control" 2>/dev/null || true
                done
                ;;
        esac
    done
}

set_cpu_governor() {
    local gov="$1"
    local f cur
    for f in /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor \
             /sys/devices/system/cpu/cpu2/cpufreq/scaling_governor; do
        if [ -w "$f" ]; then
            cur=$(cat "$f" 2>/dev/null || true)
            if [ "$cur" != "$gov" ]; then
                echo "$gov" > "$f" 2>/dev/null || true
            fi
        fi
    done
}

streamer_pids() {
    pgrep -f 'kvmd/streamer: ustreamer|ustreamer-venus' 2>/dev/null || true
}

streamer_active() {
    [ -n "$(streamer_pids)" ]
}

stop_streamer() {
    rm -f "$READY_FILE"
    set_cpu_governor schedutil
    local pids
    pids=$(streamer_pids)
    if [ -n "$pids" ]; then
        kill -TERM $pids 2>/dev/null || true
        for _ in 1 2 3 4 5 6 7 8 9 10; do
            streamer_active || break
            sleep 0.2
        done
        pids=$(streamer_pids)
        [ -n "$pids" ] && kill -KILL $pids 2>/dev/null || true
    fi
}

find_subdev() {
    media-ctl -d "$MEDIA_DEV" -e "tc358840 4-000f" 2>/dev/null || true
}

recover_cci() {
    log "CCI/TC358840 unhealthy — reloading qcom_camss/tc358840/i2c_qcom_cci..."
    stop_streamer
    sleep 0.5
    modprobe -r qcom_camss tc358840 i2c_qcom_cci 2>/dev/null || true
    sleep 1
    modprobe i2c_qcom_cci || true
    modprobe tc358840 || true
    modprobe qcom_camss || true
        /opt/solstice-kvm/tune-priorities.sh
    sleep 2
}

load_edid() {
    local sub="$1"
    if [ -f "$EDID_FILE" ]; then
        if v4l2-ctl -d "$sub" --set-edid="file=${EDID_FILE},format=raw" >/dev/null 2>&1; then
            log "Loaded EDID: $EDID_FILE"
            return 0
        fi
    fi
    return 1
}

configure_pipeline() {
    local sub="$1"
    local w="$2"
    local h="$3"
    disable_venus_autosuspend
    log "Configuring qcom-camss pipeline for ${w}x${h} UYVY..."
    v4l2-ctl -d "$sub" --set-dv-bt-timings query >/dev/null 2>&1 || true
    media-ctl -d "$MEDIA_DEV" -r >/dev/null 2>&1 || true
    media-ctl -d "$MEDIA_DEV" -l '"tc358840 4-000f":0->"msm_csiphy0":0[1]'
    media-ctl -d "$MEDIA_DEV" -l '"msm_csiphy0":1->"msm_csid0":0[1]'
    media-ctl -d "$MEDIA_DEV" -l '"msm_csid0":1->"msm_ispif0":0[1]'
    media-ctl -d "$MEDIA_DEV" -l '"msm_ispif0":1->"msm_vfe0_rdi0":0[1]'
    media-ctl -d "$MEDIA_DEV" -V "\"tc358840 4-000f\":0[fmt:UYVY8_1X16/${w}x${h} field:none]"
    media-ctl -d "$MEDIA_DEV" -V "\"msm_csiphy0\":0[fmt:UYVY8_1X16/${w}x${h} field:none]"
    media-ctl -d "$MEDIA_DEV" -V "\"msm_csid0\":0[fmt:UYVY8_1X16/${w}x${h} field:none]"
    media-ctl -d "$MEDIA_DEV" -V "\"msm_ispif0\":0[fmt:UYVY8_1X16/${w}x${h} field:none]"
    media-ctl -d "$MEDIA_DEV" -V "\"msm_vfe0_rdi0\":0[fmt:UYVY8_1X16/${w}x${h} field:none]"
    v4l2-ctl -d "$VIDEO_DEV" --set-fmt-video="width=${w},height=${h},pixelformat=UYVY" >/dev/null 2>&1
    mkdir -p "$(dirname "$READY_FILE")"
    printf '%sx%s\n' "$w" "$h" > "${READY_FILE}.tmp"
    chmod 0666 "${READY_FILE}.tmp"
    mv -f "${READY_FILE}.tmp" "$READY_FILE"
    set_cpu_governor performance
    log "Pipeline active: ${w}x${h} UYVY on $VIDEO_DEV (ready file published)"
}

trap 'stop_streamer; exit 0' TERM INT HUP

disable_venus_autosuspend
stop_streamer
EDID_LOADED=0
FAIL_COUNT=0

while true; do
    # While ready file is present AND ustreamer is actively running, DO NOT touch I2C!
    if [ -s "$READY_FILE" ] && streamer_active; then
        set_cpu_governor performance
        /opt/solstice-kvm/tune-priorities.sh
        sleep 2
        continue
    fi

    # If ready file was present but ustreamer exited (signal lost / timeout), clear ready file
    if [ -s "$READY_FILE" ] && ! streamer_active; then
        # Give wrapper up to 5s to spawn ustreamer right after we published .hdmi-ready
        for _ in 1 2 3 4 5; do
            sleep 1
            streamer_active && break
        done
        if streamer_active; then
            continue
        fi
        log "ustreamer not running — re-checking HDMI signal lock"
        rm -f "$READY_FILE"
        set_cpu_governor schedutil
    fi

    # Safety guard: never probe TC358840 over I2C or reset media-ctl while streamer is running
    if streamer_active; then
        /opt/solstice-kvm/tune-priorities.sh
        sleep 2
        continue
    fi

    SUBDEV=$(find_subdev)
    if [ -z "$SUBDEV" ] || [ ! -e "$SUBDEV" ]; then
        log "Waiting for TC358840 subdev..."
        set_cpu_governor schedutil
        /opt/solstice-kvm/tune-priorities.sh
        sleep 2
        continue
    fi

    TIMINGS=$(v4l2-ctl -d "$SUBDEV" --query-dv-timings 2>&1)
    RC=$?

    if [ $RC -eq 0 ]; then
        FAIL_COUNT=0
        W=$(printf '%s\n' "$TIMINGS" | awk '/Active width:/ {print $3; exit}')
        H=$(printf '%s\n' "$TIMINGS" | awk '/Active height:/ {print $3; exit}')
        if [ -n "$W" ] && [ -n "$H" ] && [ "$W" -ge 320 ] && [ "$H" -ge 240 ]; then
            # 1.5s HDMI stability debounce: avoid configuring qcom-camss mid-handshake on laptop wake
            sleep 1.5
            TIMINGS2=$(v4l2-ctl -d "$SUBDEV" --query-dv-timings 2>&1)
            RC2=$?
            W2=$(printf '%s\n' "$TIMINGS2" | awk '/Active width:/ {print $3; exit}')
            H2=$(printf '%s\n' "$TIMINGS2" | awk '/Active height:/ {print $3; exit}')
            if [ $RC2 -eq 0 ] && [ "$W2" = "$W" ] && [ "$H2" = "$H" ]; then
                log "HDMI signal locked: ${W}x${H}"
                configure_pipeline "$SUBDEV" "$W" "$H"
                sleep 5
                continue
            fi
        fi
    else
        FAIL_COUNT=$((FAIL_COUNT + 1))
        set_cpu_governor schedutil
        if [ $EDID_LOADED -eq 0 ] || [ $((FAIL_COUNT % 5)) -eq 1 ]; then
            STATUS=$(v4l2-ctl -d "$SUBDEV" --log-status 2>&1 || true)
            if printf '%s\n' "$STATUS" | grep -q "Chip ID: 0x00"; then
                recover_cci
                EDID_LOADED=0
                FAIL_COUNT=0
                continue
            fi
            if [ $EDID_LOADED -eq 0 ] \
                || printf '%s\n' "$STATUS" | grep -Fq "Number of EDID blocks: 0" \
                || (printf '%s\n' "$STATUS" | grep -Fq "Cable detected (+5V power): yes" \
                    && printf '%s\n' "$STATUS" | grep -Fq "Hotplug enabled: no"); then
                if load_edid "$SUBDEV"; then
                    EDID_LOADED=1
        /opt/solstice-kvm/tune-priorities.sh
                    sleep 2
                    continue
                fi
            fi
        fi
    fi

    sleep 1.5
done
