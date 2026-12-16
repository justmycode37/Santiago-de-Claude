# Local APK build and verification (Windows)

Two PowerShell scripts for a locally signed release APK that installs over earlier local builds
(same package `app.omniroute.santiago`, same local signing key, `-PsantiagoLocalSigning=true`).
The native build requires Android 8.0 or later (API 26). The earlier Classic wrapper supported API 22.
Keep the original debug keystore to install over a previous local build. `-ReferenceApk` verifies the
signer and version before delivery. If Android rejects an update, check the signer and version first.
Uninstalling an existing copy can remove saved trips and settings.
They need Windows PowerShell 5.1+, Node, Git, a JDK 17, the Android SDK (`ANDROID_HOME`, `sdk.dir` in
`android/local.properties`, or `-SdkRoot`) and `npm ci` done in the repo root and in `android/`.

| Script | Does |
| --- | --- |
| `Build-LocalApk.ps1` | web build, assets, Gradle tests + `assembleRelease`, verification, delivery |
| `Verify-Apk.ps1` | read-only: aapt badging, apksigner, SHA-256, optional upgrade check |
| `ApkTools.ps1` | shared helpers (dot-sourced) |

## Example

From the repo root (the execution policy flag applies to this process only):

```powershell
# Build, test, verify, and check that it can update the previous build.
powershell -NoProfile -ExecutionPolicy Bypass -File android\tools\Build-LocalApk.ps1 `
  -Label preview3 -ReferenceApk android\build\checkpoints

# Check any APK (file or folder = newest .apk) without building.
powershell -NoProfile -ExecutionPolicy Bypass -File android\tools\Verify-Apk.ps1 `
  android\build\deliveries -ReferenceApk android\build\checkpoints
```

`Build-LocalApk.ps1` runs, stopping at the first failure (non-zero exit code):

1. `node scripts/build.mts --release` and `node android/tools/assets.mjs` (repo root)
2. `gradlew.bat :app:testDebugUnitTest :app:assembleRelease -PsantiagoLocalSigning=true -PsantiagoRevision=<short git sha>`
3. aapt badging and apksigner on the result: package, `versionName` ends in the revision, not debuggable, signature valid
4. with `-ReferenceApk`: same package, same signer certificate, `versionCode` not lower (otherwise nothing is delivered)
5. delivery to `android\build\deliveries\Santiago-<versionName>[-<Label>][-dirty].apk`, plus `.sha256` and `.json`

Useful options: `-SkipTests`, `-SkipWebAssets` (reuse the assets from the last run), `-GradleArgs`,
`-OutputDir`, `-JavaHome`, `-SdkRoot`, `-BuildToolsVersion`, `-PassThru`.

## Widget preview

Android 12 and later render the preview layout. To refresh the image for older launchers after changing the layout,
run `./gradlew :app:testDebugUnitTest --tests '*BoardWidgetLayoutTest.legacyPickerPreview' -PsantiagoScreens`
from `android/`. Review `app/build/reports/screens/board_preview.png` before copying it to
`app/src/main/res/drawable-xhdpi/board_preview.png`.

## Safety

- The web step regenerates `dist/`. Android assets and Gradle outputs go in the build directories.
  Deliveries stay in `android/build/deliveries/` by default. The scripts leave Git and installed apps alone.
- A delivered APK is never overwritten: an identical file is reused, a different one with the same name gets
  `-2`, `-3`, ... The `.sha256`/`.json` files are never replaced either.
- JDK 17 is preferred over `JAVA_HOME` if both exist (`SANTIAGO_JAVA_HOME` or `-JavaHome` overrides).
- Installing on a device is not part of these scripts; use the printed path and SHA-256.
