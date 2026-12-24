# Castaway (iPhone and iPad)

Shows photos, or the whole screen, on a TV over your own Wi-Fi. No AirPlay, no Google Cast, and no computer while streaming.

**Status:** not tried on a real iPhone yet.

## Put it on your iPhone

You need a Mac with Xcode, and iOS 16 or newer on the phone.

1. In Xcode, open Settings > Accounts and sign in with your Apple account. A free one will do.
2. Plug in the iPhone, tap Trust, and turn on Settings > Privacy & Security > Developer Mode.
3. Run `iphone/install.sh`. If Apple gives your free account no app group ("application-groups" in the error), run `iphone/install.sh safari` instead: photos opened in Safari still work, but not sharing the whole screen or the share sheet.
4. The first time, allow the app on the iPhone under Settings > General > VPN & Device Management.

With a free Apple account the app stops opening after 7 days; run `install.sh` again to renew it.

## How it is organised

- `App`: what you see on the phone. It serves the TV itself while it is open.
- `Broadcast`: runs while the whole screen is shared, and serves the TV instead of the app, on the same port.
- `Share`: takes photos from other apps' share sheets and leaves them for the app.
- `TV`: finds LG TVs by trying each address, because iOS reserves asking the whole network at once. Opening the page
  on them is `../mac/app/TVs.swift`, shared with the Mac app.
- `StreamCore` and `Video`: the small web server, the live video format, the TV page and the compression, shared with the Mac app.
- `Tests/run.sh`: plays the stream in a real browser, without an iPhone. `Tests/simulator.sh`: runs the app in a simulator.
- `Tools/make_project.rb`: makes the Xcode project again after adding files.
