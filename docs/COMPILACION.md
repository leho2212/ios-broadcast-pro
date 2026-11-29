# Compilar desde el código

Requisitos: Mac con Xcode 15 o posterior, [Homebrew](https://brew.sh).

```bash
brew install xcodegen cmake
./ci/build_libsrt_ios.sh      # compila libsrt + mbedTLS para iPhone y simulador (Vendor/srt)
xcodegen generate             # crea BroadcastPro.xcodeproj
open BroadcastPro.xcodeproj
```

## Pruebas del núcleo (Mac o Linux)

```bash
brew install ffmpeg srt pkg-config          # en Linux: apt install ffmpeg libsrt-openssl-dev pkg-config
swift test
```

FFmpeg actúa como receptor (igual que vMix) y se comprueban los códecs, la resolución, el número de
fotogramas, la decodificación sin errores y el desfase entre audio y vídeo.

## Integración continua

`.github/workflows/ios.yml`: pruebas del núcleo en Linux y macOS, compilación del IPA sin firmar y prueba
de extremo a extremo en el simulador (`ci/e2e_simulator.sh`). Los resultados se publican en la rama `resultados-ci`.
