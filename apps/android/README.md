# Santiago for Android

The launcher opens a Kotlin and Jetpack Compose journey planner. The map uses MapLibre
Native with OpenGL ES. The station and terrain viewers render their own geometry.
See the [feature and upgrade guide](../../docs/android-parity.md).

## Install an update

Release APKs support Android 8.0 or newer (`arm64-v8a`, `armeabi-v7a` and `x86_64`). Leave Santiago installed, open the new APK and choose
**Update**. A local update must match the package `app.omniroute.santiago` and the
signing certificate of the copy on the phone. Check it against your earlier APK with
[Verify-Apk.ps1](tools/Verify-Apk.ps1). Keep the existing installation and its data
if Android rejects the update. A build signed on another machine may need the
original signing key.

## Build

Use JDK 17, Android SDK platform 37, the Android SDK build tools and Node 22.18 or later.
The map's native layer host also needs the NDK and CMake at the versions pinned in
`app/build.gradle`: `sdkmanager "ndk;28.2.13676358" "cmake;3.22.1"`.
The Android Gradle project is in this directory. From the repository root, run the
following in PowerShell.

```powershell
npm ci
npm ci --prefix apps/android
npm run assets --prefix apps/android
Set-Location apps\android
.\gradlew.bat :app:testDebugUnitTest :app:assembleDebug
```

Regenerate the assets after a clean, when data changes or when adding UI text.
The first run downloads and verifies the camera models. Later runs reuse the verified
copies in the repository's `node_modules/.cache/hf-models/`.
On Windows the [local release script](tools/BUILD.md) prepares the offline data, runs
the tests, builds an optimized APK with the local signing key, checks the previous
APK and writes a checksum and machine-readable metadata alongside the result.
Keep developer keys and APKs out of Git.

## Another server

The app asks the server named in [`shared/server.json`](../../shared/server.json). A developer can point a debug build at another one
([deploy/README.md](../../deploy/README.md)), from `apps/android/`:

```powershell
.\gradlew.bat :app:assembleDebug "-PsantiagoEngine=https://my-engine.example:8480"
```

Release builds use the shared server.

## The engine in the app

Before building a release, run `tools/build-engine.sh` (Git Bash on Windows, needs [Rust](https://rustup.rs)).
Debug builds warn for each ABI missing [the engine](docs/engine.md), including debug-only `x86`. On those devices
the server plans trips, prices are unavailable and the [camera](../../docs/ar-matching.md) cannot identify stops or departures.
The unit tests ask the same Rust code on the computer (`SharedRules.kt` builds it), so they need Rust too.

## Code and checks

- `app/src/main/kotlin/app/omniroute/santiago/` contains the native screens, map,
  location service and journey logic. `MainActivity` receives links and handles
  permissions. `Planner` owns the navigation stack and planning requests.
- `app/src/main/cpp/` is the small C++ host that lets Kotlin draw inside MapLibre's
  frame (`rendering/MapLayerBridge.kt`). The tilted map's buildings and stations use it,
  and so do the live vehicles and the position marker.
- `protocol/` generates lite Java messages from the existing Kante schema.
- [tools/assets.mjs](tools/assets.mjs) packages offline data directly from the repository and model cache.
- Pictures of the app in an emulator, without a phone or Java on your computer:
  `gh workflow run android.yml --ref <branch> -f steps="back; wait 20; shot map"`
  (steps: `tools/pictures.py`), then `gh run download <id> -n android-pictures`.
- `app/src/test/` contains JVM and Robolectric tests. Adding `-PsantiagoScreens`
  to the test command writes Compose captures under `app/build/reports/screens/`.
  The GL surfaces, camera and platform location providers still need device checks.
- [Performance and battery](../../docs/android-performance.md) explains what may draw when, and how to
  measure a change.
- After preparing assets, run `node apps/android/tools/test-assets.mjs` from the repository root.
  Check translations with `node apps/android/tools/audit-native-i18n.mjs --strict` and
  `node apps/android/tools/translation-keys.mjs --self-test`.
- [Android CI](../../.github/workflows/android.yml) runs these checks and verifies the release APK contains
  the offline data and the engine for all three supported architectures.
