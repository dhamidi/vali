# Vali

A windowless macOS browser handler, written in Swift. Raycast provides the Chrome profile picker.

When you open a web link, Vali saves it locally and opens **Choose Chrome Profile** in Raycast. Select a profile and press Return. Vali sends the link to that Chrome profile, even when Chrome is already running.

Vali has no Dock icon, menu bar item, or settings window. All interaction uses Raycast, except system approval dialogs.

## Install

Requirements: macOS 13 or later, Swift 6, Google Chrome, and Raycast. Extension development also requires Bun and pnpm. Raycast's CLI requires Node.js 22.22.2 or later.

Run these commands from the repository:

```sh
mise trust
mise run install
pnpm --dir raycast install --frozen-lockfile
mise run raycast
```

The install task creates an ad-hoc signed app at `~/Applications/Vali.app`. It registers the app without changing your default browser. No Apple developer account is required for local use.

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

## Development and checks

```sh
mise run test
mise run build
bun run --cwd raycast check
bun run --cwd raycast build
```

Swift tests cover profile discovery, URL validation, argument handling, queue persistence, concurrent arrivals, duplicate selections, and failed delivery.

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

Vali handles HTTP and HTTPS links only. It does not handle local HTML files, Chrome Beta/Canary, custom Chrome data directories, or domain-based automatic rules. Each request requires a profile selection.

## Remove

First select another default browser in **System Settings → Desktop & Dock → Default web browser**. Check both handlers with `Vali status` before removing the app.

Remove the Vali extension from Raycast. Quit Vali and move `~/Applications/Vali.app` to the Trash. You can also remove `~/Library/Application Support/Vali` if you no longer need its pending links.
