# Wi-Fi Screen Share

Shows your computer's screen, with sound, on a TV on the same Wi-Fi. Nothing is
installed on the TV, and the stream never leaves your network.

## The Mac app

Needs macOS 14 or newer and no particular browser on the Mac.

1. Download **WiFiScreenShare** from the latest "Build Mac app" run (Actions tab), unzip
   and open it. macOS blocks it the first time because it is not signed with a paid Apple
   account: go to System Settings > Privacy & Security and click **Open Anyway**.
2. Open the address it shows, code included, in the TV's web browser and press OK.
3. Click **Screen or window** and pick what to show, with sound. Or click **Photos** to
   send pictures at up to 4K, whatever your Mac's screen size. While you browse, a
   strip of thumbnails runs along the bottom. Press Space to fill the TV with one photo.
   Move with the arrow keys, or turn on the slideshow.

**Google Photos:** choose **Photos > From Google Photos**. The first time, the app walks you
through making a free sign-in client in Google Cloud. After that you pick photos on
Google's own page, and the app can read only those. It fetches copies sized for a 4K
screen into a temporary folder, which it empties when the show ends or the app quits.

If macOS asks about screen recording or incoming connections, allow both.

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
