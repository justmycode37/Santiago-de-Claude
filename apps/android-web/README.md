# Santiago Web for Android

This Capacitor app opens the current web release from the APK at `https://localhost`.
The map needs a current Android System WebView with WebGL 2. Map tiles, journey planning
and live departures still need a connection. Android handles sharing, shortcuts, the
departures widget, barometer readings and scheduled trip reminders. Continuous GPS
tracking with the screen off isn't included.

The Android bridge, resources and Gradle wrapper are adapted from the Classic web
activity in `native-android-dev` (f4a77f07c). This app has its own package ID,
`app.omniroute.santiago.web`, so both versions can be installed together.

## Build

Use Node 22.18+, JDK 21 and an Android SDK with platform 37 and build tools 36.0.0.
From the repository root, with `ANDROID_HOME` pointing to that SDK, run

```sh
npm ci
npm ci --prefix apps/android-web
cd apps/android-web
./gradlew :app:testDebugUnitTest :app:assembleRelease
```

Gradle rebuilds the site in `apps/web/dist/` without local configuration and copies the app
assets into the APK. The Robolectric tests cover startup, bridge registration and
journey links. For phone testing, check location permissions, Back, tilted map
rendering, camera capture and reminders on the device.

Sign `app/build/outputs/apk/release/app-release-unsigned.apk` with Android's
`apksigner` before installing. For an update, increment `versionCode` in
`app/build.gradle` and use the same private key as the previous release.
Keep signing credentials outside the repository.

## Web updates

The main branch's Pages job runs `node apps/android-web/assets.mjs --publish` on the
finished site. It creates deterministic ZIPs under `android-v1/`, signs the list
of SHA-256 digests and publication time, and publishes it as `latest.json`.
The repository's Actions secret `SANTIAGO_OTA_KEY` holds a dedicated P-256 PEM
signing key. The APK pins the SHA-256 fingerprint of its public SPKI in
`ota-key.sha256`. Changing that trust anchor requires an APK update. Keep the v1
feed compatible with v1.1's native plugins. Use a separate feed for breaking changes.

The app checks three seconds after launch or resume, throttled to once per
30 minutes in the running process (five minutes after failure). It downloads
changed packs over HTTPS, including on mobile data. The first update expands
unchanged APK assets locally, using roughly 160 MiB of additional storage.
Subsequent releases reuse unchanged files through hard links. A partial update
cannot replace the running app. Android or native plugin changes need a new APK.

A staged release starts on the next fresh launch. Returning to an existing task
keeps the journey running. After a download, using Back from the map closes the
activity so the next launch picks up the update. The new page must report
`data-started` within 30 foreground seconds. A timeout recreates the activity
on the previous working release or the original APK. A crash before confirmation
has the same effect on restart. The rejected timestamp stays blocked. To revert
a confirmed release, publish the earlier web content as a new deployment.

For an integration test, build the APK assets first. Point `SANTIAGO_TEST_UPDATE`
at a newer signed feed directory where only the app pack differs (for example,
a Pages build with `version.js` added). Run from this directory without regenerating
the embedded release timestamp.

```sh
./gradlew :app:testDebugUnitTest -x :app:webAssets --rerun
```
