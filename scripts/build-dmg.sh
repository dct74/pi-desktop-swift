#!/bin/bash
# Builds "Pi Desk.app" and packages it into a dmg for Homebrew/manual install.
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="Pi Desk"
VERSION="$(python3 - <<'PY'
import re
src = open("scripts/build-app.sh").read()
m = re.search(r'VERSION="([^"]+)"', src)
print(m.group(1) if m else "0.1.0")
PY
)"

./scripts/build-app.sh release

# Only the current artifact may sit in build/: stale dmgs from earlier versions used to
# pile up (12 MB per release) and it was never clear which one had shipped.
rm -f build/*.dmg build/*.dmg.sha256

DMG_DIR="build/dmg"
rm -rf "$DMG_DIR"
mkdir -p "$DMG_DIR"
cp -R "build/$APP_NAME.app" "$DMG_DIR/"
ln -sf /Applications "$DMG_DIR/Applications"

OUT="build/Pi.Desk_${VERSION}_aarch64.dmg"
rm -f "$OUT"
hdiutil create -quiet -volname "$APP_NAME" -srcfolder "$DMG_DIR" -ov -format UDZO "$OUT"
shasum -a 256 "$OUT" | awk '{print $1}' > "$OUT.sha256"

echo "==> $OUT"
echo "    sha256: $(cat "$OUT.sha256")"
