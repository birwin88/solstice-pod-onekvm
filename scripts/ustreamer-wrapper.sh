#!/bin/sh
READY_FILE="/run/solstice-kvm/.hdmi-ready"
[ -e "$READY_FILE" ] || [ ! -e "/etc/kvmd/.hdmi-ready" ] || READY_FILE="/etc/kvmd/.hdmi-ready"

USTREAMER_BIN="/usr/local/bin/ustreamer-venus"
[ -x "$USTREAMER_BIN" ] || USTREAMER_BIN="/etc/kvmd/ustreamer-venus"

CHILD=""
cleanup() {
    [ -n "$CHILD" ] && kill -TERM "$CHILD" 2>/dev/null || true
    exit 0
}
trap cleanup TERM INT HUP

while [ ! -s "$READY_FILE" ]; do
    [ -s "/run/solstice-kvm/.hdmi-ready" ] && READY_FILE="/run/solstice-kvm/.hdmi-ready"
    [ -s "/etc/kvmd/.hdmi-ready" ] && [ ! -s "/run/solstice-kvm/.hdmi-ready" ] && READY_FILE="/etc/kvmd/.hdmi-ready"
    sleep 1 &
    wait $! || exit 0
done

RES=$(cat "$READY_FILE" 2>/dev/null | tr -d '[:space:]')
[ -n "$RES" ] || RES="1920x1080"

# Rewrite --resolution and drop --persistent
for arg in "$@"; do
    case "$arg" in
        --resolution=*)
            set -- "$@" "--resolution=${RES}"
            ;;
        --persistent|--exit-on-parent-death)
            ;;
        *)
            set -- "$@" "$arg"
            ;;
    esac
    shift
done

nice -n 10 taskset -c 1-3 "$USTREAMER_BIN" "$@" --device-timeout=3 --exit-on-device-error &
CHILD=$!
wait "$CHILD"
RC=$?
# Signal lost or capture ended — clear ready flag so host watcher re-verifies lock before restart
rm -f "$READY_FILE" 2>/dev/null || true
exit "$RC"
