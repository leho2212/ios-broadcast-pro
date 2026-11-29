#!/usr/bin/env bash
# Compila libsrt (Haivision SRT) con cifrado mbedTLS para iPhone y para el simulador.
# Resultado en Vendor/srt/: include/ (cabeceras + module.modulemap «CSRT») y <sdk>/lib/*.a
# Licencias: SRT MPL-2.0, mbedTLS Apache-2.0 (ver docs/DEPENDENCIAS_Y_LICENCIAS.md).
set -euo pipefail

SRT_VERSION="${SRT_VERSION:-v1.5.4}"
MBEDTLS_VERSION="${MBEDTLS_VERSION:-v3.6.2}"
DEPLOYMENT_TARGET="${DEPLOYMENT_TARGET:-16.0}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${WORK:-$ROOT/build/libsrt}"
OUT="$ROOT/Vendor/srt"
JOBS="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"

mkdir -p "$WORK"
cd "$WORK"
[ -d mbedtls ] || git clone --depth 1 --recurse-submodules --shallow-submodules -b "$MBEDTLS_VERSION" https://github.com/Mbed-TLS/mbedtls.git mbedtls
[ -d srt ] || git clone --depth 1 -b "$SRT_VERSION" https://github.com/Haivision/srt.git srt

for SDK in iphoneos iphonesimulator; do
  PREFIX="$WORK/install-$SDK"
  COMMON=(-DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$SDK" -DCMAKE_OSX_ARCHITECTURES=arm64
          -DCMAKE_OSX_DEPLOYMENT_TARGET="$DEPLOYMENT_TARGET" -DCMAKE_BUILD_TYPE=Release
          -DCMAKE_INSTALL_PREFIX="$PREFIX" -DCMAKE_POSITION_INDEPENDENT_CODE=ON
          -DCMAKE_POLICY_VERSION_MINIMUM=3.5)

  echo "== mbedTLS $MBEDTLS_VERSION para $SDK"
  cmake -S mbedtls -B "build-mbedtls-$SDK" "${COMMON[@]}" \
        -DENABLE_PROGRAMS=OFF -DENABLE_TESTING=OFF -DMBEDTLS_FATAL_WARNINGS=OFF \
        -DUSE_SHARED_MBEDTLS_LIBRARY=OFF -DUSE_STATIC_MBEDTLS_LIBRARY=ON
  cmake --build "build-mbedtls-$SDK" -j "$JOBS"
  cmake --install "build-mbedtls-$SDK" > /dev/null

  echo "== SRT $SRT_VERSION para $SDK"
  cmake -S srt -B "build-srt-$SDK" "${COMMON[@]}" \
        -DENABLE_APPS=OFF -DENABLE_SHARED=OFF -DENABLE_STATIC=ON -DENABLE_CXX11=ON \
        -DUSE_ENCLIB=mbedtls \
        -DSSL_INCLUDE_DIRS="$PREFIX/include" \
        -DSSL_LIBRARY_DIRS="$PREFIX/lib" \
        -DSSL_LIBRARIES="$PREFIX/lib/libmbedtls.a;$PREFIX/lib/libmbedx509.a;$PREFIX/lib/libmbedcrypto.a"
  cmake --build "build-srt-$SDK" -j "$JOBS"
  cmake --install "build-srt-$SDK" > /dev/null

  mkdir -p "$OUT/$SDK/lib"
  cp "$PREFIX/lib/libsrt.a" "$PREFIX/lib/libmbedtls.a" "$PREFIX/lib/libmbedx509.a" "$PREFIX/lib/libmbedcrypto.a" "$OUT/$SDK/lib/"
  lipo -info "$OUT/$SDK/lib/libsrt.a"
done

mkdir -p "$OUT/include/srt"
cp "$WORK/install-iphoneos/include/srt/"*.h "$OUT/include/srt/"
cat > "$OUT/include/shim.h" <<'H'
#ifndef CSRT_SHIM_H
#define CSRT_SHIM_H
#include "srt/srt.h"
#endif
H
cat > "$OUT/include/module.modulemap" <<'M'
module CSRT {
    header "shim.h"
    link "c++"
    export *
}
M
echo "libsrt listo en $OUT"
