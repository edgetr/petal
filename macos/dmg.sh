#!/usr/bin/env bash
# Packages a built Petal.app into a custom-styled macOS disk image (Petal-<version>-macos.dmg).
#
#   macos/dmg.sh [output.dmg]
#   PETAL_APP=path/to/Petal.app ...   package that app bundle (default: macos/build/Petal.app)
#   PETAL_SIGN_IDENTITY=<hash> ...    sign the DMG with that Developer ID identity ("-" skips signing)
#   PETAL_NOTARIZE=1 ...              notarize and staple the DMG (same env vars as macos/build.sh)
#
# Uses only built-in macOS tools (hdiutil, tiffutil, ditto, codesign, xcrun) and Python 3's standard library
# (macos/dmg-layout.py), so it works identically locally and on headless macOS CI runners without touching Finder.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
VERSION="$(cat "$HERE/VERSION")"
APP="${PETAL_APP:-$HERE/build/Petal.app}"
OUT="${1:-$HERE/build/Petal-$VERSION-macos.dmg}"
VOL_NAME="Petal"

[ -d "$APP" ] || { echo "Petal.app not found at $APP (run macos/build.sh first)" >&2; exit 1; }
[ -f "$ROOT/brand/dmg-background.png" ] && [ -f "$ROOT/brand/dmg-background@2x.png" ] \
  || { echo "DMG background PNGs missing in brand/ (run brand/dmg.sh)" >&2; exit 1; }

tmp="$(mktemp -d)"
mnt=""
cleanup() {
  if [ -n "$mnt" ] && [ -d "$mnt" ]; then
    hdiutil detach "$mnt" >/dev/null 2>&1 || hdiutil detach -force "$mnt" >/dev/null 2>&1 || true
  fi
  rm -rf "$tmp"
}
trap cleanup EXIT

stage="$tmp/stage"
mkdir -p "$stage/.background"
ditto "$APP" "$stage/Petal.app"
ln -s /Applications "$stage/Applications"
tiffutil -cathidpicheck \
  "$ROOT/brand/dmg-background.png" \
  "$ROOT/brand/dmg-background@2x.png" \
  -out "$stage/.background/background.tiff" >/dev/null
cp "$ROOT/brand/macos/Petal.icns" "$stage/.VolumeIcon.icns"

# Give the HFS+ read-write image generous headroom before compressing to UDZO.
app_mb="$(du -sm "$stage" | awk '{print $1}')"
size_mb=$((app_mb + 32))
rw_dmg="$tmp/Petal-rw.dmg"

hdiutil create \
  -srcfolder "$stage" \
  -volname "$VOL_NAME" \
  -fs HFS+ \
  -fsargs "-c c=64,a=16,e=16" \
  -format UDRW \
  -size "${size_mb}m" \
  "$rw_dmg" >/dev/null

mnt="$tmp/mnt"
mkdir -p "$mnt"
hdiutil attach \
  -readwrite \
  -noverify \
  -noautoopen \
  -nobrowse \
  -mountpoint "$mnt" \
  "$rw_dmg" >/dev/null

python3 "$HERE/dmg-layout.py" "$mnt" "$VOL_NAME" ".background/background.tiff"
rm -rf "$mnt/.fseventsd" "$mnt/.Trashes" 2>/dev/null || true
sync

detached=0
for _ in 1 2 3 4 5; do
  if hdiutil detach "$mnt" >/dev/null 2>&1; then
    detached=1
    break
  fi
  sleep 1
done
[ "$detached" = "1" ] || hdiutil detach -force "$mnt" >/dev/null
mnt=""

mkdir -p "$(dirname "$OUT")"
rm -f "$OUT"
hdiutil convert "$rw_dmg" -format UDZO -imagekey zlib-level=9 -o "$OUT" >/dev/null

# Sign the DMG with Developer ID Application when available.
IDENTITY=""
IS_DEVELOPER_ID=0
if [ -n "${PETAL_SIGN_IDENTITY:-}" ]; then
  [ "$PETAL_SIGN_IDENTITY" = "-" ] || IDENTITY="$PETAL_SIGN_IDENTITY"
else
  IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk '/"Developer ID Application:.*\(8QV7CWRK4U\)"/ {print $2; exit}')"
  [ -n "$IDENTITY" ] || IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk '/"Developer ID Application:/ {print $2; exit}')"
fi

if [ -n "$IDENTITY" ]; then
  valid_ids="$(security find-identity -v -p codesigning 2>/dev/null || true)"
  if printf '%s\n' "$valid_ids" | grep -F "$IDENTITY" | grep -q '"Developer ID Application:'; then
    IS_DEVELOPER_ID=1
    codesign --force --timestamp --sign "$IDENTITY" "$OUT"
    codesign --verify --verbose "$OUT"
  fi
fi

NOTARIZED=0
if [ "${PETAL_NOTARIZE:-0}" = "1" ] || [ -n "${PETAL_NOTARY_PROFILE:-}" ]; then
  if [ "$IS_DEVELOPER_ID" != "1" ]; then
    echo "DMG notarization requires a Developer ID Application signing identity" >&2
    exit 1
  fi
  if [ -n "${APPLE_NOTARY_KEY_PATH:-}" ] && [ -n "${APPLE_NOTARY_KEY_ID:-}" ] && [ -n "${APPLE_NOTARY_ISSUER_ID:-}" ]; then
    xcrun notarytool submit "$OUT" \
      --key "$APPLE_NOTARY_KEY_PATH" \
      --key-id "$APPLE_NOTARY_KEY_ID" \
      --issuer "$APPLE_NOTARY_ISSUER_ID" \
      --wait
  else
    xcrun notarytool submit "$OUT" --keychain-profile "${PETAL_NOTARY_PROFILE:-petal}" --wait
  fi
  xcrun stapler staple "$OUT"
  xcrun stapler validate "$OUT"
  spctl --assess --type open --context context:primary-signature --verbose "$OUT"
  NOTARIZED=1
fi

summary="$([ "$IS_DEVELOPER_ID" = "1" ] && echo "signed by $(codesign -dvv "$OUT" 2>&1 | sed -n 's/^Authority=//p' | head -1)" || echo "unsigned")"
[ "$NOTARIZED" = "1" ] && summary="$summary, notarized & stapled"
echo "built $OUT $VERSION ($summary)"
