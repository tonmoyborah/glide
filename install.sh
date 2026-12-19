#!/bin/zsh
# Builds Glide from source and installs it to ~/Applications.
#   git clone <repo> && cd glide && ./install.sh
set -euo pipefail
cd "$(dirname "$0")"

./build.sh

DEST="$HOME/Applications/Glide.app"
mkdir -p "$HOME/Applications"
pkill -x Glide 2>/dev/null && sleep 0.5 || true
rm -rf "$DEST"
cp -R build/Glide.app "$DEST"
echo "✓ Installed to $DEST"

open "$DEST"
cat <<'MSG'

Glide is open: look for the pill at the top right of your screen.
macOS will ask for three things the first time:
  1. Microphone              → Allow
  2. Speech Recognition      → Allow
  3. Accessibility           → click the pill, then switch Glide on
Glide also needs Dictation on: System Settings → Keyboard → Dictation.

Then say "next slide".
MSG
