# Arquitectura

```
Cámara / micrófono (AVFoundation)   Señal de prueba
              │                            │
              └────────────┬───────────────┘
                           ▼
        VideoEncoder (VideoToolbox H.264, sin B-frames)
        AudioEncoder (AVAudioConverter AAC-LC)
                           │  EncodedFrame (Annex B / AAC crudo, reloj común en µs)
                           ▼
                      StreamHub ── pide fotogramas clave al codificador
            ┌──────────────┼──────────────┐
            ▼              ▼              ▼
        SrtOutput      RtspServer     RtpUdpOutput
     (TsMuxer+libsrt) (RTP TCP/UDP)   (RTP + SDP)
```

- `Sources/BroadcastCore`: núcleo en Swift puro (más libsrt). Compila en iOS, macOS y Linux, y se prueba contra FFmpeg sin iPhone.
- `App/Sources`: app SwiftUI (captura, codificadores, interfaz, ajustes).
- Cada salida tiene su propia cola y su hilo: una red lenta no frena al codificador ni a las otras salidas. Si la cola se llena se descartan fotogramas hasta el siguiente fotograma clave.
- El multiplexor MPEG-TS empieza siempre por PAT/PMT y un fotograma IDR, también tras reconectar.
- `RoutePlanner` decide qué avisos de red mostrar (datos móviles, CGNAT, otra subred).
