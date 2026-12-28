#!/bin/bash
# descarga las dependencias externas que no van dentro del repo:
#  - ableton link (código fuente, gpl v2+) en Vendor/link
#  - ffmpeg / ffprobe estáticos arm64 en vendor/bin (solo para armar el .dmg)
set -euo pipefail
cd "$(dirname "$0")/.."

LINK_COMMIT="5ba907ae027a8c2ec8824463e37296dcefc5e9be"

if [ ! -d Vendor/link/.git ]; then
  mkdir -p Vendor
  git clone --recursive https://github.com/Ableton/link.git Vendor/link
fi
git -C Vendor/link checkout "$LINK_COMMIT"
git -C Vendor/link submodule update --init --recursive
echo "ableton link listo en Vendor/link (commit $LINK_COMMIT)"
echo "para compilar: swift build -c release"
echo "para armar el .dmg necesitas además ffmpeg y ffprobe estáticos arm64 en vendor/bin (ver README)"
