#!/bin/sh
# Pin HID + main WebSocket to core 0 at high priority (-10)
for pat in "kvmd/main" "kvmd/hid-mouse" "kvmd/hid-keyboard"; do
    for p in $(pgrep -f "$pat" 2>/dev/null); do
        renice -n -10 -p "$p" >/dev/null 2>&1 || true
        taskset -acp 0 "$p" >/dev/null 2>&1 || true
    done
done
# Pin USB OTG (dwc3) and Ethernet IRQs to core 0 when writable
for irq in $(awk '/dwc3|enP2p1s0/ {gsub(/:/,"",$1); print $1}' /proc/interrupts 2>/dev/null); do
    echo 1 > "/proc/irq/${irq}/smp_affinity" 2>/dev/null || true
done
# Pin video streamer + kvmd-media to cores 1-3 at lower priority
for p in $(pgrep -f 'kvmd/streamer: ustreamer|ustreamer-venus' 2>/dev/null); do
    renice -n 10 -p "$p" >/dev/null 2>&1 || true
    taskset -acp 1-3 "$p" >/dev/null 2>&1 || true
done
for p in $(pgrep -f "kvmd.apps.media" 2>/dev/null); do
    renice -n 5 -p "$p" >/dev/null 2>&1 || true
    taskset -acp 1-3 "$p" >/dev/null 2>&1 || true
done
