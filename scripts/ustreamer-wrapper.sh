#!/bin/sh
READY_FILE="/etc/kvmd/.hdmi-ready"
CHILD=""
cleanup() {
    [ -n "$CHILD" ] && kill -TERM "$CHILD" 2>/dev/null || true
    exit 0
}
trap cleanup TERM INT HUP

while [ ! -s "$READY_FILE" ]; do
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

nice -n 10 taskset -c 1-3 /etc/kvmd/ustreamer-venus "$@" --device-timeout=3 &
CHILD=$!
wait "$CHILD"
RC=$?
# Signal lost or capture ended — clear ready flag so host watcher re-verifies lock before restart
rm -f "$READY_FILE" 2>/dev/null || true
exit "$RC"
