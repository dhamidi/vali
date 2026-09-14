#!/bin/bash
set -euo pipefail
source_app="$PWD/dist/Vali.app"
destination="$HOME/Applications/Vali.app"
test -d "$source_app" || { echo "Run mise run build first." >&2; exit 1; }
if test -e "$destination"; then
    id=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$destination/Contents/Info.plist")
    test "$id" = com.dhamidi.vali || { echo "The destination contains another app." >&2; exit 1; }
    if pgrep -x Vali >/dev/null; then
        echo "Quit Vali before replacing the installed app: osascript -e 'tell application \"Vali\" to quit'" >&2
        exit 1
    fi
fi
mkdir -p "$HOME/Applications"
ditto "$source_app" "$destination"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$destination"
echo "Installed $destination. Import the Raycast extension before setting Vali as the default browser."
