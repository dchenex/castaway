# Castaway (iPhone and iPad)

Streams your iPhone's screen and app sound to a TV's web browser over Wi-Fi.
No AirPlay, no computer while streaming, and nothing to install on the TV.

**Status:** first version. Scaling, rotation, compression, sound and streaming are tested
on a Mac against a simulated TV. Recording a real iPhone's screen has not been tried yet.

## Put it on your iPhone (once)

You need a Mac with Xcode, and iOS 16 or newer on the phone.

1. In `Config.xcconfig`, change `APP_ID` to something unique, like
   `com.yourname.screentotv`.
2. Open `ScreenToTV.xcodeproj`. Under Signing & Capabilities, choose your team for
   both targets, **ScreenToTV** and **Broadcast**.
3. Plug in the iPhone, select it at the top of Xcode, and press Run. If asked, turn on
   Developer Mode on the phone and trust your developer certificate in Settings.

With a free Apple account the app stops opening after 7 days; press Run again to renew.
The simulator cannot broadcast the screen, so use a real device.

## Use it

1. Open the app, tap **Share my whole screen**, then **Start Broadcast**.
2. Open the address shown in the TV's web browser, code included
   (like `http://192.168.1.20:8080/4821`), and press OK.
3. Switch to whatever you want to show. To stop, tap the red recording indicator.

To show photos, tap **Show photos from this device**, or share them to Castaway from another app. They go to the
TV as pictures, never as video, in the size the TV draws in, up to 4K. Swiping on the phone changes the TV.

Protected video, such as Netflix, usually appears black.

## How it is organised

- `App`: the screen you see on the phone, and showing photos.
- `Broadcast`: runs while sharing; captures, turns and compresses the picture.
- `StreamCore`: the small web server, the live video format and the TV page.
- `Tests/run.sh`: plays the stream in a real browser, without an iPhone.
