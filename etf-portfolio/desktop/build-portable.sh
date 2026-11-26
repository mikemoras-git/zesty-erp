#!/bin/bash
# Builds the portable Windows app: <output>/ETF-Portfolio-Portable.zip
# Needs the Mono C# compiler (apt install mono-mcs). Usage: desktop/build-portable.sh [output-folder]
set -euo pipefail
SRC="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$(mkdir -p "${1:-$SRC/dist}" && cd "${1:-$SRC/dist}" && pwd)"
PKG="$OUT/ETF Portfolio"
rm -rf "$PKG" "$OUT/ETF-Portfolio-Portable.zip"
mkdir -p "$PKG/app/vendor"
cp "$SRC"/{index.html,app.js,style.css,icon.png} "$PKG/app/"
cp "$SRC/vendor/chart.umd.js" "$PKG/app/vendor/"
mcs -nologo -target:winexe -platform:anycpu -optimize+ -win32icon:"$SRC/icon.ico" \
    -r:System.dll -out:"$PKG/ETF Portfolio.exe" "$SRC/desktop/EtfPortfolio.cs"
sed 's/$/\r/' "$SRC/desktop/READ-ME.txt" > "$PKG/READ ME.txt"   # Windows line endings
(cd "$OUT" && zip -rqX ETF-Portfolio-Portable.zip "ETF Portfolio")
echo "$OUT/ETF-Portfolio-Portable.zip"
