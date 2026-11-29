# Dependencias y licencias

| Componente | Uso | Licencia |
|---|---|---|
| [SRT (Haivision)](https://github.com/Haivision/srt) v1.5.4 | Transporte SRT | MPL-2.0 |
| [Mbed TLS](https://github.com/Mbed-TLS/mbedtls) v3.6.2 | Cifrado AES de SRT | Apache-2.0 |
| Frameworks de Apple (AVFoundation, VideoToolbox, SwiftUI) | Captura, codificación e interfaz | Parte de iOS |
| FFmpeg | Solo en las pruebas (receptor); no se incluye en la app | LGPL/GPL |

SRT y Mbed TLS se compilan desde su código fuente oficial (`ci/build_libsrt_ios.sh`) y se enlazan de forma
estática. Al distribuir la app hay que incluir sus avisos de licencia; MPL-2.0 exige ofrecer el código de
SRT (enlace al repositorio oficial y a la versión usada).

MPEG-TS, RTP, RTSP y SDP están implementados en este repositorio (Swift).
