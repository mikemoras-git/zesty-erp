#!/bin/bash
# Builds the downloadable desktop package: ETF-Portfolio-Desktop.zip
# (Windows installer + Mac app). Usage: local/build-desktop.sh [output-folder]
set -euo pipefail
SRC="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$(mkdir -p "${1:-$SRC/dist}" && cd "${1:-$SRC/dist}" && pwd)"
PKG="$OUT/ETF-Portfolio-Desktop"
rm -rf "$PKG" "$OUT/ETF-Portfolio-Desktop.zip"

# Windows: installer + app files
W="$PKG/windows-files"
mkdir -p "$W/local" "$W/vendor"
cp "$SRC"/{index.html,app.js,style.css,icon.png,icon.ico} "$W/"
cp "$SRC/vendor/chart.umd.js" "$W/vendor/"
cp "$SRC"/local/{local-server.ps1,launch.ps1,windows-install.ps1,windows-uninstall.ps1} "$W/local/"
printf '@echo off\r\ntitle Install ETF Portfolio\r\npowershell -NoProfile -ExecutionPolicy Bypass -File "%%~dp0windows-files\\local\\windows-install.ps1"\r\npause\r\n' > "$PKG/Install on Windows.bat"

# Mac: self-contained .app (drag to Applications)
C="$PKG/ETF Portfolio.app/Contents"
mkdir -p "$C/MacOS" "$C/Resources/app/local" "$C/Resources/app/vendor"
cp "$SRC/local/mac/Info.plist" "$C/"
cp "$SRC/local/mac/launcher.sh" "$C/MacOS/ETF Portfolio" && chmod 755 "$C/MacOS/ETF Portfolio"
cp "$SRC/local/mac/icon.icns" "$C/Resources/icon.icns"
cp "$SRC"/{index.html,app.js,style.css,icon.png} "$C/Resources/app/"
cp "$SRC/vendor/chart.umd.js" "$C/Resources/app/vendor/"
cp "$SRC/local/local-server.py" "$C/Resources/app/local/" && chmod 755 "$C/Resources/app/local/local-server.py"

cp "$SRC/local/DESKTOP-README.txt" "$PKG/READ ME FIRST.txt"
(cd "$OUT" && zip -rqX ETF-Portfolio-Desktop.zip ETF-Portfolio-Desktop)
echo "$OUT/ETF-Portfolio-Desktop.zip"
