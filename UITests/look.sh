# Test only. Pictures of the setup step with the two Copy buttons, before (live code) and after.
set -u
mkdir -p pictures
build() { # folder name
  sed -i '' 's/@State private var copied: String?/@State private var copied: String? = UserDefaults.standard.string(forKey: "demo-copied")/' "$1/App/Setup.swift"; grep -c demo-copied "$1/App/Setup.swift"
  (cd "$1" && xcodebuild build -project PublikGhost.xcodeproj -scheme PublikGhost -configuration Debug -destination "generic/platform=iOS Simulator" -derivedDataPath dd -quiet CODE_SIGNING_ALLOWED=NO ARCHS=arm64 2>&1 | grep -E "error|FAILED" | head -20)
  find "$1/dd/Build/Products" -name "*.app" -maxdepth 2 | head -1
}
git worktree add -q old 5ca722e; git worktree add -q new HEAD
OLD=$(build old | tail -1); NEW=$(build new | tail -1); echo "old=$OLD new=$NEW"
shot() { # device name folder appearance size state more...
  local d=$1 n=$2 look=$3 size=$4 state=$5; shift 5
  xcrun simctl ui "$d" appearance "$look"; xcrun simctl ui "$d" content_size "$size"
  xcrun simctl launch --terminate-running-process "$d" com.publikhq.ghost -demo "$state" "$@" >/dev/null; sleep 5
  xcrun simctl io "$d" screenshot "pictures/$n.png" >/dev/null 2>&1; sips -Z 1000 -s format jpeg "pictures/$n.png" --out "pictures/$n.jpg" >/dev/null; rm "pictures/$n.png"
}
look() { # phone ios
  local d; d=$(PHONE="$1" IOS="$2" python3 UITests/sim.py) || return 0; local p=${1// /}
  xcrun simctl boot "$d"; xcrun simctl bootstatus "$d" -b | tail -1
  for v in old new; do
    [ $v = old ] && app=$PWD/$OLD || app=$PWD/$NEW
    xcrun simctl install "$d" "$app"
    shot "$d" "$p-$v-1 dark" dark large setup-profile
    shot "$d" "$p-$v-2 light copied" light large setup-profile -demo-copied Remark
    shot "$d" "$p-$v-3 XXXL copied" light extra-extra-extra-large setup-profile -demo-copied Remark
    shot "$d" "$p-$v-4 AX5" light accessibility-extra-extra-extra-large setup-profile
    shot "$d" "$p-$v-5 AX5 copied dark" dark accessibility-extra-extra-extra-large setup-profile -demo-copied "Clash Profile Link"
    shot "$d" "$p-$v-6 AX1" light accessibility-medium setup-profile -demo-copied Remark
    shot "$d" "$p-$v-7 map dark" dark large idle
  done
  xcrun simctl shutdown "$d"
}
look "iPhone 16 Pro" 18
look "iPhone SE" 18
look "iPhone 17 Pro" 26
ls pictures
