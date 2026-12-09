# Progress (overnight work, December 2026)

A working note for picking up again after a limit or a restart. Remove it before this branch is merged.

## Branches

- `t3/qol-android`: PR #228 to `main`. It holds the quality-of-life changes: search ↖, two-finger turning, the phone
  fixes, 1,229 station exteriors and the review fixes. Fixes found by a review go there.
- `t3/zurich-3d`: this branch, made from `t3/qol-android`. It holds the 3D work in Zürich, then whatever comes next.
- Push only these branches, never `main`.

## Done

- PR #228 is open. CI passes and it merges cleanly. Codex and Gemini reviewed it twice, and their findings are fixed:
  - station exteriors are tried again after zooming out;
  - tap areas no longer reach into the next row;
  - ↖ no longer takes back a word you typed;
  - a twist that starts with the fingers close together can turn the map;
  - a live update no longer snaps a sheet you are dragging.
- Merged here:
  - **Every building in Switzerland in 3D** on the tilted map (swissBUILDINGS3D from swisstopo, switch "Buildings in 3D").
    Seen in the APK on the emulator at Zürich HB.
  - **A buzz before your stop** while you follow a trip (switch "Vibrate before your stop").
  - **Home and Work shortcuts** on the app's icon (`#go=home`, `#go=work`). Tested in the APK, from a cold start and
    while the app is open.
  - **Six more detailed stations**: Winterthur, Oerlikon, Olten, Aarau, Chur and Zollikofen.
  - **Share a place with the app** (Android's share sheet, `geo:` links, the web app's `share_target`): the trip there.
    Tested in Chrome and the APK.
  - **Reminders with the screen off** (APK only: a native `Remind` plugin with exact alarms): a bell to be told when
    to leave, and your stop while the app is out of sight. Tested on the emulator.
  - **Translation**: place names and addresses in the place sheet stay as written and are not sent to Google.
- Fixed from the two building reviews: the redraw loop that kept the map from resting, the crash after a lost WebGL
  context, GL leaks, the cache count, a worker or tileset that fails. Checked on the emulator.
- **Trip on the lock screen** (APK): a quiet notification with the trip's live line while you follow it.
- Fixed from Gemini's review of sharing and reminders:
  - a reminder is for one departure;
  - reminders are kept across a restart;
  - a reminder never comes twice;
  - Start asks for the permission to notify;
  - shared text is read more carefully: map links, addresses over several lines, no coordinates read out of prose.
- **The app started again by Android** opens what was open (a journey, followed too) instead of the bare map
  (`resume.ts`, `?resume=1`). Checked on the emulator by killing the process.
- **Larger text** (Android's font size): the journey's live row and the action bar fit at 130 %. A change of the
  font size no longer restarts the app.
- **No connection**: journeys and departures say so, and load by themselves once the phone is online again.
- **Sharing**:
  - Santiago is left out of its own share sheet.
  - A journey link passed on in a chat and shared to the app opens that journey.
- **"Stop following"** on the trip's lock-screen notification. It doesn't open the app.
- Gemini's second review (reminders v2, resume, larger text): all 15 findings fixed. Among them:
  - the app starts at its link or `?resume=1` (Capacitor's start path), so no start page loads first;
  - a trip that ended over half an hour ago is no longer followed again.
- Merged `zurich-stations-3d`: Stadelhofen, Hardbrücke, Enge, Wiedikon, Wipkingen, Tiefenbrunnen and Stettbach in 3D,
  plus exteriors for 13 stations. Altstetten and Flughafen were skipped (OSM's data is not good enough there).
- Merged `buildings-3d-fixes`: all 8 remaining building findings fixed. Data while following a ride is halved, slopes
  are placed right, frame spikes are gone, and the failure paths work.
- The APK wrapper is at `../Santiago-de-Claude-apk`, a local git repo with no remote. Build it with
  `node build-apk.mjs [ref] [--no-drive]`.
  - It registers the Home and Work shortcuts.
  - A link that arrives while the app is open loads without a reload.
  - The service worker runs in the APK, so a map seen before draws offline.

## Under way

- A Gemini review of `buildings-3d-fixes`.

## Next

1. Fix what the buildings review finds, then build a fresh APK into Drive. The last one is
   `santiago-t3-zurich-3d-20261209-2241-a35a50c7.apk`. It has everything above except `buildings-3d-fixes`.
2. Keep improving Android: the follow mode, offline use.
