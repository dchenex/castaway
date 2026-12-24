# Projector app

An Android TV and Google TV app that shows what the [Mac app](../mac) shares. It plays the picture on the
device's video layer, at up to 4K if the device can. It uses no Google Cast and needs no Google account
or fee.

## Install it

1. On the projector, install **Downloader** (by AFTVnews) from the Play Store.
2. In Downloader, open the address the Mac app shows, with `/app` in place of the code, such as
   `http://192.168.1.20:8080/app`.
3. The first time, Android asks to allow installs from Downloader. Allow it, go back and choose Install.

## Use it

Open **Castaway** on the projector. It finds the Mac by itself and asks for the four-digit
code once. Press OK while a picture is showing to see its size and the output size.

The Chromecast with Google TV shows only video in 4K, so a photo is sent to its video chip as one frame that is not
compressed at all (`RawFrame.java`). Press up or down to compare that with the photo drawn by the app, which this
Chromecast shrinks to 1080p. Devices whose video chip refuses the frame get the drawn photo.

`castaway://192.168.1.20:8080/4821` opens the app straight to a Mac.

## The 4K check

Press OK twice while a picture is showing, or choose **4K check** while the app looks for the Mac. It shows one test
card in five ways: as video, drawn by the app, drawn in video colors, as a JPEG file given to the video chip, and
as a menu (always 1080p on these devices). On a way that really reaches the screen in 4K, all three boxes look equally
bright; the outer two turn darker when pixels were lost. Android has no way for an app to find this out by itself.
`Tests/cards.py` draws the cards.

## Work on it

`build.sh` needs only the Android SDK and writes `Castaway.apk`, which is kept in the repository because the Mac
build copies it. After every change, raise `VERSION` in `build.sh`, run it and commit the APK. `Tests/emulator.sh` runs on
GitHub against a simulated 4K Android TV. `signing.keystore` is deliberately in this private repository, so that every build
can update the last one; replace it before publishing the code or the app anywhere.
