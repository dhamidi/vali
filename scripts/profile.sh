#!/bin/bash
# Prints the path of a valid development provisioning profile for com.dhamidi.vali.
# When no valid profile exists, Xcode creates one for the team. Free Personal Team profiles expire after 7 days.
# Usage: profile.sh TEAM_ID
set -euo pipefail
team="$1"
bundle=com.dhamidi.vali
profiles="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"

# Profiles for this app, one per line: expiry date, a tab, and the file path.
matching_profiles() {
    local file plist expiry app
    plist=$(mktemp)
    for file in "$profiles"/*.provisionprofile "$profiles"/*.mobileprovision; do
        test -f "$file" || continue
        security cms -D -i "$file" >"$plist" 2>/dev/null || continue
        app=$(plutil -extract Entitlements.com\\.apple\\.application-identifier raw -o - "$plist" 2>/dev/null || true)
        expiry=$(plutil -extract ExpirationDate raw -o - "$plist" 2>/dev/null || true)
        test "$app" = "$team.$bundle" && test -n "$expiry" && printf '%s\t%s\n' "$expiry" "$file"
    done
    rm -f "$plist"
}

# A profile is valid when it expires after the margin. The default margin is one day.
margin=$(/bin/date -u -v+"${VALI_PROFILE_MARGIN_DAYS:-1}"d +%Y-%m-%dT%H:%M:%SZ)

find_profile() {
    local best
    best=$(matching_profiles | awk -F '\t' -v margin="$margin" '$1 > margin' | sort -r | head -n 1 | cut -f 2-)
    test -n "$best" && echo "$best"
}

if find_profile; then exit 0; fi

command -v xcodegen >/dev/null || { echo "Install xcodegen to create a provisioning profile: mise use -g xcodegen" >&2; exit 1; }
developer=/Applications/Xcode.app/Contents/Developer
test -d "$developer" || { echo "Install Xcode and sign in with your Apple ID to create a provisioning profile." >&2; exit 1; }

# Xcode reuses a profile until it expires. Delete this app's profiles that expire within the margin,
# so Xcode creates a new profile. The installed app keeps its own copy.
matching_profiles | cut -f 2- | while IFS= read -r file; do rm -f "$file"; done
echo "Creating a provisioning profile for $bundle with Xcode." >&2
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/Src"
echo 'print("profile")' >"$work/Src/main.swift"
# A keychain access group is the smallest entitlement that makes Xcode create a macOS profile.
cat >"$work/Vali.entitlements" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>keychain-access-groups</key><array><string>$(AppIdentifierPrefix)com.dhamidi.vali</string></array>
</dict></plist>
EOF
cat >"$work/project.yml" <<EOF
name: ValiProfile
options: { deploymentTarget: { macOS: "13.0" } }
targets:
  Vali:
    type: application
    platform: macOS
    sources: [Src]
    settings:
      PRODUCT_BUNDLE_IDENTIFIER: $bundle
      DEVELOPMENT_TEAM: $team
      CODE_SIGN_STYLE: Automatic
      CODE_SIGN_ENTITLEMENTS: Vali.entitlements
      GENERATE_INFOPLIST_FILE: YES
EOF
(cd "$work" && xcodegen generate --quiet)
DEVELOPER_DIR="$developer" xcodebuild -project "$work/ValiProfile.xcodeproj" -scheme Vali \
    -derivedDataPath "$work/dd" -allowProvisioningUpdates build >"$work/build.log" 2>&1 \
    || { tail -20 "$work/build.log" >&2; echo "Xcode could not create a provisioning profile. Check the account in Xcode → Settings → Accounts." >&2; exit 1; }
find_profile || { echo "Xcode did not create a provisioning profile for $team.$bundle." >&2; exit 1; }
