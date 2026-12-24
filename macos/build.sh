#!/usr/bin/env bash
# Builds Petal.app for macOS 26 and later into macos/build/.
#
#   macos/build.sh                    a release build, signed with Developer ID Application if available
#   PETAL_SIGN_IDENTITY=<hash> ...    signed with that certificate instead ("-" for ad hoc)
#   PETAL_NOTARIZE=1 ...              notarize and staple the built app (uses PETAL_NOTARY_PROFILE, default "petal",
#                                     or APPLE_NOTARY_KEY_PATH + APPLE_NOTARY_KEY_ID + APPLE_NOTARY_ISSUER_ID)
#   PETAL_ARCHS=arm64 ...             only for these architectures (a personal build: this Mac's own, and quicker)
#
# Releases are signed with Edgetr's Apple Developer ID Application certificate (hardened runtime + secure timestamp)
# and notarized by Apple, so macOS opens downloads cleanly and preserves Accessibility/Screen Recording permissions
# across updates. Locally, this prefers Developer ID Application, falls back to the legacy "Petal (Edgetr)"
# certificate during transition, and signs ad hoc ("-") when neither is installed.
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(cd .. && pwd)"
VERSION="$(cat VERSION)"
if [ -n "${PETAL_SIGN_IDENTITY:-}" ]; then
  IDENTITY="$PETAL_SIGN_IDENTITY"
else
  IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk '/"Developer ID Application:.*\(8QV7CWRK4U\)"/ {print $2; exit}')"
  [ -n "$IDENTITY" ] || IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk '/"Developer ID Application:/ {print $2; exit}')"
  [ -n "$IDENTITY" ] || IDENTITY="$(security find-identity 2>/dev/null | awk '/"Petal \(Edgetr\)"/ {print $2; exit}')"
  IDENTITY="${IDENTITY:--}"
fi
APP="build/Petal.app"

ARCH_FLAGS=()
for arch in ${PETAL_ARCHS:-arm64 x86_64}; do ARCH_FLAGS+=(--arch "$arch"); done

log="$(mktemp)"
if ! swift build -c release "${ARCH_FLAGS[@]}" >"$log" 2>&1; then
  grep -E "error" "$log" || tail -20 "$log"
  rm -f "$log"
  echo "build failed" >&2
  exit 1
fi
grep -E "warning: " "$log" | grep -v x86_64 || true
rm -f "$log"
BIN="$(swift build -c release "${ARCH_FLAGS[@]}" --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"
cp "$BIN/Petal" "$APP/Contents/MacOS/Petal"
# Draws Calendar's and Clock's icons as they are now (LiveIcons).
cp "$BIN/PetalIcons" "$APP/Contents/Helpers/PetalIcons"
# The icon: Assets.car holds every appearance (light, dark, tinted, clear); Petal.icns is the fallback.
cp "$ROOT/brand/macos/Assets.car" "$ROOT/brand/macos/Petal.icns" "$APP/Contents/Resources/"
# Everything in macos/Resources goes into the app as it is: the AI apps' marks (claude.svg, openai.svg); the
# Public Suffix List, which says which names anyone can register under (co.uk, github.io), so the vault fills a login
# only on its own site (VaultSite); the AI's tools, their names, descriptions and input schemas (mcp/tools.json;
# `Petal --mcp` serves them); the person's own changes to Petal's code kept through updates (personal/petal-personal;
# Personal.swift runs it); and Petal's skill for Claude Code and Codex (skill/SKILL.md), which Petal copies into
# their skills folders.
cp -R "$ROOT/macos/Resources/." "$APP/Contents/Resources/"
# Each version's notes (macos/notes/<version>.md, also each release's text), so What's New opens after an update
# with no network (ReleaseNotes reads Resources/notes/).
mkdir -p "$APP/Contents/Resources/notes"
cp "$ROOT"/macos/notes/*.md "$APP/Contents/Resources/notes/"

# The commit it's built from: `petal personal` takes Petal's source from it (a release's tag has the same one).
COMMIT="$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || true)"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>tech.edgetr.petal</string>
  <key>CFBundleName</key><string>Petal</string>
  <key>CFBundleDisplayName</key><string>Petal</string>
  <key>CFBundleExecutable</key><string>Petal</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>PetalSourceCommit</key><string>$COMMIT</string>
  <key>CFBundleIconFile</key><string>Petal</string>
  <key>CFBundleIconName</key><string>Petal</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSUIElement</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHumanReadableCopyright</key><string>Edgetr. MIT License.</string>
  <key>NSServices</key>
  <array>
    <dict>
      <key>NSMenuItem</key><dict><key>default</key><string>Ask Petal AI</string></dict>
      <key>NSMessage</key><string>askPetal</string>
      <key>NSPortName</key><string>Petal</string>
      <key>NSSendTypes</key><array><string>public.utf8-plain-text</string><string>NSStringPboardType</string></array>
      <key>NSRequiredContext</key><dict/>
    </dict>
    <dict>
      <key>NSMenuItem</key><dict><key>default</key><string>Add to Petal AI</string></dict>
      <key>NSMessage</key><string>addToPetal</string>
      <key>NSPortName</key><string>Petal</string>
      <key>NSSendTypes</key><array><string>public.utf8-plain-text</string><string>NSStringPboardType</string></array>
      <key>NSRequiredContext</key><dict/>
    </dict>
  </array>
  <key>UTExportedTypeDeclarations</key>
  <array>
    <dict>
      <key>UTTypeIdentifier</key><string>tech.edgetr.petal.note</string>
      <key>UTTypeDescription</key><string>Petal Note</string>
      <key>UTTypeConformsTo</key><array><string>public.data</string></array>
    </dict>
  </array>
  <key>NSCalendarsWriteOnlyAccessUsageDescription</key><string>When you drop a note on Calendar in the dock, Petal adds it as an event, after asking you.</string>
  <key>NSAppleEventsUsageDescription</key><string>Petal reads which site a browser tab is on, for notes stuck to a tab and for Petal AI. It also shows what's playing in Music and Spotify, and opens and empties the Trash in Finder.</string>
</dict>
</plist>
PLIST

SIGN_FLAGS=(--force --options runtime --sign "$IDENTITY")
IS_DEVELOPER_ID=0
if [ "$IDENTITY" != "-" ]; then
  valid_ids="$(security find-identity -v -p codesigning 2>/dev/null || true)"
  if printf '%s\n' "$valid_ids" | grep -Fq "$IDENTITY"; then
    # Secure timestamp is required by Apple notarization (skipped for ad-hoc or self-signed builds).
    SIGN_FLAGS+=(--timestamp)
    if printf '%s\n' "$valid_ids" | grep -F "$IDENTITY" | grep -q '"Developer ID Application:'; then
      IS_DEVELOPER_ID=1
    fi
  fi
fi

codesign "${SIGN_FLAGS[@]}" --identifier tech.edgetr.petal.icons "$APP/Contents/Helpers/PetalIcons"
codesign "${SIGN_FLAGS[@]}" --entitlements Petal.entitlements "$APP"
codesign --verify --deep --strict "$APP"

NOTARIZED=0
if [ "${PETAL_NOTARIZE:-0}" = "1" ] || [ -n "${PETAL_NOTARY_PROFILE:-}" ]; then
  if [ "$IS_DEVELOPER_ID" != "1" ]; then
    echo "notarization requires a Developer ID Application signing identity (got: $IDENTITY)" >&2
    exit 1
  fi
  notary_zip="$(mktemp -t petal-notarize).zip"
  rm -f "$notary_zip"
  trap 'rm -f "$notary_zip"' EXIT
  ditto -c -k --keepParent "$APP" "$notary_zip"
  if [ -n "${APPLE_NOTARY_KEY_PATH:-}" ] && [ -n "${APPLE_NOTARY_KEY_ID:-}" ] && [ -n "${APPLE_NOTARY_ISSUER_ID:-}" ]; then
    xcrun notarytool submit "$notary_zip" \
      --key "$APPLE_NOTARY_KEY_PATH" \
      --key-id "$APPLE_NOTARY_KEY_ID" \
      --issuer "$APPLE_NOTARY_ISSUER_ID" \
      --wait
  else
    xcrun notarytool submit "$notary_zip" --keychain-profile "${PETAL_NOTARY_PROFILE:-petal}" --wait
  fi
  xcrun stapler staple "$APP"
  xcrun stapler validate "$APP"
  codesign --verify --deep --strict "$APP"
  spctl --assess --type execute --verbose "$APP"
  NOTARIZED=1
fi

summary="$([ "$IDENTITY" = "-" ] && echo "signed ad hoc" || echo "signed by $(codesign -dvv "$APP" 2>&1 | sed -n 's/^Authority=//p' | head -1)")"
[ "$NOTARIZED" = "1" ] && summary="$summary, notarized & stapled"
echo "built $APP $VERSION ($summary)"
