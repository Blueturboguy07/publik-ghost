#!/bin/sh
# Builds GhostCore.xcframework for iPhone and the Apple-silicon simulator.
set -e
cd "$(dirname "$0")"
export IPHONEOS_DEPLOYMENT_TARGET=17.4
cargo build --release --target aarch64-apple-ios
cargo build --release --target aarch64-apple-ios-sim
rm -rf ../GhostCore.xcframework
xcodebuild -create-xcframework \
  -library target/aarch64-apple-ios/release/libghostcore.a -headers include \
  -library target/aarch64-apple-ios-sim/release/libghostcore.a -headers include \
  -output ../GhostCore.xcframework
