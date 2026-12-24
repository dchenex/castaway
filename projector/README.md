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

Photos are shown as pictures, never as video. A Chromecast with Google TV draws them in 1080p, whatever their size, and
only video in 4K: tested on a real one with a card of one-pixel lines. So the Mac makes the pictures in the size
the device draws in. Real videos and a shared screen play as video, at up to 4K.

`castaway://192.168.1.20:8080/4821` opens the app straight to a Mac.

## Work on it

`build.sh` needs only the Android SDK and writes `Castaway.apk`, which is kept in the repository because the Mac
build copies it. After every change, raise `VERSION` in `build.sh`, run it and commit the APK. `Tests/emulator.sh` runs on
GitHub against a simulated 4K Android TV. `signing.keystore` is deliberately in this private repository, so that every build
can update the last one; replace it before publishing the code or the app anywhere.
