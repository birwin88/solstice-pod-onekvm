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

stop_streamer() {
    rm -f "$READY_FILE"
    if pgrep -f 'ustreamer-venus' >/dev/null 2>&1; then
        pkill -TERM -f 'ustreamer-venus' 2>/dev/null || true
        for _ in 1 2 3 4 5; do
            pgrep -f 'ustreamer-venus' >/dev/null 2>&1 || break
            sleep 0.2
        done
        pkill -KILL -f 'ustreamer-venus' 2>/dev/null || true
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
    log "Pipeline active: ${w}x${h} UYVY on $VIDEO_DEV (ready file published)"
}

trap 'stop_streamer; exit 0' TERM INT HUP

stop_streamer
EDID_LOADED=0
FAIL_COUNT=0

while true; do
    # While ready file is present AND ustreamer is actively running, DO NOT touch I2C!
    if [ -s "$READY_FILE" ] && pgrep -f 'ustreamer-venus' >/dev/null 2>&1; then
        /opt/solstice-kvm/tune-priorities.sh
        sleep 2
        continue
    fi

    # If ready file was present but ustreamer exited (signal lost / timeout), clear ready file
    if [ -s "$READY_FILE" ] && ! pgrep -f 'ustreamer-venus' >/dev/null 2>&1; then
        # Give wrapper 3s to spawn ustreamer right after we published .hdmi-ready
        sleep 3
        if pgrep -f 'ustreamer-venus' >/dev/null 2>&1; then
            continue
        fi
        log "ustreamer not running — re-checking HDMI signal lock"
        rm -f "$READY_FILE"
    fi

    SUBDEV=$(find_subdev)
    if [ -z "$SUBDEV" ] || [ ! -e "$SUBDEV" ]; then
        log "Waiting for TC358840 subdev..."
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
            log "HDMI signal locked: ${W}x${H}"
            configure_pipeline "$SUBDEV" "$W" "$H"
            sleep 3
            continue
        fi
    else
        FAIL_COUNT=$((FAIL_COUNT + 1))
        if [ $EDID_LOADED -eq 0 ] || [ $((FAIL_COUNT % 5)) -eq 1 ]; then
            STATUS=$(v4l2-ctl -d "$SUBDEV" --log-status 2>&1 || true)
            if printf '%s\n' "$STATUS" | grep -q "Chip ID: 0x00"; then
                recover_cci
                EDID_LOADED=0
                FAIL_COUNT=0
                continue
            fi
            if [ $EDID_LOADED -eq 0 ] || printf '%s\n' "$STATUS" | grep -q "Number of EDID blocks: 0"; then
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
