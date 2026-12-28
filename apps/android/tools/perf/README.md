# Santiago Android Performance Benchmark (`apps/android/tools/perf/`)

Repeatable Perfetto + `/proc` + `dumpsys` benchmark suite for Santiago (`app.omniroute.santiago`), plus a standalone zero-dependency phone collector (`phone_burst.py`).

## Prerequisites (emulator suite)
- Emulator `Pixel_Android17` (`emulator-5556`, API 37, booted with `-gpu host`).
- Bound `agent-device.cmd` path from `device_open` (pass via `--agent-device` or `SANTIAGO_AGENT_DEVICE`).
- Python venv with `perfetto` and cached `trace_processor_shell` (reuses `apps/android/build/map-perf/venv/Scripts/python.exe`).
- Run from the repository's root. In another worktree set `SANTIAGO_CHECKOUT` to the checkout that has the venv and results.
- Shared lock `apps/android/build/perf-opt/heavy.py` is acquired automatically **per scenario** (never for the whole suite), and trace analysis runs offline outside the lock.

## Running the emulator benchmark

```powershell
$py = 'apps\android\build\map-perf\venv\Scripts\python.exe'
$ad = '<agent-device.cmd path from device_open>'

# Full 9-scenario baseline (glass on, 3 repeats, ~10 min)
& $py -B apps\android\tools\perf\bench.py --apk apps\android\build\deliveries\Santiago-0.3.512080-b8755730d.apk --label baseline-512080-glass-on --glass on --repeat 3 --serial emulator-5556 --agent-device $ad

# Glass-off subset
& $py -B apps\android\tools\perf\bench.py --label baseline-512080-glass-off --glass off --only rest-vehicles,search-open-back,bar-settings,map-pan --repeat 3 --serial emulator-5556 --agent-device $ad

# Fair A/B mode (alternates A, B, B, A across repeats to balance live-vehicle drift)
& $py -B apps\android\tools\perf\bench.py --ab-apk-a path\to\before.apk --ab-apk-b path\to\after.apk --label-a before --label-b after --only rest-vehicles,map-pan --repeat 4 --serial emulator-5556 --agent-device $ad

# Compare two result folders
& $py -B apps\android\tools\perf\compare.py apps\android\build\perf-opt\results\before apps\android\build\perf-opt\results\after
```

Results (raw `.pftrace`, sidecars, `summary.json`, `summary.txt`) are written to `apps/android/build/perf-opt/results/<label>/`.

## Scenarios
1. `rest-vehicles`: map at rest over Zurich HB (~zoom 16) with live vehicles on. Primary battery proxy.
2. `rest-tilted`: same place as `rest-vehicles`, double-tapped into 3D tilt (45 deg) with 3D buildings, 3D stations, and live vehicles on, measured ~8 s after settling.
3. `rest-quiet`: map at rest with live vehicles off.
4. `search-open-back`: open Search from the planner bar and press Back (5 cycles).
5. `bar-settings`: drag along bottom map bar Maps ↔ Settings, slow (~900 ms) and flick.
6. `bar-layers`: pull Map layers up from Maps and close (3 cycles).
7. `map-pan`: slow 3.5 s pans there and back.
8. `settings-scroll`: scroll the Settings page down and up (3 cycles).
9. `background`: app sent to Home for 30 s (CPU, wakeups, network bytes).
10. `cold-start`: force-stop + launch; time to first map frame and CPU in the first 5 s.

## Columns
- `app_ms/s`: total app CPU running time (ms per wall second) from Perfetto `sched_slice`.
- `main`, `RT`, `GL`, `other`: app CPU ms/s split into main thread, HWUI `RenderThread`, MapLibre GL thread (`RenderThread <N>` / `Santiago.glass`), and all other threads (per-thread breakdown in `summary.json`).
- `SF`, `guest`: SurfaceFlinger and total non-idle guest CPU ms/s.
- `mapFPS`, `uiFPS`: MapLibre SurfaceView buffer latches/s and app window latches/s.
- `jank`: late/janky UI frames from `actual_frame_timeline_slice` (`App Deadline Missed`, `Dropped Frame`, `Late Present`, `on_time_finish=0`).
- `t_p50/p95`: p50/p95 frame interval (ms) while a finger is down (API 37 `dispatchInputEvent MotionEvent <ACTION> deviceId=...`).
- `ms/mF`: app CPU ms per MapLibre map frame (`gl_ms_per_map_frame` also in JSON).
- `GC`: top-level ART GC slice count (`dalvik` atrace).
- `netKB`: rx + tx KB delta for the app UID (`dumpsys netstats --poll` + `detail`).
- `hostGPU%`: **rough** host `nvidia-smi` GPU utilization % median — NOT guest GPU time.
- `extra`: `mapF` (map frame count, proxy for live-vehicle redraw rate), `gls` (`Santiago.glass` slices), `1stMap`/`5s` for `cold-start`, `wk`/`sw` (sched waking / switches) for `background`.

In `compare.py`, values are shown as `median [min..max]`. Overlapping per-repeat ranges are reported as `not separated`.

## Phone burst collector (`phone_burst.py`)
For a physical phone (e.g. Galaxy S25 Ultra, no root, signed non-debuggable release APK) connected to a Windows laptop with only Python 3 and `adb` on `PATH`:

```powershell
python apps\android\tools\perf\phone_burst.py
```

Changes nothing permanently, asks nothing after start, finishes in under 5 minutes, drives gestures with `adb shell input`, collects Perfetto (`frametimeline`, `sched`, `cpu_frequency`, `android.power` rails/battery where supported), `dumpsys gfxinfo framestats`, `batterystats`, `cpuinfo`, `thermalservice`, `display`, `netstats`, and ~1 Hz active refresh-rate + SurfaceFlinger `SurfaceView` frame-rate vote samples during `rest` and `map-pan`, prints a short summary, and leaves one `.zip` to send back. Missing or denied sources are logged as skipped lines rather than crashing.

## Limits
- An emulator that was started while the computer was busy can lose its fast clock and then runs several times slower. The benchmark refuses to measure on it. Restart the emulator while the computer is idle.
- An emulator that has been running for hours gets slower as well, and a reboot from within does not help. Close it and start it again before you take final numbers. A healthy one pans the map at about 38 frames a second.
- Emulator numbers do **not** predict real phone battery, thermal throttling, or vendor GPU fill-rate.
- No guest GPU timing is available in emulator traces; `hostGPU%` reflects the entire host GPU.
- Live vehicle density varies with time of day; always compare `map_frames` or use A/B mode (`--ab-apk-a` / `--ab-apk-b`).
- `compare.py` range separation with 3–5 repeats is a directional check, not a formal statistical proof.
