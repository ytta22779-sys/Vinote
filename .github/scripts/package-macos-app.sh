#!/usr/bin/env bash
set -euo pipefail

binary_path=$1
release_version=$2
archive_path=$3
app="Vinote.app"
contents="$app/Contents"
frameworks="$contents/Frameworks"
app_exe="$contents/MacOS/vinote"

mkdir -p "$contents/MacOS" "$frameworks"
cp "$binary_path" "$app_exe"
cat > "$contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>vinote</string>
  <key>CFBundleIdentifier</key><string>org.vinote.app</string>
  <key>CFBundleName</key><string>Vinote</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$release_version</string>
</dict>
</plist>
PLIST

if [[ -d /Library/Frameworks/SDL2.framework ]]; then
  cp -R /Library/Frameworks/SDL2.framework "$frameworks/"
  source_sdl="$(otool -L "$app_exe" | awk '/SDL2.framework/ { print $1; exit }')"
  bundled_sdl="@rpath/SDL2.framework/Versions/A/SDL2"
else
  sdl_prefix="$(brew --prefix sdl2)"
  sdl_library="$(find "$sdl_prefix/lib" -maxdepth 1 -name 'libSDL2*.dylib' -print -quit)"
  test -n "$sdl_library"
  cp -L "$sdl_library" "$frameworks/libSDL2-2.0.0.dylib"
  source_sdl="$(otool -L "$app_exe" | awk '/libSDL2/ { print $1; exit }')"
  bundled_sdl="@rpath/libSDL2-2.0.0.dylib"
  install_name_tool -id "$bundled_sdl" "$frameworks/libSDL2-2.0.0.dylib"
fi

test -n "$source_sdl"
if [[ "$source_sdl" != "$bundled_sdl" ]]; then
  install_name_tool -change "$source_sdl" "$bundled_sdl" "$app_exe"
fi
install_name_tool -add_rpath "@executable_path/../Frameworks" "$app_exe"
plutil -lint "$contents/Info.plist"
codesign --force --deep --sign - "$app"
codesign --verify --deep --strict "$app"
otool -L "$app_exe" | grep -F "$bundled_sdl"
ditto -c -k --sequesterRsrc --keepParent "$app" "$archive_path"
verification_dir="$(mktemp -d "${TMPDIR:-/tmp}/vinote-app-XXXXXX")"
trap 'rm -rf "$verification_dir"' EXIT
ditto -x -k "$archive_path" "$verification_dir"
test -x "$verification_dir/Vinote.app/Contents/MacOS/vinote"
