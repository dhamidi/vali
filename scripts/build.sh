#!/bin/bash
set -euo pipefail
swift build -c release
bin="$(swift build -c release --show-bin-path)/Vali"
app="$PWD/dist/Vali.app"
iconset="$PWD/.build/Vali.iconset"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$iconset" raycast/assets
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" Resources/Icon.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
    retina=$((size * 2))
    sips -z "$retina" "$retina" Resources/Icon.png --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$app/Contents/Resources/Icon.icns"
cp "$iconset/icon_512x512.png" raycast/assets/vali-forest.png
cp "$bin" "$app/Contents/MacOS/Vali"
cp Resources/Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app"
echo "Built $app"
