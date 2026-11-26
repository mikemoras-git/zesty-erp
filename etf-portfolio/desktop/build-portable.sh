#!/bin/bash
# Builds the portable Windows app: <output>/ETF-Portfolio-Portable.zip
# Needs the Mono C# compiler (apt install mono-mcs), curl and unzip. Usage: desktop/build-portable.sh [output-folder]
set -euo pipefail
SRC="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$(mkdir -p "${1:-$SRC/dist}" && cd "${1:-$SRC/dist}" && pwd)"
PKG="$OUT/ETF Portfolio"
rm -rf "$PKG" "$OUT/ETF-Portfolio-Portable.zip"
mkdir -p "$PKG/app/vendor"
cp "$SRC"/{index.html,app.js,style.css,icon.png} "$PKG/app/"
cp "$SRC/vendor/chart.umd.js" "$PKG/app/vendor/"
# Compile against the official .NET Framework 4.5 reference assemblies (not Mono's own
# libraries, which contain newer methods that Windows' .NET Framework doesn't have).
REF="${NETFX_REF_DIR:-}"
if [ -z "$REF" ]; then
  CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/etf-portfolio/netfx45"
  if [ ! -f "$CACHE/build/.NETFramework/v4.5/mscorlib.dll" ]; then
    mkdir -p "$CACHE"
    curl -sSL -o "$CACHE/refs.nupkg" \
      https://api.nuget.org/v3-flatcontainer/microsoft.netframework.referenceassemblies.net45/1.0.3/microsoft.netframework.referenceassemblies.net45.1.0.3.nupkg
    (cd "$CACHE" && unzip -q -o refs.nupkg)
  fi
  REF="$CACHE/build/.NETFramework/v4.5"
fi
mcs -nologo -noconfig -nostdlib -target:winexe -platform:anycpu -optimize+ -win32icon:"$SRC/icon.ico" \
    -r:"$REF/mscorlib.dll" -r:"$REF/System.dll" -r:"$REF/System.Core.dll" \
    -out:"$PKG/ETF Portfolio.exe" "$SRC/desktop/EtfPortfolio.cs"
sed 's/$/\r/' "$SRC/desktop/READ-ME.txt" > "$PKG/READ ME.txt"   # Windows line endings
(cd "$OUT" && zip -rqX ETF-Portfolio-Portable.zip "ETF Portfolio")
echo "$OUT/ETF-Portfolio-Portable.zip"
