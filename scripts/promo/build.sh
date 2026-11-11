#!/bin/bash
# Rebuilds docs/media/proxima-promo.{mp4,gif}: voice-over + music, frame render, encode.
# Needs: build/Proxima.app (scripts/build-app.sh), ffmpeg, node 20+, Google Chrome, python3.12.
set -euo pipefail
cd "$(dirname "$0")/../.."
OUT=build/promo; MEDIA=docs/media; mkdir -p "$OUT" "$MEDIA"
PY=build/promo-venv312/bin/python; M=$OUT/models; REL=https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0
[ -x $PY ] || { python3.12 -m venv build/promo-venv312; build/promo-venv312/bin/pip -q install kokoro-onnx soundfile numpy; }
mkdir -p "$M"                                       # Kokoro neural voice, about 340 MB, runs locally
[ -f "$M/kokoro-v1.0.onnx" ] || curl -sSL -o "$M/kokoro-v1.0.onnx" "$REL/kokoro-v1.0.onnx"
[ -f "$M/voices-v1.0.bin" ]  || curl -sSL -o "$M/voices-v1.0.bin"  "$REL/voices-v1.0.bin"
echo "▶︎ App screenshots (demo data)…"
DEMO_HOME=$(mktemp -d); CFFIXED_USER_HOME="$DEMO_HOME" PROXIMA_DEMO_SHOTS="$PWD/$OUT/shots" build/Proxima.app/Contents/MacOS/Proxima >/dev/null 2>&1 || true
echo "▶︎ Voice-over + music…";  $PY scripts/promo/make_audio.py >/dev/null
echo "▶︎ Rendering frames…";    node --experimental-websocket scripts/promo/render.mjs | tail -1
echo "▶︎ Encoding…"
ffmpeg -y -loglevel error -framerate 30 -i "$OUT/frames/f%05d.jpg" -i "$OUT/audio.wav" \
  -c:v libx264 -pix_fmt yuv420p -crf 20 -preset slow -c:a aac -b:a 160k -shortest -movflags +faststart "$MEDIA/proxima-promo.mp4"
ffmpeg -y -loglevel error -i "$MEDIA/proxima-promo.mp4" \
  -vf "fps=${GIF_FPS:-10},scale=${GIF_W:-640}:-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=${GIF_COLORS:-64}:stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=5:diff_mode=rectangle" \
  "$MEDIA/proxima-promo.gif"
ls -lh "$MEDIA"
