#!/bin/bash
# Los textos de la app y su traducción (Resources/Localizable.xcstrings).
# Uso: scripts/textos.sh           -> agrega al catálogo los textos nuevos y dice qué falta
#      scripts/textos.sh --check   -> no toca nada; falla si falta algo (lo corre el CI)
# El compilador dice qué textos son traducibles. Los que parecen texto y no lo son tienen que pasar por
# String(localized:) o estar en scripts/textos-fijos.txt, si no se muestran (o si son del formato de otro programa).
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=.build/textos
mkdir -p "$OUT/datos"
swift build --force-resolved-versions --scratch-path "$OUT/build" \
  -Xswiftc -emit-localized-strings -Xswiftc -emit-localized-strings-path -Xswiftc "$PWD/$OUT/datos" >"$OUT/build.log" 2>&1 \
  || { grep -E 'error:' "$OUT/build.log" | sort -u | head -40 >&2; exit 1; }
python3 -I scripts/textos.py "$OUT/datos" "$@"
