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
- The APK wrapper is at `../Santiago-de-Claude-apk`, a local git repo with no remote. Build it with
  `node build-apk.mjs [ref] [--no-drive]`.
  - It registers the Home and Work shortcuts.
  - A link that arrives while the app is open loads without a reload.
  - The service worker runs in the APK, so a map seen before draws offline.
  - The last APK in Drive is `santiago-t3-qol-android-20261209-2002-9d467412.apk`.

## Under way

- Two reviews of the buildings, one by Gemini and one by Claude: correctness, and the cost on an Android phone.
- More detailed indoor station models (Winterthur and Zürich Oerlikon done so far). An agent is doing it on branch
  `add-detailed-station-models`.

## Next

1. Fix what the building reviews find. Merge the station models, test them on the emulator and have them reviewed.
2. Build a fresh APK into Drive, and check that the update keeps your data.
3. Give the rest of Zürich's stations indoor models (Stadelhofen, Hardbrücke, Altstetten, Enge, Wiedikon and others).
4. Keep improving Android: performance of the tilted map, the follow mode, offline use.
