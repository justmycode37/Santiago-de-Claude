# Android Liquid Glass

Liquid Glass is an opt-in look for the native Android map controls. It is off by default. When it is on and the device allows it, the map's GLES 3.0 renderer blurs and bends the map behind floating controls. Compose draws a matching frosted surface whenever that is unavailable.

## Turn it on

Open Settings in whichever way matches the current map layout.

- In the standard layout, tap the **More** button (•••) on the map, then **Settings**.
- With the lower bar, tap its **Settings** tab, or drag along the bar to Settings and let go.

The lower bar is off by default. Turn it on under **Settings → Map and display → Bottom map bar (experimental)**.

The **Appearance** card sits at the top of Settings and opens the **Liquid Glass** editor over the map. The one **App theme** control sits directly under the card.

Opening the editor changes nothing. Glass turns on only when you use the editor's switch, pick a preset, or use the switch kept under **Settings → Dev → Liquid Glass**. Both switches control the same setting.

The editor shows the home map with its search bar, and hides the lower bar while it is open. Done, system Back or a tap outside the sheet returns to Settings. So does pulling the bottom sheet down by its handle. In wide landscape the sheet sits at the side and has no pull gesture.

## Appearance controls

**Switch and presets.** The switch turns glass on or off and keeps the saved choices. Clear, Balanced and Soft set the three sliders together and turn glass on. Balanced is the default. Presets leave the glass color and Calm motion as they are.

- With glass off, the editor offers the switch and the three presets, none of them marked. Turning glass on or off keeps the switch and the presets where they are.
- With glass on, the matching preset is marked. Any other slider values show as Custom.

**Adjust glass.** The sliders, glass color, Calm motion and **Reset glass** sit under this row.

- Opened with glass off, the sheet starts small. Once glass is on, **Adjust glass** appears. Tap it to show these controls and tap again to hide them.
- Opened with glass on, the controls are already out.
- Turning glass off while they are out leaves them in place, faded and inactive.
- While glass is paused for high contrast, the row is replaced by a note.

**Sliders.** Each shows a percentage, with 50% as the designed look.

- **Frost** sets how soft the map behind the glass is, from nearly clear to a deep blur.
- **Tint** sets how much color of its own the glass has.
- **Edge depth** sets how thick the glass looks, including the lens bend, shading and edge light.

A slider drag previews at once and saves when the finger lifts. A tap elsewhere on the track saves at once. An unfinished preview is dropped if the editor closes or glass is switched off or paused.

**Glass color.** Auto follows the app theme. Satellite view and the map colors under the glass do not change it. Light and Dark force that glass and its matching text color.

**Calm motion.** This reduces motion across the app while glass is on. It adds to Android's **Remove animations** setting and cannot turn motion back on. It has no effect on the rest of the app while glass is off or paused for high contrast.

**Saved adjustments.** Turning glass off keeps the sliders, color and Calm motion for next time. The switch reads "Off · Custom look saved" when the saved sliders match no preset. **Reset glass** restores the default sliders, color and Calm motion and keeps the on/off choice. **Reset all settings** also turns glass off.

Only the native app stores these choices, in the `santiago.shared` preferences under `native:liquid-glass` and `native:glass-appearance`. The keys stay out of Classic sync. Default tuning and the off state store no key.

## What to expect

Only the MapLibre map can be refracted, so judge the glass there. The Settings card and preset swatches are drawn previews. Sheets, Settings and other pages are Compose content that the glass cannot bend. Docked sheets follow the app theme with their own glass-like style.

### Map buttons

A press on a round map button lights it from the point of contact and grows its icon a little. The glass under it stays as it is. Reduced motion turns both off.

### Lower bar

A press makes the bar swell very slightly. While the selection lens travels between tabs, the glass bulges under the lens.

While **Map layers** rises from the bar, a neck of glass joins the panel to the Maps tab. It thins and parts before the panel is fully open, and pulling back retraces it. There is no neck with reduced motion or Calm motion.

When a sheet or the Settings page reaches part of the bar, that part gets a dense veil and the rest keeps live glass. With glass on, Settings slides in fully opaque. The veil therefore follows the front edge of the moving page, which arrives from the right, or from the left in right-to-left languages.

One finger can slide along the bar and then pull up **Map layers**. This works with or without glass.

1. Touch Satellite or Settings and slide sideways onto Maps.
2. Keep the finger down and move up. The panel follows it.
3. Move back down to take the pull back, or lift to finish.

A quick flick up opens the panel and a quick flick down closes it. A slower release goes to the nearer end. After this slide from a side tab, Maps is selected either way, with Settings closed and satellite imagery off. The pull itself does not pick a row.

You can also swipe up directly from Maps. To choose a row in one touch, rest on Maps until the panel opens, slide to the row and lift. Swiping straight up from an outer tab does nothing.

### Search

The planner bar and the Search header share one glass surface. A finger on a planner field or the Search header makes it swell slightly, bends the map under the finger and adds a soft light there. At night the light is very faint to keep white text readable, so the bulge is the main response. With Calm motion or Remove animations, a press on a planner field shows a still shade. At night that shade is a darker inset with a thin rim.

The results card uses live glass only while it is small and nothing is typed. With something typed, the result rows stand on a nearly opaque frosted card, so that names on the map do not read through them. When Search closes, the shared surface keeps its glass on the way back. The results fade out on a frosted card that no longer bends the map.

## When glass is limited

| Condition | What happens |
| --- | --- |
| Android high contrast text, or medium or higher system contrast on Android 14+ | Controls use the standard look. The saved choice stays, and Settings and the editor say it is paused. |
| Battery saver, or severe thermal status on Android 10+ | Live refraction stops and surfaces keep the frosted look. The editor shows no note, so check this before judging sliders. |
| Slow frames while the map moves | Surfaces fade to frost, then the map stops drawing glass. Live glass returns once the map rests. |
| Renderer setup or drawing failure | That map stays on the frosted look. |
| More surfaces than the renderer budget | The extra surfaces stay frosted (`GlassPlan.MAX_REGIONS`). |

After a slowdown, a cooldown starts when live glass returns. Moving the map during it frosts the surfaces at once. Repeated slowdowns lengthen the cooldown, up to a minute.

Live glass adds GPU work. Judge battery use, heat and frame rate on a real phone.

## Maintaining the code

All paths are under `apps/android/app/src/main/kotlin/app/omniroute/santiago/`.

| Area | Start here |
| --- | --- |
| App wiring | `Santiago.kt`, `ui/AppearanceOverlay.kt` |
| Opt-in, high contrast, tone and calm providers | `ui/LiquidGlassPreference.kt` |
| Stored tuning | `storage/GlassAppearance.kt`, `storage/Preferences.kt`, `storage/WebStorage.kt` |
| Editor, sliders and Settings card | `ui/GlassAppearanceEditor.kt`, `ui/AppearanceTuningSlider.kt`, `ui/SettingsAppearanceCard.kt` |
| Surface modifier, frost and veil | `ui/glass/GlassSurface.kt`, `ui/glass/GlassVeil.kt` |
| Registration and finger contact | `ui/glass/GlassRegistration.kt`, `ui/glass/GlassHost.kt`, `ui/glass/GlassTouch.kt` |
| Search surface and outgoing picture | `ui/SearchShell.kt`, `search/SearchScreen.kt` |
| Map layers neck and press motion | `ui/glass/GlassNeck.kt`, `ui/glass/GlassMotion.kt` |
| Map binding, layout, pacing and power | `map/SantiagoMap.kt`, `map/glass/` |
| Shaders and material | `rendering/glass/` |
| Lower bar gesture and coverage | `ui/MapChromeBar.kt`, `ui/MapBarGesture.kt`, `ui/MapBarCover.kt` |

### Registration and drawing

Add glass to a control with `Modifier.liquidGlassSurface`. It registers the unclipped bounds in that window's `GlassRegistry`. A surface in a dialog or popup window cannot claim glass from the main map.

- `liveBackdrop = false` keeps a surface frosted.
- `opaqueBackdrop = true` is for a surface over content that must not show through.
- `cover` is for a surface only partly over such content. Back it with state, because it is read while drawing and a moving sheet or page should not recompose the bar.
- `searchHeaderLiveBackdrop` and `searchPaneLiveBackdrop` decide when Search registers.

The planner and Search keep one registration and one `GlassKind` through their transition. Changing either costs the surface its glass for a few frames. The outgoing Search picture must hold no touch targets, semantics or live glass of its own. If you raise the night contact light, check text contrast again.

`GlassLayer` adds the `santiago-liquid-glass` custom layer on top of the MapLibre style. `GlassRenderer` copies the map behind each surface on the GPU without reading pixels back. `GlassGlState` puts back the GL state that MapLibre would otherwise miss.

While the map stands still, `MapReplay` draws the signs and the glass again over a copy of the map. It tells the renderer which picture that is, and a surface keeps its blurred backdrop while the picture is the same. See [performance and battery](android-performance.md).

The frosted look draws the same edge as the shader, so a bar that is half live and half frosted shows no step. From Android 13 on, one stroke with a small shader of its own does that (`GlassEdgeShader` in `ui/glass/GlassVeil.kt`). Older phones, and canvases that draw into a bitmap, get nested strokes (`GlassVeilEdge`). The light zone is written down in all three places. `GlassVeilSeamTest` fails when they drift apart.

Keep the number of different gradients on a screen low. Android caches 32 of those with more than eight steps and builds the others again in every frame.

A surface drops its frosted body only on the renderer's acknowledgement. The GL thread reports a drawn surface after that frame's buffer swap (`GlassSwapRelay`), and the UI waits one more frame (`GlassReveal`). A surface that leaves is tracked until a swapped frame no longer draws it (`GlassExits`). Keep this order. Pausing, style loads, context loss and removing the layer must void earlier draws.

### Pacing and lifecycle

Binding waits for a focused window, or a visibly active one in multi-window, plus one UI frame. Pacing uses only frame intervals measured during motion and does not inspect the device model. On a slow verdict the veil rises before GL stops drawing, so keep that order too. Thresholds and cooldowns live in `map/glass/GlassPacing.kt`.

The renderer frees its offscreen targets after a run of frames without glass and on memory trim.

### Keep off truly off

While glass is off or paused for high contrast, `liquidGlassSurface` returns the modifier unchanged and registers nothing. The map creates no glass binding or capability listeners, and no custom layer, renderer or extra repaint remains. High contrast is observed only while the user has opted in. New glass code must follow the same rule.

## Validate

Build and test a signed APK from the repository root. Replace the reference folder with the one holding the APK already installed on the phone. See [the build guide](../apps/android/tools/BUILD.md) for requirements.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File apps\android\tools\Build-LocalApk.ps1 -Label glass -ReferenceApk apps\android\build\checkpoints
adb install -r <path-to-new-apk>
adb logcat -s GlassRenderer GlassLayer
```

For focused tests after the web assets have been prepared by that script, run this from `apps/android/`.

```powershell
.\gradlew.bat :app:testDebugUnitTest --tests "*Glass*" --tests "*Appearance*" --tests "*Bar*" --tests "*MapSheet*" --tests "*SearchShell*" --tests "*FluidNavigation*"
```

These JVM and Robolectric tests cannot prove that shaders compile or that a phone GPU draws correctly.

### Phone checks

Turn the lower bar on first.

**Opt-in and settings**

- After a fresh start with glass off, controls look standard and the log stays quiet.
- Open Appearance and close it. Glass stays off. Tap Soft. Glass turns on with Soft marked and the log shows `Glass live`.
- Tap **Adjust glass** and move a slider. Turn glass off and reopen the editor. It reads "Off · Custom look saved". Turn it on and the slider values return.
- Restart the app and confirm the choices stayed. Try **Reset glass** and **Reset all settings**.
- Reach Appearance from both layouts. Close the editor each way and land in Settings.

**Looks**

- By day, use the Light app theme and Auto glass over dense streets with labels. Read the search bar, results, lower bar and map buttons while panning.
- Repeat with the Dark theme and on satellite view.

**Motion**

- Do the slide and pull from Satellite and from Settings, also in a right-to-left language.
- Pull **Map layers** up slowly. The neck thins and parts, and it is absent with Calm motion on.
- Slide from Satellite to Maps, pull up a little, push back down and lift. The panel closes with Maps selected.
- Slide from Maps toward Settings, return to Maps and lift. The Settings page slides back out.
- Close Search while it is still opening. The planner returns cleanly and the map takes touches.
- In Search, open **Saved** and go back. Search returns in place without flashing the planner, and touch response still works.
- Close Search and watch the results fade without a flash.
- Slide Settings and sheets behind the lower bar. No sharp text shows through it.
- Turn on Calm motion, then Android's Remove animations. Both reduce movement.

**Device conditions**

- Turn on high contrast, then battery saver. Each behaves as in the table and recovers when turned off.
- Switch map styles, rotate, background and resume, and open a 3D view. No surface goes stale or missing.
- Pan and pinch quickly. Note the phone model, Android version and any `Glass frosted while the map moves` log line.

An emulator can show that the GL path runs. Fill rate, heat, battery use and vendor GPU behavior need a real phone.
