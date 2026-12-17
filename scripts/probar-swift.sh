#!/usr/bin/env bash
# Compila y corre ios/Pruebas/main.swift con la lógica pura de la cámara.
# Usa swiftc si está instalado (Mac con Xcode o Linux con Swift); si no, la
# imagen oficial de Swift en Docker.
set -euo pipefail
cd "$(dirname "$0")/.."
FUENTES="ios/Quanto/Camara/EtiquetasVivo.swift ios/Quanto/Camara/Cuadrilatero.swift ios/Quanto/Camara/CalidadCuadro.swift ios/Pruebas/main.swift"
SALIDA="${TMPDIR:-/tmp}/quanto-pruebas-swift"
if command -v swiftc >/dev/null 2>&1; then
  swiftc -swift-version 5 -O $FUENTES -o "$SALIDA" && "$SALIDA"
elif command -v docker >/dev/null 2>&1; then
  docker run --rm -v "$PWD":/src -w /src swift:6.0-noble \
    bash -c "swiftc -swift-version 5 -O $FUENTES -o /tmp/p && /tmp/p"
else
  echo "Sin swiftc ni Docker: se omiten las pruebas de Swift." >&2
fi
