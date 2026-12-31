# publik ghost

Sets a simulated location on the phone that the app runs on.

| Part | Folder | What it is |
|---|---|---|
| iPhone app | `App/` | SwiftUI. A map with a sheet: search, saved places, **Set Location**, **Drive**, **Stop**. |
| Local VPN | `App/LocalTunnel.swift`, `App/Loopback.swift`, `clash-mi/ghost.yaml` | The free App Store app Clash Mi lets the app reach its own iPhone. Ghost has no VPN extension, so a free Apple ID can sign it. |
| Core | `core/` | Rust. Pairing, developer tunnel, image mount, location service. Uses the MIT `idevice` library in `vendor/`. |
| Android app | `android/` | Kotlin. Uses the Android mock location API. |

## Contributors

- [Aadi](https://github.com/aadisang) designed and built the iPhone map, place search, voice search, saved places and setup screens of version 1.2.0.

## Build (iPhone)

```sh
core/build-xcframework.sh     # Rust core -> GhostCore.xcframework
xcodegen generate
xcodebuild -project PublikGhost.xcodeproj -scheme PublikGhost \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro Test' test
```

The simulator has no developer services. Launch with `-demo idle|connecting|ready|active|error|search` to see each screen state.

## How the iPhone app works

1. **Connect** checks the local VPN with a short TCP connection to `10.7.0.1:49152`. If the VPN is off, the app opens `clashmi://connect` and continues when the person comes back.
2. The core connects to the pairing service of the iPhone at `10.7.0.1:49152`.
3. The first time, the app shows the pairing step. iOS 27 starts the pairing from Settings › Privacy & Security › Developer Mode: the app advertises `_remotepairing-pairable-host._tcp`, the person taps **publik ghost** there, and the iPhone connects to the app. The core saves the pairing file. A pairing request from the app to the iPhone gets "connection reset".
4. The core opens the developer tunnel and mounts the developer image if necessary.
5. A tap on the map drops a pin. **Set Location** sends the pin to the location simulation service. **Drive** follows the roads to the pin.
6. **Stop** clears the simulation. The real location comes back.

The iPhone must have Developer Mode on and Wi-Fi on.

## Search and saved places

The search takes a name, coordinates, or an Apple Maps link that has a pin. The short links of iOS 26 and later (`maps.apple/p/...`) have no place in them, and the app says so. The microphone uses the speech recognition of the iPhone itself. Home, Work and favorites stay on the iPhone (`App/Places.swift`). Recent places go away when the app closes.

## Setup steps

The app opens on the map after sign-in. The setup steps show in front of the map when the person taps **Connect** and the iPhone is not ready (`App/Setup.swift`, `App/SettingsGuide.swift`). A close button goes back to the map. When the last step is complete, the app goes back to the map and connects.

| Step | Shown when | How it ends |
|---|---|---|
| Update to iOS 27 | iOS is older than 27 | Only an update ends it. The app cannot connect on an older iOS. |
| Download Clash Mi | Clash Mi is not installed | The person comes back with Clash Mi installed. |
| Copy these 2 into Clash Mi | The person has not confirmed it | The person pastes the link and the name into Clash Mi and taps **I pasted both**. The app cannot read the profiles of Clash Mi. |
| Turn on the VPN | The VPN did not work yet, or Connect could not turn it on | `10.7.0.1` answers. A green check shows. |
| Turn on Developer Mode | The person has not confirmed it | The person taps **Developer Mode is on**. If the core later reports that Developer Mode is off, the step comes back. |
| Pair this iPhone | The app has no pairing file | The person taps **publik ghost** in Settings. If the iPhone later refuses the pairing, the step comes back. A broken connection keeps the pairing: the app tries again, and the map then shows **Pair again**. |

Each step lists what to tap, in order. **Show walkthrough** opens a small animation of the screens. The main button opens Settings, the App Store or Clash Mi. An app cannot read the Developer Mode switch and cannot open a specific Settings page, so the button opens Settings and the list tells the person where to go.

Simulator screenshots: `-demo setup-update`, `setup-get`, `setup-profile`, `setup-vpn`, `setup-vpn-off`, `setup-vpn-other`, `setup-vpn-profile`, `setup-vpn-done`, `setup-devmode`, `setup-pair`. Add `-demo-page 0` (or 1, 2) to hold the animation on one screen.

## Report a Bug

The round bug button is at the top right of the sign-in page, the map, and the setup steps. The same page opens from the menu of the app's icon (long press). `App/PublikReport.swift` has the page and the call. One time for each install, the page "Found a bug? Have an idea?" shows this button (`FeedbackStep` in `App/MapScreen.swift`). The report has the slug `ghost-ios`, because `ghost` is the desktop app on publik.

A report never has the place of the person: no search text, no coordinates, no route. An error text of the core gets `#` for each number (`PublikReport.coreMessage`).

## Release (iPhone)

1. Raise `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml`. Run `xcodegen generate` (`App/publik-app-token.txt` must exist, git ignores it). Merge to `main`.
2. Run `gh workflow run release-files.yml -R Blueturboguy07/publik-ghost --ref main`. It makes `PublikGhost-<version>.ipa` with `tools/release-ipa.sh` and puts it into a draft release.
3. Look at the draft, write the notes, and publish it.

## Clash Mi profile

`clash-mi/ghost.yaml` must be public at `https://publikhq.com/ghost/ghost.yaml` (`ClashMi.profile`). Only `10.7.0.1` and the addresses of the VPN itself go into the VPN. Clash Mi always becomes the DNS server of the iPhone while its VPN is on; the profile sends DNS to 1.1.1.1 and 8.8.8.8. **Open Clash Mi** opens the empty form "Add Profile Link" (`clashmi://install-config?url=%20&overwrite=false`), and the person pastes the two values. `overwrite=false` is necessary: with its own settings, Clash Mi answers DNS questions with addresses (172.19.0.0/16) that the profile does not route, so no website opens. A person who opens the form by hand must set **Core Overwrite** to **Built-in - No Overwrite**.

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
