#!/usr/bin/env bash
# Prueba de extremo a extremo en el simulador de iOS: la app real (codificador VideoToolbox,
# AAC, servidor RTSP y SRT) transmite la señal de prueba y FFmpeg la recibe en el Mac.
# Uso: ci/e2e_simulator.sh <ruta a BroadcastPro.app (compilación para simulador)>
set -uo pipefail
APP="$1"
OUT="${OUT:-e2e}"
mkdir -p "$OUT"
SUMMARY="$OUT/RESUMEN.txt"
: > "$SUMMARY"
say() { echo "$*" | tee -a "$SUMMARY"; }
fail=0
TIMEOUT="$(command -v timeout || command -v gtimeout || true)"
to() { if [ -n "$TIMEOUT" ]; then "$TIMEOUT" -k 5 "$@"; else shift; "$@"; fi; }

DEVICE_ID="$(xcrun simctl list devices available -j | python3 -c '
import json,sys
d=json.load(sys.stdin)["devices"]
c=[x for k,v in d.items() if "iOS" in k for x in v if x["name"].startswith("iPhone")]
print(c[-1]["udid"] if c else "")')"
[ -n "$DEVICE_ID" ] || { say "ERROR: no hay simuladores de iPhone"; exit 1; }
say "Simulador: $(xcrun simctl list devices | grep "$DEVICE_ID" | sed 's/^ *//')"
xcrun simctl boot "$DEVICE_ID" 2>/dev/null || true
xcrun simctl bootstatus "$DEVICE_ID" -b
xcrun simctl install "$DEVICE_ID" "$APP"

RTSP_PORT=8554
SRT_PORT=9000
xcrun simctl launch --terminate-running-process "$DEVICE_ID" com.broadcastpro.ios \
  -BPAutostart YES -BPTestPattern YES -BPOutputs rtsp,srt -BPSrtMode listener -BPSrtPort $SRT_PORT \
  -BPResolution 1280x720 > "$OUT/launch.txt" 2>&1
say "App lanzada: $(cat "$OUT/launch.txt")"
sleep 6
xcrun simctl io "$DEVICE_ID" screenshot "$OUT/pantalla.png" >/dev/null 2>&1 || true

probe() {
  local f="$1" name="$2"
  if [ ! -s "$f" ]; then say "[$name] FALLO: no se recibió nada"; fail=1; return; fi
  local streams vframes aframes errors
  streams="$(ffprobe -v error -show_entries stream=index,codec_name,width,height,sample_rate,channels -of compact "$f" | sort -u)"
  vframes="$(ffprobe -v error -select_streams v:0 -count_packets -show_entries stream=nb_read_packets -of csv=p=0 "$f" | head -1)"
  aframes="$(ffprobe -v error -select_streams a:0 -count_packets -show_entries stream=nb_read_packets -of csv=p=0 "$f" | head -1)"
  errors="$(ffmpeg -v error -i "$f" -f null - 2>&1 | head -5)"
  say "[$name] pistas:"; echo "$streams" | sed 's/^/    /' | tee -a "$SUMMARY"
  say "[$name] vídeo=$vframes paquetes, audio=$aframes paquetes, errores de decodificación: ${errors:-ninguno}"
  if ! echo "$streams" | grep -q "codec_name=h264.*width=1280.*height=720"; then say "[$name] FALLO: falta H.264 1280x720"; fail=1; fi
  if ! echo "$streams" | grep -q "codec_name=aac"; then say "[$name] FALLO: falta audio AAC"; fail=1; fi
  if [ "${vframes:-0}" -lt 120 ]; then say "[$name] FALLO: menos de 120 fotogramas"; fail=1; fi
  if [ -n "$errors" ]; then say "[$name] AVISO: el decodificador informó errores"; fi
}

to 30 ffmpeg -nostdin -y -v warning -rtsp_transport tcp -i "rtsp://127.0.0.1:$RTSP_PORT/live" -t 8 -c copy "$OUT/rtsp_tcp.mkv" > "$OUT/ffmpeg_rtsp_tcp.log" 2>&1
probe "$OUT/rtsp_tcp.mkv" "RTSP/TCP"
to 30 ffmpeg -nostdin -y -v warning -rtsp_transport udp -i "rtsp://127.0.0.1:$RTSP_PORT/live" -t 8 -c copy "$OUT/rtsp_udp.mkv" > "$OUT/ffmpeg_rtsp_udp.log" 2>&1
probe "$OUT/rtsp_udp.mkv" "RTSP/UDP"
if ffmpeg -hide_banner -protocols 2>/dev/null | grep -qx ' *srt'; then
  say "Receptor SRT: FFmpeg"
  to 30 ffmpeg -nostdin -y -v warning -i "srt://127.0.0.1:$SRT_PORT?mode=caller&latency=120000" -t 8 -c copy "$OUT/srt.ts" > "$OUT/ffmpeg_srt.log" 2>&1
else
  # El FFmpeg de Homebrew puede venir sin SRT: se recibe con srt-live-transmit (libsrt oficial).
  say "Receptor SRT: srt-live-transmit (este FFmpeg no incluye SRT)"
  to 12 srt-live-transmit -q "srt://127.0.0.1:$SRT_PORT?mode=caller&latency=120" file://con > "$OUT/srt.ts" 2> "$OUT/ffmpeg_srt.log"
fi
probe "$OUT/srt.ts" "SRT (iPhone Listener)"

ffmpeg -nostdin -y -v error -ss 4 -i "$OUT/srt.ts" -frames:v 1 "$OUT/fotograma_srt.png" 2>/dev/null || true
xcrun simctl io "$DEVICE_ID" screenshot "$OUT/pantalla_final.png" >/dev/null 2>&1 || true
xcrun simctl spawn "$DEVICE_ID" log show --last 3m --predicate 'subsystem == "com.broadcastpro.ios"' --style compact > "$OUT/registro_app.txt" 2>&1 || true
xcrun simctl terminate "$DEVICE_ID" com.broadcastpro.ios || true

if [ $fail -eq 0 ]; then say "RESULTADO: correcto"; else say "RESULTADO: con fallos"; fi
exit $fail
