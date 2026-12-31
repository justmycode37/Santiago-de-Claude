# Android performance and battery

How the native Android app keeps frames smooth and the phone cool, and how to measure a change. All code paths are under `apps/android/app/src/main/kotlin/app/omniroute/santiago/`.

The rule behind everything here: work that nobody can see does not run, and what has not changed is not drawn again.

## The map at rest

The [map's engine](map-engine.md) draws the ground and the signs over it (names, stops, pins, vehicles, the Follow marker) into two pictures off the screen, only when one of them changes. A picture of the vehicles that is the same as the last one is not handed to it (`map/MapMarkers.kt`).

MapLibre [lays them into its frame](map-engine.md#in-maplibres-frame) with what is not in the engine yet, and can only draw whole frames. A vehicle that moves by a pixel, or glass that swells under a finger, would cost everything it draws again. `rendering/MapReplay.kt` avoids that. While the camera stands still it keeps one copy of MapLibre's picture, without signs and glass. A change of either then draws the copy, the signs and the glass, and swaps, without MapLibre. The copy counts until MapLibre has something new to show for any reason, so nothing has to know what it contains. A moving map is always MapLibre's own.

- Every frame MapLibre draws while the camera is still renews the copy, as long as signs or glass asked for a frame in the last second. Do not reduce this to one copy "once the map has settled": MapLibre asks for more frames for 300 ms after it placed its labels, and glass asking for whole frames in that time keeps it drawing for good.
- The glass keeps its blurred backdrops while the copy and the signs are the same (`GlassRenderer.hintReplay`).

A layer of ours that draws inside MapLibre's frame must hand its shader program back. MapLibre sets all other GL state again after a custom layer, but it compares the program with its own record only. Without this, the next piece of the map is drawn with our shader, and MapLibre writes its texture unit into it for good. `rendering/MapLayerBridge.kt` takes care of it for every layer. Uniforms that are set once, such as sampler units, rely on that.

`map/MapFrameRate.kt` tells the display that 60 Hz will do while only vehicles move. A finger, the camera or changing glass takes that back at once. It is 60 and not 30, because Android also holds the app's own animations to the hint.

## What is not in sight

| Situation | What happens |
| --- | --- |
| Settings or another opaque page covers the map | The map surface stays, so that coming back is instant, but vehicles stand still and nothing is drawn. |
| Vehicles move only outside the screen or under a sheet | They ask for no frame. The next step comes when the first one can reach the edge, at most a second later, and twice a second under a sheet. Only the reach of a badge or headsign counts as screen. As soon as the camera moves, everything near it is brought up to date and counts again. |
| A sheet covers the whole map | Vehicles step twice a second. After ten seconds their live feed closes, and it opens again as the sheet comes down. |
| Battery saver | Vehicles step at most ten times a second and the glass is frosted. |
| The app is in the background | No map frames, no live feed, no clocks and no board or trip refresh. |
| The network is gone or the server is down | Requests stop, or back off up to a minute, and resume as soon as the network is back. |

Location has three speeds (`LocationDemand.kt`, `system/StillnessDetector.kt`). It asks every second while you move or a feature needs it, every five seconds once the phone has been still for 45 seconds, and every ten seconds at low power while the dot is off the screen or covered. The first fix that shows movement brings back the full rate. A coarse fix that still contains the dot does not move it for 90 seconds; a trip being followed gets it all the same and judges for itself.

## Compose

A value that changes every frame must be read while drawing or laying out, not while composing. Pass it as a lambda or a `State` and read it in `graphicsLayer {}`, `drawBehind {}`, `drawWithCache {}` or `layout {}`. `ComposePerformanceTest` counts recompositions for the main gestures and fails when one starts to recompose per frame.

A modifier made with `Modifier.layout {}` is never equal to the one before it, so building it anew lays out and draws the whole window. The map screen recomposes with every location fix. Keep such a modifier in `remember`, as `animatedEndPadding` in `Santiago.kt` does.

Glass that changes its size builds its edge again in every frame (`ui/glass/GlassVeil.kt`), and pins that spring open write their whole source up to thirty times a second (`map/SearchPinsView.kt`). Keep both free of `String.format`, pairs and boxed numbers.

## The first seconds

`app/src/main/baseline-prof.txt` lists what Android compiles in advance: start-up, the moving map, the glass and the network code under them. Classes added later are missing from it and start slowly, so record it again after a larger change ([how](../apps/android/tools/BUILD.md)).

## Measure

`apps/android/tools/perf/` has the benchmark. Its [README](../apps/android/tools/perf/README.md) explains the scenarios and columns.

- Compare two APKs in A/B mode. The number of live vehicles changes through the day and moves every result.
- Measure at night too, or with live vehicles off. Moving vehicles hide what the resting app does without need.
- On the emulator about four fifths of the map thread's CPU time is the emulator's own graphics pipe. Its numbers show whether a change helps, not what a phone uses.
- Heat, battery and the real frame rate at 120 Hz need a phone. `phone_burst.py` collects them in under five minutes and changes nothing permanently.

```powershell
python apps\android\tools\perf\phone_burst.py
```
