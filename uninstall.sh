#!/bin/zsh
# Removes Glide, its settings, its log and its macOS permissions.
set -uo pipefail
pkill -x Glide 2>/dev/null
rm -rf "$HOME/Applications/Glide.app"
defaults delete local.glide.voiceslides 2>/dev/null
rm -f "$HOME/Library/Logs/Glide.log"
tccutil reset All local.glide.voiceslides >/dev/null 2>&1
echo "✓ Glide removed."
if security find-certificate -c "Glide Local Signing" >/dev/null 2>&1; then
  echo "  The \"Glide Local Signing\" certificate is still in your login keychain."
  echo "  Remove it with:  security delete-identity -c \"Glide Local Signing\""
fi
