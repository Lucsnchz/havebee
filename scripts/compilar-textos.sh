#!/bin/bash
# Los textos de la app, listos para macOS: en.lproj y es.lproj dentro de la carpeta que le pases.
# Uso: scripts/compilar-textos.sh <Contents/Resources>
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="${1:?Indicá la carpeta de recursos}"
mkdir -p "$OUT/es.lproj" "$OUT/en.lproj"
for catalog in Localizable InfoPlist; do
  xcrun xcstringstool compile "Resources/$catalog.xcstrings" --output-directory "$OUT"
done
# El español está en el código, pero tiene que estar acá también: lo que macOS no encuentra en la carpeta de un
# idioma lo busca en la de inglés, y una Mac en español vería la app en inglés.
python3 -I - "$OUT" <<'PY'
import json, plistlib, sys
catalog = json.load(open("Resources/Localizable.xcstrings"))["strings"]
spanish = {key: key for key in catalog if key}
plistlib.dump(spanish, open(sys.argv[1] + "/es.lproj/Localizable.strings", "wb"))
PY
