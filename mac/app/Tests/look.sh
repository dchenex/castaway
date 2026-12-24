#!/bin/bash
# Measures what the app does to pictures on their way to the TV. Opens no window. Results go to build/look.
set -euo pipefail
cd "$(dirname "$0")/.."
CORE=../../iphone; rm -rf build/look; mkdir -p build/look
swiftc -O -swift-version 5 Tests/look/main.swift "$CORE"/Video/{PhotoRenderer,VideoPipeline}.swift "$CORE"/StreamCore/*.swift "$CORE"/Broadcast/SampleAudio.swift -o build/look/look
cd build/look && ./look "$@"
