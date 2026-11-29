# Plan de pruebas

## Comprobado automáticamente (GitHub Actions, 29/11/2026)

| Prueba | Dónde | Resultado |
|---|---|---|
| Núcleo: MPEG-TS válido (188 bytes, PAT/PMT, H.264 1280x720 + AAC 48 kHz, 240 fotogramas, sin errores de decodificación, desfase A/V < 50 ms) | Linux y macOS | Correcto |
| Núcleo: el TS empieza por PAT/PMT e IDR aunque llegue audio antes | Linux y macOS | Correcto |
| Núcleo: RTP + SDP recibido por FFmpeg | Linux y macOS | Correcto |
| Núcleo: servidor RTSP por TCP y por UDP recibido por FFmpeg; ruta incorrecta → 404 | Linux y macOS | Correcto |
| Núcleo: SRT Caller, Listener, cifrado AES-128 y reconexión cuando el receptor aparece después | Linux (FFmpeg con libsrt) | Correcto. En macOS se omiten porque el FFmpeg de Homebrew no incluye SRT |
| Núcleo: avisos de red (datos móviles, VPN, CGNAT, otra subred) | Linux y macOS | Correcto |
| Compilación de la app para iPhone (arm64, iOS 16+) con libsrt + mbedTLS | macOS, Xcode 16.4 | Correcto, IPA sin firmar generado |
| **App real en el simulador de iOS** (iPhone SE 3.ª gen.): señal de prueba → VideoToolbox H.264 + AAC → RTSP TCP, RTSP UDP y SRT Listener, recibidos en el Mac | macOS | Correcto: H.264 1280x720 + AAC, 240 fotogramas en 8 s por RTSP, sin errores de decodificación; fotograma recibido por SRT guardado como imagen |

Los registros, capturas de pantalla y el fotograma recibido de cada ejecución se publican en la rama `resultados-ci`.

## Pendiente de comprobar en un iPhone real

- [ ] Instalación firmada (Sideloadly o Xcode) y permisos de cámara, micrófono y red local.
- [ ] Cámara real: trasera, ultra gran angular, teleobjetivo, frontal; zoom, linterna, bloqueo de enfoque.
- [ ] Micrófono real (en el simulador solo se probó el tono de la señal de prueba).
- [ ] vMix: SRT Caller y Listener, con y sin contraseña; RTSP TCP y UDP; RTP con el archivo SDP.
- [ ] 1080p60 y 4K30 durante 30 minutos: temperatura, fotogramas perdidos, estabilidad.
- [ ] Wi-Fi 5 GHz, Ethernet por adaptador USB-C/Lightning, datos móviles con VPN.
- [ ] Interrupciones: llamada entrante, bloqueo de pantalla, volver a la app (fotograma clave inmediato).
- [ ] Cámara USB en iPad con iPadOS 17.
- [ ] Latencia real de extremo a extremo con vMix.
