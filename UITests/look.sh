# Test only. Pictures of the setup step with the two Copy buttons, before (live code) and after.
set -u
mkdir -p pictures
build() { # folder name.
  printf "pat_made_up_for_a_test" > "$1/App/publik-app-token.txt" # git ignores the real one; the project cannot build with no file
  # Shows each error and stops the job when there is no app.
  sed -i '' 's/@State private var copied: String?/@State private var copied: String? = UserDefaults.standard.string(forKey: "demo-copied")/' "$1/App/Setup.swift"; echo "demo lines: $(grep -c demo-copied "$1/App/Setup.swift")"
  (cd "$1" && xcodebuild build -project PublikGhost.xcodeproj -scheme PublikGhost -configuration Debug -destination "id=$FIRST" -derivedDataPath dd > ../$1.log 2>&1); echo "xcodebuild $1: $?"
  grep -E "error:|BUILD FAILED|BUILD SUCCEEDED" "$1.log" | sort -u | head -20
  [ -f "$1/dd/Build/Products/Debug-iphonesimulator/publik ghost.app/Info.plist" ] || { tail -40 "$1.log"; exit 1; }
}
FIRST=$(PHONE="iPhone SE" IOS=18 python3 UITests/sim.py)
xcrun simctl boot "$FIRST"; xcrun simctl bootstatus "$FIRST" -b | tail -1
git worktree add -q old 5ca722e; git worktree add -q new HEAD
build old; build new; APP="dd/Build/Products/Debug-iphonesimulator/publik ghost.app"; OLD="old/$APP"; NEW="new/$APP"
shot() { # device name folder appearance size state more...
  local d=$1 n=$2 look=$3 size=$4 state=$5; shift 5
  xcrun simctl ui "$d" appearance "$look"; xcrun simctl ui "$d" content_size "$size"
  xcrun simctl launch --terminate-running-process "$d" com.publikhq.ghost -demo "$state" "$@" || { echo "no launch: $n"; exit 1; }; sleep 5
  xcrun simctl io "$d" screenshot "pictures/$n.png" >/dev/null 2>&1; sips -Z 1000 -s format jpeg "pictures/$n.png" --out "pictures/$n.jpg" >/dev/null; rm "pictures/$n.png"
}
look() { # phone ios
  local d; d=$(PHONE="$1" IOS="$2" python3 UITests/sim.py) || return 0; local p=${1// /}
  xcrun simctl boot "$d" 2>/dev/null; xcrun simctl bootstatus "$d" -b | tail -1
  for v in old new; do
    [ $v = old ] && app=$PWD/$OLD || app=$PWD/$NEW
    xcrun simctl install "$d" "$app" || exit 1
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
look "iPhone SE" 18
look "iPhone 17 Pro" 26
ls pictures
