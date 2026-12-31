# Android performance and battery

How the native Android app keeps frames smooth and the phone cool, and how to measure a change. All code paths are under `apps/android/app/src/main/kotlin/app/omniroute/santiago/`.

The rule behind everything here: work that nobody can see does not run, and what has not changed is not drawn again.

## The map at rest

The [map's engine](map-engine.md) draws all of the map on one surface, only when something of it changes, and says after each frame whether another is needed. A picture of the vehicles that is the same as the last one is not handed to it (`map/MapMarkers.kt`).

Most frames of a map that is looked at are due to a vehicle that moves by a pixel or a name that fades. For these the engine does not draw the ground, the land and what stands on it again: from the second frame on that differs in nothing else it keeps the picture of all that in a texture, and draws the signs over it (`Still` in [`gpu.rs`](../engine/rust/crates/map/src/gpu.rs)). Whether anything else has changed is one number made of all it was drawn from, so nothing has to say so. A moving map goes straight to the screen. Near by on the tilted map the vehicles are solid and stand among the houses: while one of these moves, all is drawn.

`map/MapSurface.kt` tells the engine to draw less (`lean`) with Data Saver, on a phone with little memory and while a ride is followed, and gives back what the last picture does not need when the app goes to the background (`trim`).

`map/MapFrameRate.kt` tells the display that 60 Hz will do while only vehicles move. A finger or the camera takes that back at once. It is 60 and not 30, because Android also holds the app's own animations to the hint.

## What is not in sight

| Situation | What happens |
| --- | --- |
| Settings or another opaque page covers the map | The map's surface stays, so that coming back is instant, but vehicles stand still and nothing is drawn. |
| Vehicles move only outside the screen or under a sheet | They ask for no frame. The next step comes when the first one can reach the edge, at most a second later, and twice a second under a sheet. Only the reach of a badge or headsign counts as screen. As soon as the camera moves, everything near it is brought up to date and counts again. |
| A sheet covers the whole map | Vehicles step twice a second. After ten seconds their live feed closes, and it opens again as the sheet comes down. |
| Battery saver | Vehicles step at most ten times a second. |
| The app is in the background | No map frames, no live feed, no clocks and no board or trip refresh. |
| The network is gone or the server is down | Requests stop, or back off up to a minute, and resume as soon as the network is back. |

Location has three speeds (`LocationDemand.kt`, `system/StillnessDetector.kt`). It asks every second while you move or a feature needs it, every five seconds once the phone has been still for 45 seconds, and every ten seconds at low power while the dot is off the screen or covered. The first fix that shows movement brings back the full rate. A coarse fix that still contains the dot does not move it for 90 seconds; a trip being followed gets it all the same and judges for itself.

## Compose

A value that changes every frame must be read while drawing or laying out, not while composing. Pass it as a lambda or a `State` and read it in `graphicsLayer {}`, `drawBehind {}`, `drawWithCache {}` or `layout {}`. `ComposePerformanceTest` counts recompositions for the main gestures and fails when one starts to recompose per frame.

A modifier made with `Modifier.layout {}` is never equal to the one before it, so building it anew lays out and draws the whole window. The map screen recomposes with every location fix. Keep such a modifier in `remember`, as `animatedEndPadding` in `Santiago.kt` does.

## The first seconds

`app/src/main/baseline-prof.txt` lists what Android compiles in advance: start-up, the moving map and the network code under them. Classes added later are missing from it and start slowly, so record it again after a larger change ([how](../apps/android/tools/BUILD.md)).

## Measure

`apps/android/tools/perf/` has the benchmark. Its [README](../apps/android/tools/perf/README.md) explains the scenarios and columns.

- Compare two APKs in A/B mode. The number of live vehicles changes through the day and moves every result.
- Measure at night too, or with live vehicles off. Moving vehicles hide what the resting app does without need.
- On the emulator about four fifths of the map thread's CPU time is the emulator's own graphics pipe. Its numbers show whether a change helps, not what a phone uses.
- Heat, battery and the real frame rate at 120 Hz need a phone. `phone_burst.py` collects them in under five minutes and changes nothing permanently.

```powershell
python apps\android\tools\perf\phone_burst.py
```
