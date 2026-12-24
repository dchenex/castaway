# Castaway (iPhone and iPad)

Shows the photo you open in Google Photos in Safari on a TV, over your own Wi-Fi. No AirPlay, no Google Cast, and no computer while streaming.

**Status:** works on a real iPhone with a free Apple account (December 2026).

## Put it on your iPhone

You need a Mac with Xcode, and iOS 16.4 or newer on the phone.

1. In Xcode, open Settings > Accounts and sign in with your Apple account. A free one will do.
2. Plug in the iPhone, tap Trust, and turn on Settings > Privacy & Security > Developer Mode.
3. Run `iphone/install.sh`.
4. The first time, allow the app on the iPhone under Settings > General > VPN & Device Management.
5. In Settings > Apps > Safari > Extensions > Castaway, turn it on and allow all websites. Castaway says so when it is off.

With a free Apple account the app stops opening after 7 days; run `install.sh` again to renew it.

## How it is organised

- `App`: what you see on the phone. It serves the TV itself while it is open.
- `SafariLink`: the Safari extension. It uses the scripts of `../mac/extension`, with a few of its own.
- `Broadcast/SampleAudio.swift`: only used by the Mac app. Sharing the whole screen and the share sheet were removed in 0.4,
  because they need an app group, which Apple did not give a free account.
- `TV`: finds LG TVs by trying each address, because iOS reserves asking the whole network at once. Opening the page
  on them is `../mac/app/TVs.swift`, shared with the Mac app.
- `StreamCore` and `Video`: the small web server, the live video format, the TV page and the compression, shared with the Mac app.
- `Tests/run.sh`: plays the stream in a real browser, without an iPhone. `Tests/simulator.sh`: runs the app in a simulator.
- `Tools/make_project.rb`: makes the Xcode project again after adding files.
