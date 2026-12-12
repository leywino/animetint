#!/bin/bash
# Does the overlay stay above a fullscreen window, and does it still let input
# through? Uses wev as a fullscreen client (its surface is a flat dark canvas,
# which makes the tint easy to measure).
set -u

BIN="${BIN:-./target/release/animetint-poc}"
LOG=/tmp/wev-fs.log
: > "$LOG"

pkill -x wev >/dev/null 2>&1
stdbuf -oL -eL wev > "$LOG" 2>&1 &
WEV_PID=$!
sleep 1.2

hyprctl dispatch 'hl.dsp.window.fullscreen({ action = "set" })' >/dev/null 2>&1
sleep 0.8
echo "client_geometry=$(hyprctl clients -j | jq -r '.[] | select((.class // "") | test("wev"; "i")) | "\(.at[0]),\(.at[1]) \(.size[0])x\(.size[1]) fullscreen=\(.fullscreen)"' | head -1)"

grim -o HDMI-A-1 /tmp/fs-base.png
sample() { magick "$1" -crop 40x40+1260+700 +repage -format '%[fx:round(mean.r*255)],%[fx:round(mean.g*255)],%[fx:round(mean.b*255)]' info:; }
echo "fullscreen_base_center=$(sample /tmp/fs-base.png)"

rm -f /tmp/ready-fs
"$BIN" --seconds 6 --stats --ready-file /tmp/ready-fs --tint-intensity 0.3 --noise 0.0 --vignette 0.0 \
  > /tmp/poc-fs.log 2>&1 &
POC_PID=$!
for _ in $(seq 1 100); do [ -f /tmp/ready-fs ] && break; sleep 0.1; done
sleep 0.4

echo "layers_during_fullscreen:"
hyprctl layers | sed -n '/Layer level 3/,$p' | head -4
grim -o HDMI-A-1 /tmp/fs-with.png
echo "fullscreen_with_center=$(sample /tmp/fs-with.png)"

PRE=$(grep -c "pointer" "$LOG" | head -1)
hyprctl dispatch 'hl.dsp.cursor.move({ x = 1290, y = 720 })' >/dev/null 2>&1
sleep 0.3
hyprctl dispatch 'hl.dsp.cursor.move({ x = 1270, y = 700 })' >/dev/null 2>&1
sleep 0.3
POST=$(grep -c "pointer" "$LOG" | head -1)
echo "fullscreen_pointer_events_before=$PRE after=$POST"

grep RESULT /tmp/poc-fs.log || true
hyprctl dispatch 'hl.dsp.window.fullscreen({ action = "unset" })' >/dev/null 2>&1
kill $WEV_PID 2>/dev/null
wait $POC_PID 2>/dev/null
