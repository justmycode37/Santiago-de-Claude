# Progress (overnight work, December 2026)

A working note for picking up again after a limit or a restart. Remove it before this branch is merged.

## Branches

- `t3/qol-android`: PR #228 to `main`. It holds the quality-of-life changes: search ↖, two-finger turning, the phone
  fixes, 1,229 station exteriors and the review fixes. Fixes found by a review go there.
- `t3/zurich-3d`: this branch, made from `t3/qol-android`. It holds the 3D work in Zürich, then whatever comes next.
- Push only these branches, never `main`.

## Done

- PR #228 is open. CI passes and it merges cleanly. Codex and Gemini reviewed it, and their findings are fixed.
- The APK wrapper is at `../Santiago-de-Claude-apk`, built with `node build-apk.mjs [ref] [--no-drive]`. The last APK is in
  Drive: `santiago-t3-qol-android-20261209-2002-9d467412.apk`.

## Under way

- Every building in Zürich in 3D on the tilted map, streamed from swisstopo's swissBUILDINGS3D, with a "Buildings in 3D"
  switch. An agent is doing it on branch `zurich-buildings-3d`.
- More detailed indoor station models (Winterthur and Zürich Oerlikon done so far). An agent is doing it on branch
  `add-detailed-station-models`.
- A review of the audit commits and the review fixes in PR #228.

## Next

1. Merge the Zürich buildings and the station models into this branch. Then test them on the emulator (Chrome and the
   APK), have several agents review them, and fix what they find.
2. Give the rest of Zürich's stations indoor models (Stadelhofen, Hardbrücke, Altstetten, Enge, Wiedikon and others).
3. Keep improving Android: performance of the tilted map, the follow mode, offline use.
