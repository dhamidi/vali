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
# The sign-in agent caches the browser's signature. macOS starts it again on demand.
pkill -x SafariLaunchAgent || true

# Renew the provisioning profile daily. Free Personal Team profiles expire after 7 days.
agent=com.dhamidi.vali.renew
agent_plist="$HOME/Library/LaunchAgents/$agent.plist"
support="$HOME/Library/Application Support/Vali/bin"
launchctl bootout "gui/$(id -u)/$agent" 2>/dev/null || true
if test -f "$destination/Contents/embedded.provisionprofile"; then
    mkdir -p "$support" "$HOME/Library/LaunchAgents" "$HOME/Library/Logs/Vali"
    cp scripts/profile.sh scripts/renew.sh "$support/"
    cat >"$agent_plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>Label</key><string>$agent</string>
    <key>ProgramArguments</key><array><string>/bin/bash</string><string>$support/renew.sh</string></array>
    <key>EnvironmentVariables</key><dict>
        <key>PATH</key><string>$HOME/.local/share/mise/shims:/usr/bin:/bin:/usr/sbin:/sbin</string>
    </dict>
    <key>StartCalendarInterval</key><dict><key>Hour</key><integer>10</integer><key>Minute</key><integer>0</integer></dict>
    <key>RunAtLoad</key><true/>
    <key>ProcessType</key><string>Background</string>
    <key>StandardOutPath</key><string>$HOME/Library/Logs/Vali/renew.log</string>
    <key>StandardErrorPath</key><string>$HOME/Library/Logs/Vali/renew.log</string>
</dict></plist>
PLIST
    plutil -lint -s "$agent_plist"
    launchctl bootstrap "gui/$(id -u)" "$agent_plist"
    echo "Installed the daily profile renewal: $agent_plist"
else
    rm -f "$agent_plist"
fi
echo "Installed $destination. Import the Raycast extension before setting Vali as the default browser."
