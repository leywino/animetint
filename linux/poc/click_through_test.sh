#!/bin/bash
# Proves the overlay does not intercept pointer input.
#
# `wev` prints every input event its surface receives. We move the pointer over
# it, first without the overlay (baseline), then with the overlay covering the
# whole output. If the overlay swallowed input, the layer surface would take the
# pointer and wev would stop reporting motion.
set -u

BIN="${BIN:-./target/release/animetint-poc}"
LOG=/tmp/wev.log
: > "$LOG"

pkill -x wev >/dev/null 2>&1
# wev block-buffers when stdout is a pipe/file; force line buffering so the
# events are readable while it is still running.
stdbuf -oL -eL wev > "$LOG" 2>&1 &
WEV_PID=$!
sleep 1.2

geom=$(hyprctl clients -j | jq -r '.[] | select((.class // "") | test("wev"; "i")) | "\(.at[0]) \(.at[1]) \(.size[0]) \(.size[1])"' | head -1)
if [ -z "$geom" ]; then
  echo "FAIL: no wev window found"
  kill $WEV_PID 2>/dev/null
  exit 1
fi
set -- $geom
X=$(( $1 + $3 / 2 ))
Y=$(( $1 + 0 ))
X=$(( $1 + $3 / 2 ))
Y=$(( $2 + $4 / 2 ))
echo "wev_geometry=at:$1,$2 size:$3,$4 centre:$X,$Y"

count_pointer() { grep -c "pointer" "$LOG" 2>/dev/null | head -1; }

hyprctl dispatch "hl.dsp.cursor.move({ x = $X, y = $((Y - 40)) })" >/dev/null 2>&1
sleep 0.4
BEFORE=$(count_pointer)
hyprctl dispatch "hl.dsp.cursor.move({ x = $X, y = $Y })" >/dev/null 2>&1
sleep 0.4
AFTER=$(count_pointer)
echo "baseline_pointer_events_before=$BEFORE after=$AFTER"

rm -f /tmp/ready-click
"$BIN" --seconds 12 --stats --ready-file /tmp/ready-click --tint-intensity 0.3 --noise 0.1 --vignette 0.3 \
  > /tmp/poc-click.log 2>&1 &
POC_PID=$!
for _ in $(seq 1 100); do [ -f /tmp/ready-click ] && break; sleep 0.1; done
sleep 0.5

ACTIVE=$(hyprctl activewindow -j | jq -r '.class // "none"')
echo "active_window_with_overlay=$ACTIVE"

PRE=$(count_pointer)
hyprctl dispatch "hl.dsp.cursor.move({ x = $((X + 20)), y = $((Y + 15)) })" >/dev/null 2>&1
sleep 0.4
hyprctl dispatch "hl.dsp.cursor.move({ x = $((X - 20)), y = $((Y - 15)) })" >/dev/null 2>&1
sleep 0.4
POST=$(count_pointer)
echo "with_overlay_pointer_events_before=$PRE after=$POST"

if [ "$POST" -gt "$PRE" ]; then
  echo "CLICK_THROUGH=PASS (pointer events reached wev under the overlay)"
else
  echo "CLICK_THROUGH=FAIL (no pointer events reached wev under the overlay)"
fi

grep RESULT /tmp/poc-click.log || true
kill $WEV_PID 2>/dev/null
wait $POC_PID 2>/dev/null
