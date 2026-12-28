# Santiago for Android

The launcher opens a Kotlin and Jetpack Compose journey planner. The map uses MapLibre
Native with OpenGL ES. The station and terrain viewers render their own geometry.
The same APK includes the Classic web app. Use **Open web version** to switch to
Classic, then use Android Back to return. See the [feature and upgrade guide](../../docs/android-parity.md).

## Install an update

Use Android 8.0 or newer. Leave Santiago installed, open the new APK and choose
**Update**. A local update must match the package `app.omniroute.santiago` and the
signing certificate of the copy on the phone. Check it against your earlier APK with
[Verify-Apk.ps1](tools/Verify-Apk.ps1). Keep the existing installation and its data
if Android rejects the update. A build signed on another machine may need the
original signing key.

The first native launch reads earlier settings and saved items on the device.
The Classic map keeps its own origin and synchronizes shared settings and libraries
when you move between the two views.

## Build

Use JDK 17, Android SDK platform 37, the Android SDK build tools and Node 22.18 or later.
The map's native layer host also needs the NDK and CMake at the versions pinned in
`app/build.gradle`: `sdkmanager "ndk;28.2.13676358" "cmake;3.22.1"`.
The Android Gradle project is in this directory. From the repository root, run the
following in PowerShell.

```powershell
npm ci
npm ci --prefix apps/android
node apps/web/scripts/build.mts --release
node apps/android/tools/assets.mjs
Set-Location apps\android
.\gradlew.bat :app:testDebugUnitTest :app:assembleDebug
```

Regenerate the assets after a clean, when web data changes or when adding UI text.
On Windows the [local release script](tools/BUILD.md) builds the web assets, runs
the tests, builds an optimized APK with the local signing key, checks the previous
APK and writes a checksum and machine-readable metadata alongside the result.
Keep developer keys and APKs out of Git.

## Another server

The app asks the server named in [`shared/server.json`](../../shared/server.json). A developer can point a debug build at another one
([deploy/README.md](../../deploy/README.md)), from `apps/android/`:

```powershell
.\gradlew.bat :app:assembleDebug "-PsantiagoEngine=https://my-engine.example:8480"
```

Classic and the short links of that server go with it. Release builds do not read the property.

## The engine in the app

`tools/build-engine.sh` (Git Bash on Windows; needs [Rust](https://rustup.rs)) builds the team's engine for the phone, and the next build of the app
takes it in: trips are then planned on the phone, with the server beside it. Without it the app asks the server everything.
[How it works](docs/engine.md).

The same library answers the rules all apps share, such as what the AR camera makes of a sign or a vehicle's display
([docs/ar-matching.md](../../docs/ar-matching.md)). Without it, or on a phone with 32 bits, the camera names nothing it reads.
The unit tests ask the same Rust code on the computer (`SharedRules.kt` builds it), so they need Rust too.

## Code and checks

- `app/src/main/kotlin/app/omniroute/santiago/` contains the native screens, map,
  location service and journey logic. `MainActivity` receives links and handles
  permissions. `Planner` owns the navigation stack and planning requests.
- `app/src/main/cpp/` is the small C++ host that lets Kotlin draw inside MapLibre's
  frame (`rendering/MapLayerBridge.kt`). The tilted map's buildings and stations use it,
  and so do the live vehicles and the position marker.
- `protocol/` generates lite Java messages from the existing Kante schema.
- `compat/` builds the pinned Capacitor bridge for `WebActivity`. Its local assets
  share the station, image, language, event and map data shipped in the APK.
- `app/src/test/` contains JVM and Robolectric tests. Adding `-PsantiagoScreens`
  to the test command writes Compose captures under `app/build/reports/screens/`.
  The GL surfaces, camera and platform location providers still need device checks.
- [Performance and battery](../../docs/android-performance.md) explains what may draw when, and how to
  measure a change.
- From the repository root run `node apps/android/tools/audit-native-i18n.mjs --strict`,
  `node apps/android/tools/translation-keys.mjs --self-test` and
  `node apps/android/tools/test-classic-handoff.mjs` for the cross-platform checks.
- [`.github/workflows/android.yml`](../../.github/workflows/android.yml) runs all of this and builds the APK on every pull
  request that changes this folder or what it reads of the website (`tools/web-source.mjs`, `tools/stations.mjs`).
