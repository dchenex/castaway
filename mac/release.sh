#!/bin/bash
# Builds, tests and publishes the Mac app on a Mac, without GitHub Actions.
#   mac/release.sh check <branch or commit>     build it and test it; changes nothing on GitHub
#   mac/release.sh publish <branch or commit>   move main to it and offer the tested build as an update
# Builds what is on GitHub, never what is in this folder. The tests use a copy of the app with its own name,
# settings and ports, so the Castaway that is in use keeps running and keeps its key, code and TVs.
# Needs Xcode, and gh and node in TOOLS, with Playwright and its Chromium.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$(cd .. && pwd); TOOLS=${TOOLS:-$ROOT/tools}; BUILDS=${BUILDS:-$ROOT/builds}
export PATH="$TOOLS:$TOOLS/node/bin:$PATH" NODE_PATH="$TOOLS/playwright/node_modules" PLAYWRIGHT_BROWSERS_PATH="$TOOLS/browsers"
[ $# = 2 ] || { sed -n '3,4p' "$0"; exit 2; }
git fetch -q origin
SHA=$(git rev-parse -q --verify "origin/$2^{commit}" || git rev-parse -q --verify "$2^{commit}") || { echo "GitHub has no branch or commit called $2."; exit 1; }
WORK="$BUILDS/$SHA"
newest() { gh release list -R dchenex/castaway -L 100 --json tagName --jq '[.[].tagName | select(startswith("mac-")) | split("-")[-1] | tonumber] | max'; }

check() {
  # Higher than every release and every GitHub run, because old runs made builds with their own number.
  local runs; runs=$(gh api 'repos/dchenex/castaway/actions/workflows/mac.yml/runs?per_page=1' --jq '.workflow_runs[0].run_number')
  local last; last=$(newest); BUILD=$(( (last > runs ? last : runs) + 1 ))
  rm -rf "$WORK"; mkdir -p "$WORK/app" "$WORK/test"
  git archive "$SHA" | tar -x -C "$WORK/app"; git archive "$SHA" | tar -x -C "$WORK/test"
  echo "== Building $SHA as build $BUILD"
  BUILD=$BUILD "$WORK/app/mac/app/build.sh" > "$WORK/build.log" 2>&1 & local real=$!

  cd "$WORK/test"
  sed -i '' -e 's/com\.example\.wifiscreenshare/com.example.castawaytest/g' -e 's/47811/47812/g' -e 's/"Castaway Extension"/"Castaway Test Extension"/' \
    -e 's/tvs\.start()/_ = 0/' -e 's#MacOS/WiFiScreenShare#MacOS/CastawayTest#g' -e 's#<string>WiFiScreenShare</string>#<string>CastawayTest</string>#' \
    mac/app/*.swift mac/app/Info.plist mac/app/build.sh mac/extension/*.js
  TRY=$(mktemp -d /tmp/castaway-test.XXXXXX)
  trap 'pkill -x CastawayTest || true; defaults delete com.example.castawaytest 2>/dev/null || true; rm -rf "$TRY"' EXIT
  sed -i '' -e 's/com\.example\.wifiscreenshare/com.example.castawaytest/g' -e 's/47811/47812/g' -e 's/127\.0\.0\.1:8080/127.0.0.1:8090/g' \
    -e 's/pkill -x WiFiScreenShare/pkill -x CastawayTest/g' -e "s#open /tmp/try/#open -gj $TRY/#g" mac/app/Tests/follow.js
  # If a later change adds another way to reach the real app, stop instead of touching it.
  local reach='com\.example\.wifiscreenshare|47811|"Castaway Extension"|tvs\.start\(\)|pkill -x WiFiScreenShare|/tmp/try|:8080' # comments don't count
  if grep -nE "$reach" mac/app/*.swift mac/app/Info.plist mac/app/build.sh mac/extension/*.js mac/app/Tests/follow.js | sed 's# // .*##' | grep -E "$reach" | grep -v 'Sharer.swift.*8080\|TVs.swift.*8080'; then
    echo "FAILED: the test copy could still reach the real Castaway, at the lines above."; exit 1
  fi
  # Someone is using this Mac: no Dock icon, no menu bar item, no focus, and every window fully see-through and off the screen.
  plutil -replace LSUIElement -bool true mac/app/Info.plist
  cat >> mac/app/App.swift <<'SWIFT'

private let hideTestWindows: Void = {
    let hide = { for w in NSApp?.windows ?? [] { w.alphaValue = 0; w.ignoresMouseEvents = true; w.setFrameOrigin(NSPoint(x: -20000, y: -20000)) } }
    for name in [NSWindow.didUpdateNotification, NSWindow.didChangeOcclusionStateNotification, NSWindow.didMoveNotification, NSWindow.didBecomeKeyNotification] {
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in hide() }
    }
}()
SWIFT
  sed -i '' 's/^    @NSApplicationDelegateAdaptor private var delegate: AppDelegate/&; init() { _ = hideTestWindows }/' mac/app/App.swift
  sed -i '' 's/^\( *\)MenuBarExtra {/\1MenuBarExtra(isInserted: .constant(false)) {/' mac/app/App.swift
  if grep 'MenuBarExtra\|NSStatusBar' mac/app/*.swift | grep -v 'isInserted: .constant(false)'; then echo "FAILED: the test copy would show in the menu bar."; exit 1; fi
  grep -q 'init() { _ = hideTestWindows }' mac/app/App.swift || { echo "FAILED: could not hide the test copy's windows."; exit 1; }
  # Nobody can click in a window that doesn't show, so signals press "Clear the TV" and "Stop". Only the test copy has this.
  cat >> mac/app/Sharer.swift <<'SWIFT'

private var testButtons: [DispatchSourceSignal] = []
@MainActor private func addTestButtons(_ sharer: Sharer) {
    let presses: [(Int32, @MainActor () -> Void)] = [(SIGUSR1, { sharer.clearTV() }), (SIGUSR2, { if sharer.isFollowing { sharer.stop() } else { sharer.follow() } })]
    for (number, press) in presses {
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { press() } }
        source.resume(); testButtons.append(source)
    }
}
SWIFT
  sed -i '' 's/^        picker\.isActive = true$/&; addTestButtons(self)/' mac/app/Sharer.swift
  grep -q 'isActive = true; addTestButtons(self)' mac/app/Sharer.swift || { echo "FAILED: could not add the test copy's buttons."; exit 1; }
  BUILD=$BUILD mac/app/build.sh > "$WORK/test-build.log" 2>&1 & local copy=$!
  wait $real || { grep -E 'error:|failed' "$WORK/build.log" || tail -30 "$WORK/build.log"; echo "FAILED to compile. Full log: $WORK/build.log"; exit 1; }

  wait $copy || { tail -30 "$WORK/test-build.log"; exit 1; }
  ditto -x -k mac/app/build/WiFiScreenShare.zip "$TRY"
  defaults write com.example.castawaytest code 4821; defaults write com.example.castawaytest port -int 8090
  defaults write com.example.castawaytest NSAppSleepDisabled -bool true # macOS slows down apps it can't see
  local failed=0; step() { echo "== $1"; shift; "$@" || { echo "FAILED: $*"; failed=1; }; }
  open -gj "$TRY/Castaway.app"
  step "The app serves the TV page" curl -sf --retry 30 --retry-delay 1 --retry-connrefused -o /dev/null http://127.0.0.1:8090/4821
  step "A wrong code is refused" [ "$(curl -s -o /dev/null -w '%{http_code}' 'http://127.0.0.1:8090/stream?code=0000')" = 403 ]
  if [ -f mac/app/check.html ]; then
    step "The app serves the colour check" cmp <(curl -sf http://127.0.0.1:8090/check) mac/app/check.html
  fi
  if [ -f projector/Castaway.apk ]; then
    step "The app hands over the projector app" cmp <(curl -sf http://127.0.0.1:8090/app) projector/Castaway.apk
  fi
  # Each has its own ports and the Mac is mostly idle meanwhile, so the long tests run side by side.
  local names=("A phone screen, turned every way" "A Mac screen, dot for dot" "A portrait photo" "Photos and videos in Chrome" "Colours, before and after the encoder") jobs=() i
  local feed=(mac/app/build/feed iphone/StreamCore/tv.html)
  node mac/app/Tests/tv.js "${feed[@]}" > "$WORK/0.log" 2>&1 & jobs+=($!)
  node mac/app/Tests/sharp.js "${feed[@]}" > "$WORK/1.log" 2>&1 & jobs+=($!)
  node mac/app/Tests/sharp.js "${feed[@]}" photo > "$WORK/2.log" 2>&1 & jobs+=($!)
  BUTTONS=1 node mac/app/Tests/follow.js mac/extension 4821 > "$WORK/3.log" 2>&1 & jobs+=($!)
  if [ -f mac/app/Tests/look.sh ]; then mac/app/Tests/look.sh colours; else echo "not in this version"; fi > "$WORK/4.log" 2>&1 & jobs+=($!)
  for i in "${!jobs[@]}"; do step "${names[$i]}" wait "${jobs[$i]}"; cat "$WORK/$i.log"; done
  [ $failed = 0 ] || { echo "Not every test passed, so this build can't be published."; exit 1; }
  echo "$BUILD" > "$WORK/passed"
  echo "PASSED: build $BUILD of $SHA. Not run here: the LG TV, Zen, WebKit and updating tests."
}

publish() {
  [ -f "$WORK/passed" ] || { echo "Run '$0 check $2' first: only a build that passed can be published."; exit 1; }
  local build zip plist version; build=$(cat "$WORK/passed"); zip="$WORK/app/mac/app/build/WiFiScreenShare.zip"
  plist="$WORK/app/mac/app/build/Castaway.app/Contents/Info.plist"; version=$(plutil -extract CFBundleShortVersionString raw "$plist")
  [ "$(plutil -extract CFBundleVersion raw "$plist")" = "$build" ] && [ "$(plutil -extract CFBundleIdentifier raw "$plist")" = com.example.wifiscreenshare ] || { echo "The app's build number or ID is wrong."; exit 1; }
  [ "$build" -gt "$(newest)" ] || { echo "A newer build is out already. Run the check again."; exit 1; }
  git merge-base --is-ancestor origin/main "$SHA" || { echo "main has changes that $2 lacks. Merge main into it and check again."; exit 1; }
  git push origin "$SHA:refs/heads/main"
  gh release create "mac-$version-$build" "$zip" -R dchenex/castaway --target "$SHA" --latest --title "$version ($build)" \
    --notes "$(git log -1 --format=%B "$SHA" | sed -E '/^(Co-Authored-By|Claude-Session):/d; s/ *\[skip ci\]//')"
}

case $1 in check) check "$@" ;; publish) publish "$@" ;; *) sed -n '3,4p' "$0"; exit 2 ;; esac
