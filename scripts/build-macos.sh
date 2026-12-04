#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
configuration="${1:-debug}"
case "$configuration" in debug|release) ;; *) echo "Usage: $0 [debug|release]" >&2; exit 2 ;; esac

swift build --configuration "$configuration" --product Recollect \
  --scratch-path .local/swift-build --cache-path .local/swift-cache \
  --config-path .local/swift-config --security-path .local/swift-security
bin_dir=$(swift build --configuration "$configuration" --show-bin-path \
  --scratch-path .local/swift-build --cache-path .local/swift-cache \
  --config-path .local/swift-config --security-path .local/swift-security)
app=".local/app/Recollect.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin_dir/Recollect" "$app/Contents/MacOS/Recollect"
cp resources/macos/Info.plist "$app/Contents/Info.plist"
cp LICENSE NOTICE resources/macos/GRDB.LICENSE "$app/Contents/Resources/"
cp resources/macos/Credits.html "$app/Contents/Resources/"
cp -R "$bin_dir/GRDB_GRDB.bundle" "$app/Contents/Resources/"
cp -R "$bin_dir/Recollect_RecollectApp.bundle" "$app/Contents/Resources/"
iconset=".local/brand/Recollect.iconset"
swift scripts/build-brand-icons.swift src/RecollectApp/Resources/Brand/AppIconMaster.png \
  src/RecollectApp/Resources/Brand/MenuGlyph.pdf "$iconset"
iconutil --convert icns --output "$app/Contents/Resources/Recollect.icns" "$iconset"
# Ad-hoc signing is for local development, not notarized distribution.
codesign --force --sign - "$app"
codesign --verify --strict "$app"
"$app/Contents/MacOS/Recollect" --verify-brand-resources
printf 'Built %s\n' "$app"
