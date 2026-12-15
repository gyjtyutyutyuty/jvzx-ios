#!/usr/bin/env bash
# Compila el motor (sin interfaz) y ejecuta el arnés de pruebas completo:
# lectura de bundles, LZMA, exportación en los cinco modos, reapertura,
# edición por volcado e integridad.
set -euo pipefail
cd "$(dirname "$0")/.."

WORK="${JVZX_TEST_DIR:-/tmp/jt}"
mkdir -p "$WORK"

echo "== Fixtures (oráculo independiente en Python) =="
JVZX_TEST_DIR="$WORK" python3 Tools/gen_fixtures.py

echo "== Compilando el motor =="
swiftc -O -o /tmp/jvzx-engine-tests \
    JVZX/Core/*.swift JVZX/Unity/*.swift Tests/EngineCLI/*.swift

echo "== Ejecutando las pruebas =="
JVZX_TEST_DIR="$WORK" /tmp/jvzx-engine-tests
