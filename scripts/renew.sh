#!/bin/bash
# Renews the provisioning profile of the installed Vali.app and signs the app again.
# Free Personal Team profiles expire after 7 days. When a profile expires, macOS does not launch Vali.
# launchd runs this script daily (see install.sh). It does nothing until the profile expires within
# VALI_RENEW_MARGIN_DAYS days (default 3), so a failed run has later runs to try again.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
app="$HOME/Applications/Vali.app"
sessions="$HOME/Library/Application Support/Vali/Sessions.json"
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
log() { echo "$(/bin/date '+%Y-%m-%d %H:%M:%S') $*"; }

test -f "$app/Contents/embedded.provisionprofile" || { log "Vali.app has no provisioning profile. Nothing to renew."; exit 0; }
signature=$(codesign -dvv "$app" 2>&1)
identity=$(sed -n 's/^Authority=\(Apple Development: .*\)$/\1/p' <<<"$signature" | head -n 1)
team=$(sed -n 's/^TeamIdentifier=//p' <<<"$signature")
test -n "$identity" && test -n "$team" || { log "Vali.app has no Apple Development signature."; exit 1; }

profile=$(VALI_PROFILE_MARGIN_DAYS="${VALI_RENEW_MARGIN_DAYS:-3}" bash "$here/profile.sh" "$team")
if cmp -s "$profile" "$app/Contents/embedded.provisionprofile"; then
    log "The provisioning profile is current."
    exit 0
fi
# Replacing the app quits Vali. Do not interrupt a sign-in. A later run tries again.
if test -f "$sessions"; then
    log "A sign-in session is active. The next run tries again."
    exit 0
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
ditto "$app" "$work/Vali.app"
cp "$profile" "$work/Vali.app/Contents/embedded.provisionprofile"
cat >"$work/Vali.entitlements" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>com.apple.application-identifier</key><string>$team.com.dhamidi.vali</string>
<key>com.apple.developer.team-identifier</key><string>$team</string>
</dict></plist>
PLIST
codesign --force --sign "$identity" --entitlements "$work/Vali.entitlements" "$work/Vali.app"
codesign --verify --strict "$work/Vali.app"
# macOS kills an app whose entitlements its profile does not allow. Check that the new copy starts.
"$work/Vali.app/Contents/MacOS/Vali" status >/dev/null

# LaunchServices starts Vali again for the next link.
if pgrep -x Vali >/dev/null; then
    osascript -e 'tell application id "com.dhamidi.vali" to quit' >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x Vali >/dev/null || break; sleep 0.5; done
    pkill -x Vali || true
fi
rm -rf "$app.old"
mv "$app" "$app.old"
mv "$work/Vali.app" "$app" || { mv "$app.old" "$app"; exit 1; }
rm -rf "$app.old"
"$lsregister" -f "$app"
# The sign-in agent caches the browser's signature. macOS starts it again on demand.
pkill -x SafariLaunchAgent || true
log "Renewed the provisioning profile of Vali.app."
