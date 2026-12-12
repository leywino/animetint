#!/bin/bash
# Verifies the overlay's tint/vignette maths against a known backdrop.
# Temporarily sets a solid grey wallpaper on an empty workspace, screenshots
# with and without the overlay, then restores the user's wallpaper and workspace.
set -u

WALL="/home/leywin/Pictures/wallpapers/Lofi - Chill Room2.jpeg"
BIN="${BIN:-./target/release/animetint-poc}"
WS=$(hyprctl activeworkspace -j | jq -r .id)

dispatch() { hyprctl dispatch "$1" >/dev/null 2>&1; }

restore() {
  swww img "$WALL" --transition-type none >/dev/null 2>&1
  dispatch "hl.dsp.focus({ workspace = \"$WS\" })"
  echo "restored wallpaper and workspace $WS"
}
trap restore EXIT

magick -size 2560x1440 xc:'#808080' /tmp/gray.png || exit 1
swww img /tmp/gray.png --transition-type none >/dev/null 2>&1
sleep 1
dispatch 'hl.dsp.focus({ workspace = "20" })'
sleep 1

NOW=$(hyprctl activeworkspace -j | jq -r .id)
echo "workspace_now=$NOW"
grim -o HDMI-A-1 /tmp/base.png || exit 1

sample() { # file x y
  magick "$1" -crop 40x40+"$2"+"$3" +repage -format \
    '%[fx:round(mean.r*255)],%[fx:round(mean.g*255)],%[fx:round(mean.b*255)]' info:
}

echo "base_center=$(sample /tmp/base.png 1260 700)"
echo "base_corner=$(sample /tmp/base.png 40 40)"

rm -f /tmp/ready-pixel
"$BIN" --seconds 5 --stats --ready-file /tmp/ready-pixel \
  --tint-intensity 0.15 --noise 0.08 --vignette 0.2 > /tmp/poc-pixel.log 2>&1 &
PID=$!
for _ in $(seq 1 100); do [ -f /tmp/ready-pixel ] && break; sleep 0.1; done
grim -o HDMI-A-1 /tmp/with.png
wait $PID || true

echo "with_center=$(sample /tmp/with.png 1260 700)"
echo "with_corner=$(sample /tmp/with.png 40 40)"
grep RESULT /tmp/poc-pixel.log || true
