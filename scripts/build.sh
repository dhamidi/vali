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

# Web authentication sessions need an application identifier in the signature: a team ID plus the bundle ID.
# macOS sends no sessions to ad-hoc signed browsers. The entitlement requires a provisioning profile.
identity="${VALI_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Apple Development: .*\)"$/\1/p' | head -n 1)}"
if test -z "$identity"; then
    rm -f "$app/Contents/embedded.provisionprofile"
    codesign --force --sign - "$app"
    echo "Built $app with an ad-hoc signature. Sign-in sessions from other apps go to Safari." >&2
    exit 0
fi
team=$(security find-certificate -c "$identity" -p | openssl x509 -noout -subject -nameopt multiline | sed -n 's/^ *organizationalUnitName *= *//p')
test -n "$team" || { echo "The signing certificate has no team ID." >&2; exit 1; }
profile=$(bash scripts/profile.sh "$team")
cp "$profile" "$app/Contents/embedded.provisionprofile"
entitlements="$PWD/.build/Vali.entitlements"
cat >"$entitlements" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>com.apple.application-identifier</key><string>$team.com.dhamidi.vali</string>
<key>com.apple.developer.team-identifier</key><string>$team</string>
</dict></plist>
PLIST
codesign --force --sign "$identity" --entitlements "$entitlements" "$app"
echo "Built $app, signed by $identity"
