#!/bin/bash
# Draws brand/dmg.html into brand/dmg-background.png (660×400, 1x) and brand/dmg-background@2x.png (1320×800, 2x),
# the Finder window background packaged into Petal-<version>-macos.dmg by macos/dmg.sh.
# Needs a headless Chromium: Playwright's chrome-headless-shell, or any other with CHROME_HEADLESS=<path>.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
chrome="${CHROME_HEADLESS:-$(ls -d "$HOME"/Library/Caches/ms-playwright/chromium_headless_shell-*/chrome-headless-shell-mac-*/chrome-headless-shell 2>/dev/null | tail -1)}"
[ -x "$chrome" ] || { echo "No headless Chromium found. Set CHROME_HEADLESS to one." >&2; exit 1; }
profile="$(mktemp -d)"
trap 'rm -rf "$profile"' EXIT

"$chrome" --headless --disable-gpu --hide-scrollbars --user-data-dir="$profile" --allow-file-access-from-files \
  --force-device-scale-factor=1 --window-size=660,400 --virtual-time-budget=3000 \
  --screenshot="$here/dmg-background.png" "file://$here/dmg.html" 2>/dev/null

"$chrome" --headless --disable-gpu --hide-scrollbars --user-data-dir="$profile" --allow-file-access-from-files \
  --force-device-scale-factor=2 --window-size=660,400 --virtual-time-budget=3000 \
  --screenshot="$here/dmg-background@2x.png" "file://$here/dmg.html" 2>/dev/null

echo "brand/dmg-background.png and brand/dmg-background@2x.png written"
