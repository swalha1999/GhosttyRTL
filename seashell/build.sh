#!/bin/bash
# Builds SeaShell.app from this repo and installs it. Usage: seashell/build.sh [folder]
# Needs Xcode with its Metal Toolchain, and Homebrew's zig@0.15.
set -euo pipefail
cd "$(dirname "$0")/.."
folder="${1:-/Applications}"

"$(brew --prefix zig@0.15)/bin/zig" build -Doptimize=ReleaseFast -Dxcframework-target=native

# Its own name and ID, so it can sit next to any other Ghostty.
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
app="$work/SeaShell.app"
ditto macos/build/ReleaseLocal/Ghostty.app "$app"
for change in "CFBundleIdentifier com.swalha.seashell" "CFBundleName SeaShell" "CFBundleDisplayName SeaShell"; do
  plutil -replace "${change% *}" -string "${change#* }" "$app/Contents/Info.plist"
done
codesign -d --entitlements "$work/entitlements.plist" --xml "$app" 2>/dev/null
codesign --force --sign - --entitlements "$work/entitlements.plist" "$app"
codesign --verify --deep --strict "$app"

if pgrep -qf "$folder/SeaShell.app/Contents/MacOS/"; then
  echo "SeaShell is open. Quit it and run this again." >&2
  exit 1
fi
rm -rf "$folder/SeaShell.app"
ditto "$app" "$folder/SeaShell.app"

# Your settings are only created once, never overwritten.
mkdir -p ~/.config/seashell
for file in config paste.sh; do
  [ -e ~/.config/seashell/$file ] || cp "seashell/$file" ~/.config/seashell/$file
done
echo "Installed $folder/SeaShell.app"
