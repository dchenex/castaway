# Castaway

Shows your computer's screen, with sound, on a TV on the same Wi-Fi. Nothing is
installed on the TV, and the stream never leaves your network.

## The Mac app

Needs macOS 14 or newer and no particular browser on the Mac.

1. Download **WiFiScreenShare.zip** from the [latest release](https://github.com/dchenex/castaway/releases/latest),
   unzip it, move the app to Applications and open it. macOS blocks it the first time because it is not signed with a paid Apple
   account: go to System Settings > Privacy & Security and click **Open Anyway**.
2. On an LG TV, click **Send to TV** and choose Allow on the TV the first time. On any other TV, open the address the app shows, code included, in its
   web browser. The code and port stay the same, so you can bookmark it. If the address still
   changes, your router gave the Mac a new one; reserve one for it in the router's settings.
   The page starts by itself, and waits when the app is closed. Press OK for full screen and sound.
3. To show photos, leave **Photos I open** on and follow the steps under **Set up the browser extension** once.
   Then use your Mac as normal: when you open a photo in Google Photos, the TV shows it at
   up to 4K, and zooms in when you do. Videos play there too, at up to 1080p, and the browser tab
   is muted meanwhile so that you hear only the TV. The last photo stays on the TV until you open another or press **Clear the TV**. Nothing else is sent.
4. To show everything instead, click **Screen or window**. Sound is included; turn off
   **Send sound to the TV** to keep it on the Mac.

The extension works in Chromium browsers, such as Chrome, Edge and Brave, and in Firefox browsers that can
turn off signature checks, such as Zen, Firefox Developer Edition and Firefox ESR. Those
must be told to accept add-ons that Mozilla has not signed (`xpinstall.signatures.required` set to
`false` in `about:config`); this applies to every add-on, so only add ones you trust. It uses the
Google sign-in you already have there and hands photos only to the app on this Mac, which
keeps them in memory.

## Update it

Click **Check for updates** at the bottom of the window. The app downloads the newest build
that passed its tests, replaces itself and opens again. It also looks once each time it
opens. Because this repository is private, the first check asks for a GitHub key: the
**Get a key** button opens the right page, and the key only needs to read this one
repository. It is kept in a file on your Mac that only your account can read, and lasts a year.

If the app says the extension in your browser is out of date, follow the message next to it.

Updates are built and published on a Mac with `mac/release.sh`, because GitHub's free build time runs
out. `mac/release.sh check <branch>` builds and tests what is on GitHub under that name, and
`mac/release.sh publish <branch>` moves `main` to it and makes the tested build the newest
[release](https://github.com/dchenex/castaway/releases). A push to `main` alone publishes nothing. Raise
`CFBundleShortVersionString` in `app/Info.plist` for a new version name, and `version` in both
extension manifests when the extension changes. `app/Tests/look.sh` measures what the app does to a picture on its way to the TV. The build number counts up by itself.

While a TV shows something from this Mac, the window has a red **On your TV now** banner, the menu bar
says **On TV** and the Dock icon has a badge.

If macOS asks about the local network, screen recording or incoming connections, allow them.

## Without the app (Windows or older Macs)

1. Install [Node.js](https://nodejs.org) 18 or newer on the computer (once).
2. Open a terminal in this folder and run `node server.js`. A page opens in your
   browser. Use Chrome or Edge.
3. In the TV's own web browser, open the address shown on that page
   (like `http://192.168.1.20:8080`) and press OK. A four-digit code appears.
4. On the computer, click that code and choose what to share. Tick the audio
   option if you want sound.

## If it does not work

- **The TV cannot open the page:** allow Node through the computer's firewall when
  asked, and check that neither device is on a guest network.
- **The TV says its browser is too old, or has no browser:** use the browser on a
  streaming stick or game console plugged into the TV.
- **Mac shares nothing:** allow your browser in System Settings > Privacy &
  Security > Screen Recording, then restart the browser.
- **No sound:** sharing a single Chrome tab with its audio option ticked is the most
  reliable choice.
- **Black picture on Netflix and similar:** those services block screen capture.

Phones and tablets cannot send their screen with this version, because mobile
browsers do not allow screen capture.

## Test

`npm i -D playwright && npx playwright install chromium && npm test`
