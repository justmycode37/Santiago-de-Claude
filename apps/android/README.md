# Santiago for Android

Native Kotlin, Jetpack Compose, Material 3, and MapLibre Native client for the shared Kante transit engine.
See the [feature parity guide](../../docs/android-parity.md).

## Build and test

Requirements: JDK 17+ and Android SDK platform 37 (no Node, NDK, or CMake required).
Gradle automatically bundles `shared/i18n/{de,fr,it}.json` and extracts line colours from `apps/web/src/line-color-data.ts`.

```powershell
Set-Location apps\android
.\gradlew.bat :app:testDebugUnitTest :app:assembleDebug
```

Build a release APK (unsigned, or signed with the local debug key via `-PsantiagoLocalSigning=true`):

```powershell
.\gradlew.bat :app:assembleRelease -PsantiagoLocalSigning=true
```

## Another server

By default, the app talks to the engine URL in [`shared/server.json`](../../shared/server.json).
Debug builds can point at another HTTPS Kante server ([deploy/README.md](../../deploy/README.md)):

```powershell
.\gradlew.bat :app:assembleDebug "-PsantiagoEngine=https://my-engine.example:8480"
```

## Structure

- `protocol/` compiles `engine/proto/kante/v1/engine.proto` into Java lite protobufs.
- `app/src/main/kotlin/app/omniroute/santiago/api/` implements gRPC-Web wire framing, `KanteClient`, Swiss formatting, and share links.
- `app/src/main/kotlin/app/omniroute/santiago/data/` implements `SharedPreferences` persistence and i18n asset loading.
- `app/src/main/kotlin/app/omniroute/santiago/live/` implements the live-follow foreground notification service.
- `app/src/main/kotlin/app/omniroute/santiago/ui/` implements the Material 3 Compose screens, ViewModel, and MapLibre map pane.
- `app/src/test/` contains JVM unit, ViewModel, and Robolectric Compose UI tests.
- [Android CI](../../.github/workflows/android.yml) runs unit tests and release APK packaging on pull requests.
