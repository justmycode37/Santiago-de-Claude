# Local APK build and verification (Windows)

Two PowerShell scripts for a locally signed release APK that installs over earlier local builds
(same package `app.omniroute.santiago`, same local signing key, `-PsantiagoLocalSigning=true`).
The native build requires Android 8.0 or later (API 26). The earlier Classic wrapper supported API 22.
Keep the original debug keystore to install over a previous local build. `-ReferenceApk` verifies the
signer and version before delivery. If Android rejects an update, check the signer and version first.
Uninstalling an existing copy can remove saved trips and settings.
They need Windows PowerShell 5.1+, Node, Git, a JDK 17, the Android SDK (`ANDROID_HOME`, `sdk.dir` in
`apps/android/local.properties`, or `-SdkRoot`) and `npm ci` done in the repo root and in `apps/android/`.
The SDK also needs the NDK 28.2.13676358 and CMake 3.22.1 (`sdkmanager "ndk;28.2.13676358" "cmake;3.22.1"`).
Before building a release, run `apps/android/tools/build-engine.sh` in Git Bash from the repo root with [Rust](https://rustup.rs)
installed. This builds the required libraries for `arm64-v8a` and `x86_64`. To build for just one, pass its name to
the shell script and the matching `-GradleArgs '-PsantiagoAbi=arm64-v8a'` to the PowerShell build.

| Script | Does |
| --- | --- |
| `Build-LocalApk.ps1` | web build, assets, Gradle tests + `assembleRelease`, verification, delivery |
| `Verify-Apk.ps1` | read-only: aapt badging, apksigner, SHA-256, optional upgrade check |
| `ApkTools.ps1` | shared helpers (dot-sourced) |

## Example

From the repo root (the execution policy flag applies to this process only):

```powershell
# Build, test, verify, and check that it can update the previous build.
powershell -NoProfile -ExecutionPolicy Bypass -File apps\android\tools\Build-LocalApk.ps1 `
  -Label preview3 -ReferenceApk apps\android\build\checkpoints

# Check any APK (file or folder = newest .apk) without building.
powershell -NoProfile -ExecutionPolicy Bypass -File apps\android\tools\Verify-Apk.ps1 `
  apps\android\build\deliveries -ReferenceApk apps\android\build\checkpoints
```

`Build-LocalApk.ps1` runs, stopping at the first failure (non-zero exit code):

1. `node apps/web/scripts/build.mts --release` and `node apps/android/tools/assets.mjs` (repo root)
2. `gradlew.bat :app:testDebugUnitTest :app:assembleRelease -PsantiagoLocalSigning=true -PsantiagoRevision=<short git sha>`
3. aapt badging and apksigner on the result: package, `versionName` ends in the revision, not debuggable, signature valid
4. with `-ReferenceApk`: same package, same signer certificate, `versionCode` not lower (otherwise nothing is delivered)
5. delivery to `apps\android\build\deliveries\Santiago-<versionName>[-<Label>][-dirty].apk`, plus `.sha256` and `.json`

Useful options: `-SkipTests`, `-SkipWebAssets` (reuse the assets from the last run), `-GradleArgs`,
`-OutputDir`, `-JavaHome`, `-SdkRoot`, `-BuildToolsVersion`, `-PassThru`.

## Widget preview

Android 12 and later render the preview layout. To refresh the image for older launchers after changing the layout,
run `./gradlew :app:testDebugUnitTest --tests '*BoardWidgetLayoutTest.legacyPickerPreview' -PsantiagoScreens`
from `apps/android/`. Review `app/build/reports/screens/board_preview.png` before copying it to
`app/src/main/res/drawable-xhdpi/board_preview.png`.

## Reproducing the app baseline profile

The app profile in `app/src/main/baseline-prof.txt` supplements the profiles supplied by
AndroidX. The inputs come from ART on an API 37 test emulator. Regenerate them after
substantial changes to start-up, map handling or the journey screens.

1. Prepare the web and native assets with the steps above. From `android`, build a
   capture APK with `.\gradlew.bat -I tools/profile-capture.init.gradle :app:assembleRelease -PsantiagoLocalSigning=true -PsantiagoRevision=profile -PsantiagoAbi=x86_64`.
   Use this APK only on an isolated x86-64 test emulator. The init script keeps method
   names readable and disables shrinking for this invocation.
2. Install it, open the map and let the app reach idle. Save a profile after each stage
   on the same APK. Start with launch, then move around Bern, open a toilet pin and
   toggle the toilet layer. Open Settings and move a glass slider. Search for toilets and open a result. Plan a journey,
   inspect its directions and open the station viewer. Finally pan the 3D terrain map.
   The following PowerShell fragment saves one stage, using the selected test emulator.

```powershell
$stage = 'startup' # then 'map', 'settings', 'search', 'journey', 'relief'
$package = 'app.omniroute.santiago'
$apk = 'app/build/outputs/apk/release/app-release.apk'
adb -e shell cmd package dump-profiles --dump-classes-and-methods $package
adb -e shell cmd package snapshot-profile $package
adb -e pull "/data/misc/profman/$package.prof" "build/$stage.prof"
& "$env:ANDROID_HOME/cmdline-tools/latest/bin/profgen.bat" dumpProfile -a $apk `
  -p "build/$stage.prof" -o "build/$stage.txt"
```

3. Run `node tools/baseline-profile.mjs --write build/startup.txt build/map.txt build/settings.txt build/search.txt build/journey.txt build/relief.txt`.
   The script selects measured classes and methods of Santiago and of the map, network and
   protobuf libraries, merges flags and discards
   unstable generated names. Keep the raw profile dumps in the ignored build directory.
4. Build the regular release with `Build-LocalApk.ps1`. Inspect `assets/dexopt/baseline.prof`
   in that APK using `profgen dumpProfile` with the release APK and its matching
   `app/build/outputs/mapping/release/mapping.txt` passed via `-m`. Check the decoded
   output for app classes alongside the library entries.

## Timing a place tap

Use a release build in a repeatable location. At Bern station, enable the toilets layer,
keep the map still and wait for the pin to appear. Record a short Android system trace with
input, view and frame timeline data. Tap the same visible pin three times, dismissing the
card with system Back between taps. Avoid swipes, double taps and other touchscreen input.

Run [tap-latency.sql](tap-latency.sql) in Perfetto. Check that the number of rows matches
the taps and that each has two touchscreen events. Keep the first result separate from warm
repeats. Compare the release handler, main frame and presentation times on the same device
and refresh rate. The presentation column measures the next app frame after finger-up.
An animation can produce that frame, so check the visible result with a capture too.
Record the search category and result pin separately from the home map. Those paths open
a list and a place sheet respectively.

## Safety

- The web step regenerates `apps/web/dist/`. Android assets and Gradle outputs go in the build directories.
  Deliveries stay in `apps/android/build/deliveries/` by default. The scripts leave Git and installed apps alone.
- A delivered APK is never overwritten: an identical file is reused, a different one with the same name gets
  `-2`, `-3`, ... The `.sha256`/`.json` files are never replaced either.
- JDK 17 is preferred over `JAVA_HOME` if both exist (`SANTIAGO_JAVA_HOME` or `-JavaHome` overrides).
- Installing on a device is not part of these scripts; use the printed path and SHA-256.
