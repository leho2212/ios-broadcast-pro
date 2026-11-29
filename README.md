# iOS Broadcast Pro

App para iPhone (y iPad) que transmite la cámara y el micrófono a **vMix** u otro receptor por la red:

| Protocolo | Formato | Quién conecta |
|---|---|---|
| **SRT** (Caller, Listener, Rendezvous; cifrado AES opcional) | MPEG-TS con H.264 + AAC | El iPhone llama a vMix, o vMix llama al iPhone |
| **RTSP** (servidor integrado, RTP por TCP o UDP) | H.264 + AAC | vMix se conecta a `rtsp://IP-del-iPhone:8554/live` |
| **RTP + SDP** | H.264 (RFC 6184) + AAC (RFC 3640) | El iPhone envía; vMix abre el archivo `.sdp` |

Las tres salidas pueden funcionar a la vez con un único codificador (H.264 por hardware con VideoToolbox, AAC con AVAudioConverter). Sin NDI.

Es la versión iOS de [android-broadcast-pro](https://github.com/leho2212/android-broadcast-pro): el núcleo de protocolos es una traducción a Swift del mismo diseño.

## Estado

Ver [docs/PLAN_DE_PRUEBAS.md](docs/PLAN_DE_PRUEBAS.md): qué se ha comprobado automáticamente y qué falta comprobar en un iPhone real con vMix.

## Documentación

- [Instalación en el iPhone](docs/INSTALACION.md) (requiere firmar la app con una cuenta de Apple)
- [Manual de uso](docs/MANUAL_USUARIO.md)
- [Configurar vMix](docs/GUIA_VMIX.md)
- [Requisitos de red](docs/REQUISITOS_RED.md)
- [Limitaciones de iOS](docs/LIMITACIONES_IOS.md)
- [Solución de problemas](docs/SOLUCION_ERRORES.md)
- [Arquitectura](docs/ARQUITECTURA.md)
- [Compilar desde el código](docs/COMPILACION.md)
- [Dependencias y licencias](docs/DEPENDENCIAS_Y_LICENCIAS.md)
