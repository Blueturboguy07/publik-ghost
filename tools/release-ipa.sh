#!/bin/bash
# release-ipa.sh <folder>: makes PublikGhost-<version>.ipa, the iPhone file of a release.
#
# A Release build for a device (arm64), with an ad hoc signature: no Apple certificate and no profile.
# Iris signs the app again for the person and installs it.
# The app needs the publik app token. It comes from PUBLIK_APP_TOKEN. When that is empty, the script takes
# the token from the file of the newest release. It never prints the token.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p "$1"
out="$(cd "$1" && pwd)"
work="$(mktemp -d)"
fail() { echo "::error::$*"; exit 1; }

# The version is in project.yml. The Xcode project comes from it (xcodegen generate).
version="$(sed -n 's/^ *MARKETING_VERSION: "\(.*\)"$/\1/p' project.yml)"
build="$(sed -n 's/^ *CURRENT_PROJECT_VERSION: "\(.*\)"$/\1/p' project.yml)"
[ -n "$version" ] && [ -n "$build" ] || fail "project.yml has no version."

token=App/publik-app-token.txt
if [ -n "${PUBLIK_APP_TOKEN:-}" ]; then
  printf '%s' "$PUBLIK_APP_TOKEN" > "$token"
elif [ ! -s "$token" ]; then
  gh release download -R Blueturboguy07/publik-ghost --pattern '*.ipa' --output "$work/last.ipa"
  unzip -p "$work/last.ipa" 'Payload/*.app/publik-app-token.txt' > "$token"
fi
[ "$(head -c 4 "$token")" = "pat_" ] || fail "The publik app token does not start with pat_."

xcodebuild -version
xcodebuild archive -project PublikGhost.xcodeproj -scheme PublikGhost -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$work/app.xcarchive" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" -quiet

mkdir "$work/Payload"
app="$work/Payload/publik ghost.app"
ditto "$work/app.xcarchive/Products/Applications/publik ghost.app" "$app"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict "$app"

# The checks. A wrong file never leaves this script.
value() { /usr/libexec/PlistBuddy -c "Print :$1" "$app/Info.plist"; }
binary="$app/publik ghost"
strings -a "$binary" > "$work/strings.txt"
otool -L "$binary" > "$work/links.txt"
[ "$(value CFBundleIdentifier)" = "com.publikhq.ghost" ] || fail "The bundle id is $(value CFBundleIdentifier)."
[ "$(value CFBundleShortVersionString) ($(value CFBundleVersion))" = "$version ($build)" ] ||
  fail "The Xcode project does not have the version $version ($build). Run: xcodegen generate"
[ "$(lipo -archs "$binary")" = "arm64" ] || fail "The app is not arm64 only."
grep -q '^https://publikhq.com/api/report$' "$work/strings.txt" || fail "The app has no address for bug reports."
if grep -q 'PUBLIK_API_BASE_URL' "$work/strings.txt"; then fail "The app has the test hooks."; fi
# An app that needs SwiftUICore closes at its start on iOS 17.
if grep 'SwiftUICore' "$work/links.txt"; then fail "The app needs SwiftUICore."; fi

ipa="$out/PublikGhost-$version.ipa"
rm -f "$ipa"
(cd "$work" && zip -qry -X "$ipa" Payload)
unzip -l "$ipa"
echo "$(value CFBundleIdentifier) $version ($build), iOS $(value MinimumOSVersion) or later, $(value DTSDKName), Xcode $(value DTXcode)"
shasum -a 256 "$ipa"
