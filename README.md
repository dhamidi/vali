# Vali

A windowless macOS browser handler, written in Swift. Raycast provides the Chrome profile picker.

When you open a web link, Vali saves it locally and opens **Choose Chrome Profile** in Raycast. Select a profile and press Return. Vali sends the link to that Chrome profile, even when Chrome is already running.

Vali has no Dock icon, menu bar item, or settings window. All interaction uses Raycast, except system approval dialogs.

## Install

Requirements: macOS 13 or later, Swift 6, Google Chrome, and Raycast. Extension development also requires Bun and pnpm. Raycast's CLI requires Node.js 22.22.2 or later. App sign-ins through Vali also require Xcode, an Apple ID, and xcodegen (`mise use -g xcodegen`). See [App sign-ins](#app-sign-ins).

Run these commands from the repository:

```sh
mise trust
mise run install
pnpm --dir raycast install --frozen-lockfile
mise run raycast
```

The install task creates the app at `~/Applications/Vali.app`. It registers the app without changing your default browser. Without an Apple Development certificate, the build uses an ad-hoc signature. Links work with an ad-hoc signature, but app sign-ins go to Safari.

The Raycast task imports the extension and watches its source files. Wait for `built extension successfully`. You can then stop the task with Ctrl+C. The installed extension remains available.

1. Open **Choose Chrome Profile** in Raycast. Check that your profiles appear.
2. Run **Set Vali as Default Browser** in Raycast.
3. Approve the macOS request, if macOS shows one.
4. Open a web link from another app.
5. If Raycast asks for confirmation, select **Always Open Command** to allow future links without that prompt.

If macOS refuses the programmatic change, select Vali in **System Settings → Desktop & Dock → Default web browser**. The command checks the actual handlers before it reports success.

Check the active handlers:

```sh
~/Applications/Vali.app/Contents/MacOS/Vali status
```

Both `http` and `https` should point to `~/Applications/Vali.app`.

## Use

- **Return:** open the selected request in the selected profile.
- **⌘1–⌘9:** open the request in one of the first nine profiles, sorted by name.
- **⌘⌫:** discard the selected request after confirmation.
- **Pending requests dropdown:** select another saved request.
- **⌘L:** show all pending requests with their full links.
- **Escape:** close the picker. Pending links remain saved.

Run **Pending Links** in Raycast to review the queue directly. Each request shows its links, link count, and age.

- **Return:** choose the request, then select a profile. From the picker's ⌘L list, Return moves the request to the top and goes back to the picker.
- **⌃X:** discard the request.
- **⌃⇧X:** clear all pending requests after confirmation.

Clicking a link in the preview sends it to your default browser. If Vali is the default, that adds a new pending request.

Use the optional URL argument to open a specific link. Without that argument or pending links, profile selection opens a new Chrome window.

Vali discovers profile names, email addresses, and directory IDs from Chrome's `Local State` file. It excludes temporary, hidden, and missing profile directories. Vali never edits Chrome's settings.

Multiple links received in one macOS event form one request. Selecting a profile opens all links in that request. Separate events remain separate requests.

## App sign-ins

Apps such as Amp open a sign-in sheet with macOS web authentication sessions (`ASWebAuthenticationSession`). macOS sends these sessions to the default browser, if that browser supports them. Otherwise, macOS uses Safari. Vali supports them, so a sign-in opens the Raycast picker like a normal link. Select the Chrome profile that has the account.

When the sign-in ends, the page sends a callback link with the app's own scheme, such as `com.ampcode.amp.macos.auth://…`. Vali cannot see Chrome's pages, so while the session runs, Vali is the handler for that scheme. Chrome sends the callback link to macOS. macOS sends it to Vali, and Vali gives it to the app.

The first time, Chrome asks whether to open Vali. Select **Always allow** and then **Open Vali**. If you cancel the prompt, the app does not get the callback. Start the sign-in again.

When the session ends, Vali gives the scheme back to the app that had it before. If no app had it, Vali keeps it, because macOS cannot remove a handler. Vali ignores later links with that scheme. If Vali stops during a session, it gives the schemes back at its next launch.

### Signing setup

macOS sends sessions only to a browser with an application identifier: a team ID plus the bundle ID in its signature. An ad-hoc signature has none. A free Apple ID is enough:

1. Install Xcode. Open **Xcode → Settings → Accounts** and add your Apple ID. Xcode creates a Personal Team and an **Apple Development** certificate.
2. If `security find-identity -v -p codesigning` shows no valid identity, install Apple's [WWDR G3 intermediate certificate](https://www.apple.com/certificateauthority/AppleWWDRCAG3.cer) in your login keychain.
3. Quit Vali and run `mise run install`.

The build signs with the first Apple Development identity. Set `VALI_SIGN_IDENTITY` to select another. `scripts/profile.sh` gets a development provisioning profile for `com.dhamidi.vali` from Xcode. This registers the bundle ID and this Mac with your team. **Personal Team profiles expire after 7 days.** macOS does not launch Vali with an expired profile. The install task loads the LaunchAgent `com.dhamidi.vali.renew`. It runs daily at 10:00 and at login. When the profile expires within 3 days, it gets a new profile from Xcode and signs `~/Applications/Vali.app` again. It skips the renewal during a sign-in session. Its log is `~/Library/Logs/Vali/renew.log`. Set `VALI_RENEW_MARGIN_DAYS` in the agent's environment to change the margin.

The renewal runs without you, so `codesign` must use the signing key without a password prompt. Allow Apple's tools once. The command asks for your login keychain password:

```sh
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -l "Apple Development: NAME (NAME)" ~/Library/Keychains/login.keychain-db
```

Use the key's label from Keychain Access, which is not always the certificate's name.

macOS caches a browser's capabilities and signature in the agent that routes sign-ins. The install task and the renewal stop that agent after they change Vali. If sign-ins still open Safari, stop the agent yourself. macOS starts it again on demand:

```sh
pkill -x SafariLaunchAgent
```

To find the cause, read the agent's log: `log show --last 5m --predicate 'process == "SafariLaunchAgent"'`. `Not using browser … because it doesn't support one or more arguments` means cached capabilities. `Failed to get application identifier` or `No active connection for (null)` means a missing signature entitlement or a cached signature.

## Development and checks

```sh
mise run test
mise run build
bun run --cwd raycast check
bun run --cwd raycast build
```

Swift tests cover profile discovery, URL validation, argument handling, queue persistence, concurrent arrivals, duplicate selections, failed delivery, callback scheme claims, matches, releases, conflicts, and crash recovery.

To test app sign-ins, use an app that starts an `ASWebAuthenticationSession` with the callback scheme `com.example.valitest`. The Raycast picker opens. Send the callback by hand:

```sh
open 'com.example.valitest://done?code=1'
```

The app receives the URL. `~/Library/Application Support/Vali/Sessions.json` is removed.

Test macOS URL delivery without changing your default browser:

```sh
open -a "$HOME/Applications/Vali.app" 'https://example.com/?source=vali#test'
```

Check the Raycast list. Select a profile. Check that Chrome opens the test URL in that profile. Repeat with another profile while Chrome is running.

For an app update, quit the running handler before installation:

```sh
osascript -e 'tell application "Vali" to quit'
mise run install
```

The Swift app and Raycast manifest share the command address `raycast://extensions/dhamidi/vali/pick-profile`. If you change the extension author or name, update both.

The Estonian forest icon was created with Painter. `Resources/Icon.png` is the source image. The build creates the macOS `.icns` file and the 512px Raycast icon from that image.

## Privacy and limits

Pending requests are plaintext JSON files in `~/Library/Application Support/Vali/Pending`. The directory permits access only by your account. Request files have mode `0600`. Opening or discarding a request removes its file. Closing Raycast does not remove requests.

URLs do not pass through the Raycast deeplink or system logs. The extension receives URLs from the local Swift process. It uses argument arrays, not shell commands, to invoke Swift. Swift also passes separate arguments to Chrome.

Vali removes a request after the Chrome process starts. It cannot confirm that a page loads successfully. A crash between Chrome launch and queue deletion can leave a request for retry. A Chrome failure after process creation can require you to reopen the original link.

Web authentication sessions save the scheme and the previous handler's path in `~/Library/Application Support/Vali/Sessions.json` with mode `0600`. The file contains no URLs. Vali deletes it when the last session ends. The sign-in page is a normal pending request.

Vali supports custom-scheme callbacks only. macOS sends sessions with HTTPS callbacks, private (ephemeral) sessions, and sessions with additional request headers to Safari. A new session for a scheme cancels an older session for the same scheme.

Vali handles HTTP and HTTPS links only. It does not handle local HTML files, Chrome Beta/Canary, custom Chrome data directories, or domain-based automatic rules. Each request requires a profile selection.

## Remove

First select another default browser in **System Settings → Desktop & Dock → Default web browser**. Check both handlers with `Vali status` before removing the app.

Remove the Vali extension from Raycast. Stop the renewal with `launchctl bootout gui/$(id -u)/com.dhamidi.vali.renew` and delete `~/Library/LaunchAgents/com.dhamidi.vali.renew.plist`. Quit Vali and move `~/Applications/Vali.app` to the Trash. You can also remove `~/Library/Application Support/Vali` if you no longer need its pending links.
