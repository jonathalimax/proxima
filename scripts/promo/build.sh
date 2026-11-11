#!/bin/bash
# Rebuilds docs/media/proxima-promo.{mp4,gif}: voice-over + music, frame render, encode.
# Needs: macOS `say`, ffmpeg, node 20+, Google Chrome, python3 (numpy is installed into build/promo-venv).
set -euo pipefail
cd "$(dirname "$0")/../.."
OUT=build/promo; MEDIA=docs/media; mkdir -p "$OUT" "$MEDIA"
[ -x build/promo-venv/bin/python ] || { python3 -m venv build/promo-venv; build/promo-venv/bin/pip -q install numpy; }
echo "▶︎ Voice-over + music…";  build/promo-venv/bin/python scripts/promo/make_audio.py >/dev/null
echo "▶︎ Rendering frames…";    node --experimental-websocket scripts/promo/render.mjs | tail -1
echo "▶︎ Encoding…"
ffmpeg -y -loglevel error -framerate 30 -i "$OUT/frames/f%05d.jpg" -i "$OUT/audio.wav" \
  -c:v libx264 -pix_fmt yuv420p -crf 20 -preset slow -c:a aac -b:a 160k -shortest -movflags +faststart "$MEDIA/proxima-promo.mp4"
ffmpeg -y -loglevel error -i "$MEDIA/proxima-promo.mp4" \
  -vf "fps=${GIF_FPS:-10},scale=${GIF_W:-760}:-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=${GIF_COLORS:-96}:stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=5:diff_mode=rectangle" \
  "$MEDIA/proxima-promo.gif"
ls -lh "$MEDIA"
