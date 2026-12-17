#!/bin/sh
READY_FILE="/run/solstice-kvm/.hdmi-ready"
[ -e "$READY_FILE" ] || [ ! -e "/etc/kvmd/.hdmi-ready" ] || READY_FILE="/etc/kvmd/.hdmi-ready"

USTREAMER_BIN="/usr/local/bin/ustreamer-venus"
[ -x "$USTREAMER_BIN" ] || USTREAMER_BIN="/etc/kvmd/ustreamer-venus"

PARENT_PID="$PPID"
STOPPED=0
CHILD=""

forward_usr2() {
    kill -USR2 "$PARENT_PID" 2>/dev/null || true
}

cleanup() {
    STOPPED=1
    if [ -n "$CHILD" ]; then
        kill -TERM "$CHILD" 2>/dev/null || true
        while kill -0 "$CHILD" 2>/dev/null; do
            wait "$CHILD" 2>/dev/null || true
        done
    fi
    exit 0
}

trap forward_usr2 USR2
trap cleanup TERM INT HUP

while [ ! -s "$READY_FILE" ]; do
    [ -s "/run/solstice-kvm/.hdmi-ready" ] && READY_FILE="/run/solstice-kvm/.hdmi-ready"
    [ -s "/etc/kvmd/.hdmi-ready" ] && [ ! -s "/run/solstice-kvm/.hdmi-ready" ] && READY_FILE="/etc/kvmd/.hdmi-ready"
    sleep 1 &
    wait $! || true
    [ "$STOPPED" -eq 1 ] && exit 0
done

RES=$(cat "$READY_FILE" 2>/dev/null | tr -d '[:space:]')
[ -n "$RES" ] || RES="1920x1080"

# Rewrite --resolution and drop --persistent
for arg in "$@"; do
    case "$arg" in
        --resolution=*)
            set -- "$@" "--resolution=${RES}"
            ;;
        --persistent)
            ;;
        *)
            set -- "$@" "$arg"
            ;;
    esac
    shift
done

nice -n 10 taskset -c 1-3 "$USTREAMER_BIN" "$@" --device-timeout=3 --exit-on-device-error &
CHILD=$!

RC=0
while :; do
    wait "$CHILD"
    RC=$?
    kill -0 "$CHILD" 2>/dev/null || break
done

# Signal lost or capture ended — clear ready flag only on unexpected exit so host watcher re-verifies lock
if [ "$STOPPED" -eq 0 ]; then
    rm -f "$READY_FILE" 2>/dev/null || true
fi
exit "$RC"
