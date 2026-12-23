# Wi-Fi Screen Share

Shows your computer's screen, with sound, on a TV on the same Wi-Fi. Nothing is
installed on the TV, and the stream never leaves your network.

## The Mac app

Download **WiFiScreenShare** from the latest "Build Mac app" run on GitHub (Actions tab),
unzip it and open it. Nothing else to install. macOS blocks it the first time because it
is not signed with a paid Apple account: go to System Settings > Privacy & Security and
click **Open Anyway**. Then follow steps 3 and 4 below. Closing its window stops sharing.

## Without the app (Mac or Windows)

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
