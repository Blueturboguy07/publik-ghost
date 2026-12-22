# publik ghost

Sets a simulated location on the phone that the app runs on.

| Part | Folder | What it is |
|---|---|---|
| iPhone app | `App/` | SwiftUI. One screen: map, search, one button. |
| Local tunnel | `Tunnel/`, `Shared/PacketLoop.swift` | Packet tunnel extension. Lets the app reach its own iPhone as a remote peer. |
| Core | `core/` | Rust. Pairing, developer tunnel, image mount, location service. Uses the MIT `idevice` library in `vendor/`. |
| Android app | `android/` | Kotlin. Uses the Android mock location API. |

## Build (iPhone)

```sh
core/build-xcframework.sh     # Rust core -> GhostCore.xcframework
xcodegen generate
xcodebuild -project PublikGhost.xcodeproj -scheme PublikGhost \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro Test' test
```

The simulator has no developer services. Launch with `-demo idle|connecting|ready|active|error|search` to see each screen state.

## How the iPhone app works

1. **Connect** starts the local tunnel. iOS asks for VPN permission one time.
2. The core connects to the pairing service of the iPhone at `10.7.0.1:49152`.
3. The first time, the app shows the pairing step. iOS 27 starts the pairing from Settings › Privacy & Security › Developer Mode: the app advertises `_remotepairing-pairable-host._tcp`, the person taps **publik ghost** there, and the iPhone connects to the app. The core saves the pairing file. A pairing request from the app to the iPhone gets "connection reset".
4. The core opens the developer tunnel and mounts the developer image if necessary.
5. **Set location** sends the map center to the location simulation service.
6. **Stop** clears the simulation. The real location comes back.

The iPhone must have Developer Mode on and Wi-Fi on.

### Installs signed with a free Apple ID (Iris)

Apple does not give a free Apple ID the packet tunnel permission, so `Tunnel/` cannot start there. The app reads its own profile (`SystemTunnel.isPermitted`). Without the permission, setup has one more step: the person adds a tunnel to the free WireGuard app and turns it on. WireGuard sends the packets for `10.7.0.1` to `127.0.0.1:51987`, and the core (`core/src/loopback.rs`) sends them back. No packet leaves the iPhone. Each install makes its own keys.

## Setup gate

The app shows nothing but setup until the iPhone is ready (`App/Setup.swift`, `App/SettingsGuide.swift`).

| Step | Shown when | How it ends |
|---|---|---|
| Update to iOS 27 | iOS is older than 27 | Only an update ends it. There is no other way in. |
| Turn on Developer Mode | The person has not confirmed it | The person taps **It is on**. If the core later reports that Developer Mode is off, the step comes back. |

Each step shows a small animation of the Settings app that taps the correct rows, the path as one line, and an **Open Settings** button. An app cannot read the Developer Mode switch and cannot open a specific Settings page, so the button opens Settings and the path tells the person where to go.

Simulator screenshots: `-demo setup-update`, `-demo setup-devmode`, `-demo setup-pair`, `-demo setup-wireguard`.

Xcode 26.2 has no iOS 27 SDK, so the iOS 27 rule is a check at run time (`GhostModel.minimumSystemVersion`). Set the deployment target to 27.0 when Xcode has the iOS 27 SDK.

`pairtool` and the lockdown path in the core stay for developer tests only. The app does not use them.

## Android

The Android app has the same screens, states, text, and route logic as the iPhone app.

| Item | Android |
|---|---|
| Setup step 1 | Turn on Developer options (Settings › About phone › Build number, 7 taps). |
| Setup step 2 | Select publik ghost as the mock location app (Settings › System › Developer options). |
| State check | The app reads both settings from Android. No confirm button. |
| Road path | OSRM (`RoutePath.kt`, `OsrmPlanner`), radius 1000 m, then 5000 m. |
| Map | MapLibre with OpenFreeMap tiles, in the colors of the iPhone map (`tools/make_map_style.py` makes the two styles). Light and dark. Glass panels blur the map (Haze). The app needs Android 12 or later. |
| Background | A foreground service and a wake lock keep the location and a route active with the screen off. |

Commands, from `android/`:

| Task | Command |
|---|---|
| Unit tests | `./gradlew :app:testDebugUnitTest` |
| Debug build | `./gradlew :app:assembleDebug` |
| Signed release APK and AAB | `./gradlew :app:assembleRelease :app:bundleRelease` |

The upload key is in `android/keys/` (git ignores it). Keep a copy of this folder: Google Play accepts updates only from the same key.

The emulator proof script is `android/ci/proof.py`. It runs on a GitHub Linux runner (`android/ci/proof.yml`).
