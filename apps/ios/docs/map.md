# The map

For the original offline rail and terrain generators, see [Rebuilding archived map assets](map-3d.md#rebuilding-archived-map-assets).

The ground is swisstopo's vector map in the app's own colours (or its satellite pictures), drawn by
[MapLibre Native](https://github.com/maplibre/maplibre-native) (Metal, BSD-2, the official Swift package).
`Map/` is the only place that touches `MLNMapView`. Everything else talks to `app.map` (`MapModel`) and draws through a
`MapLayer`.

| File | What it is |
|---|---|
| `MapModel.swift` | What the map shows, how to move it, who hears of it. `app.map` |
| `MapLayer.swift` | The protocol for features, `MapSurface` (their part of the map), `MapTheme` |
| `MapMarker.swift` | Things at a point: `MapMarker`, `MapIcon`, `MapNameStyle` |
| `MapShape.swift` | Lines, areas, circles and tiles on the ground |
| `MapTiles.swift` | Picture tiles of a web map |
| `MapGround.swift` | A sheet of the map that a layer draws on by itself, frame by frame |
| `VehicleArt.swift` | A vehicle's parts and badge; the parts from above are the real ones (`VehicleTops`, [vehicles.md](vehicles.md)) |
| `MapDraw.swift` | The app's own pins, boards and signs as `MapIcon`s |
| `MapHost.swift` | The view itself: gestures, camera, diffing, names |
| `MapCanvas.swift` | The views: MapLibre's, the board with the markers over it, who the map is from |
| `MapStyle.swift` | The ground's styles, `Resources/Data/Map/ground-*.json` |
| `MapWorld.swift` | What the world in 3D (`map-3d.md`) is to the map |
| `MapPictures.swift`, `NameRoom.swift` | Pictures the style asks for that are ours; the room our names take from swisstopo's |
| `MapKeep.swift` | What is kept for where there is no network |
| `WhereYouAre.swift` | The traveller's dot |
| `Model/` | Pure and tested: `MapZoom`, `MapProjection`, `ZoomCurve`, `GeoBox`, `MapFit`, `MapBand`, `MapTapPicker`, `MapLabelLayout`, `MapOutline`, `MapTilt`, `MapKept`, `JourneyMapParts`, `JourneyMapDrawing`, `VehicleLayout`, `VehicleTrack`, `VehicleMake`, `RailTunnels`, `SpokenOrder` |
| `StopStore.swift` | The stops of the timetable, `app.stops` |
| `Layers/` | Stops and platforms, the journey, places and events, live vehicles, search pins |

## What the map shows

Updated when the map has come to rest, and observable:

```swift
app.map.center          // the middle of the free part (between the top of the screen and the sheet)
app.map.region          // the free part; nil before the map was first drawn
app.map.visibleBounds   // the whole screen, also what lies under the sheet: load for this
app.map.zoom            // the web app's zoom (MapLibre, 512-point tiles): use its thresholds as they are
app.map.heading, .pitch, .is3D, .distance
```

`MapZoom` converts between zoom, metres per point and the camera's `distance`.

A camera that is moving is told frame by frame, for what has to be drawn every frame. Only cheap work:

```swift
app.map.onCameraMove(self) { frame in … }   // center, zoom, heading, pitch, metresPerPoint
```

Listeners are kept weakly by their owner (`self`): no need to remove them. One owner has one listener of each kind.

## Moving it

```swift
app.map.show(coordinate, zoom: 16)
app.map.reveal(coordinate, zoom: 15.5)         // something was opened: only when it is not in sight (`isInSight`)
app.map.fit(coordinates, maxZoom: 17)          // north up, in the free part
app.map.setCamera(center: c, zoom: 17, heading: 90, pitch: 45, duration: 0.8)   // nil keeps what it is
app.map.setCamera(center: c, distance: 380, duration: 1, curve: .linear)        // following, once a second
app.map.follow = .location                     // .none, .location, .heading
```

- Nothing has to allow for the sheet: the middle, `fit` and the map's source keep clear of `insets` (set by `MapPage` from `app.sheetHeight`).
- **The sheet does not move the map.** Where nobody has sent it anywhere the ground stays as the sheet goes up or down, tilted too. Three things move with
  it, as softly as it does: what the camera goes along with, what it was sent to in the last second, and a stop or place that is chosen and would
  be under the sheet (`MapHost.keepInSight`). MapLibre's content inset is therefore that of the camera, which may be an older one than `insets`.
- All moves but flights are `MapDolly`'s (pure, tested), a frame at a time: from the place and at the pace the camera has, whatever comes in between.
- Before the map has a size, moves are kept and made then.
- Any move ends `follow`. A pan by the traveller ends it too.
- `pitch: 0` is how the map lies at rest: flat, and in 3D (`in3D`, the setting `map3d`) tilted from near and flat over the country
  (`MapTilt`). `fit` keeps every corner in view on the tilted map too. Two fingers choose another tilt, which is kept; laid flat it is
  2D again. **Two taps** do the same at once, as on the web (`MapHost.tiltByTaps`): a map that lies flat is tilted all the way, from however far away, a tilted one laid flat.
  They do not zoom: that goes with two fingers, or with one that is drawn up or down after a tap. Tilted from far away it lies down further out than else, until it was near again (`MapTilt.from`). With the setting "Map in 3D" off no world is made: the map is MapLibre's alone, and "3D" is off until one switches it on again. In debug builds `-santiago.world NO` does without it altogether.
- `fit` flies a short way. Far away (`MapFit.isFar`) the map is there at once, and what was seen fades into it: a flight would ask for tiles of zooms nobody
  stops at. For a second after it the same is fitted again when the sheet comes up. The picture of what was seen goes as soon as the flat map has been whole once and, in 3D, the world has something everywhere (`MapWorld.isBare`: a flat map hidden under it is whole at once, and may be at work again when the ground comes), after 0.6 s in any case.
- A trip's ends are fitted as soon as it is asked for (`JourneysScreen.aim`), so that the tiles come while the engine plans; the journey itself only
  where it is not seen well from there (`MapModel.shows`), and not once the traveller has moved the map (`MapModel.moves`).
- The map draws its first picture behind Now and sleeps then. The first position moves it, and wakes it for one more picture (`MapHost.open`).
- With Reduce Motion, moves are made at once, far away behind the same picture (a camera that follows still glides: it moves no more than you do; but how the map lies changes at once there, too).

A camera that follows something has the map for itself, until anything else moves it: the traveller's finger, the locate and
3D buttons, another follower, a search that shows its places. Then it stops:

```swift
app.map.takeCamera(self, losesTo: [.pan]) { [weak self] in self?.following = false }   // a pinch keeps following, nearer
app.map.setCamera(center: c, distance: 380, duration: 1, curve: .linear, by: self)     // once a second; nothing without the camera
app.map.goAlong(by: self) { [weak self] in self?.placeNow }                            // or: asked in every frame, it stays in the middle
app.map.goAlong(at: 0.7, by: self, chosen: { … }) { [weak self] in self?.steer() }      // or: in every frame it says itself how the map lies
app.map.releaseCamera(self)                                                            // when it stops by itself
```

`goAlong` is for what moves by itself and is drawn frame by frame (a vehicle). It stands still on the screen while the ground goes by; where it turns
out to be somewhere else than thought, the camera eases over; let go, it comes softly to a stand. In 3D it goes up and down with it, and the tilt stays ([map-3d.md](map-3d.md), "Along with something"). While nobody sees the map (`isSeen`) nothing is asked or moved; after that it is in its place at once.

**A followed trip** (`FollowCamera`) steers the whole camera in every frame: `MapSteer` says place, heading, zoom and tilt, and is the one place that says *what is followed* (their fixes, or `FollowCamera.vehicle`, what carries them as it is drawn in that
very frame). They stand 0.7 down the free part, as the camera looks ahead. In between the fixes, one a second and neither even nor exact, `FollowGlide` (pure, tested) goes on: the place at the pace they have (`FixGlide`), over 2 s to what a new fix says
otherwise, longer after a tunnel; the heading from a clear change until it is right again, all through a curve, by where the line goes in 4 s; zoom and tilt not at all, unless another one is wanted for 1.2 s. The traveller's dot rolls by the same
rule (`MapHost.Glide.rolls`), or one would tremble against the other. Until version 16 each fix sent the map on another move of 0.9 s: it stopped and went once a second. Who stands (under 0.4 m/s by the phone) stays where they are for as long as the fixes tremble within what they
may be wrong by, 15 m at most; once all of it has come to rest the frames stop, and it is only looked at four times a second (`MapHost.looksAgain`): a minute at a stop redraws 45 frames of 3600, 3277 before. `FollowGlideTests` replays a ride of 150 s frame by frame, with poor fixes, a stop, a tunnel and a curve, and limits pace and
acceleration of each value; the old way is far beyond them (4100 points/s² where 20 are allowed). The scene `tracking-film` rides on for a film (`dev.sh shot tracking-film out.mp4 --film 40`).

`app.map.isCovered` says that nobody sees the map (the sheet pulled all the way up, Settings, the AR camera): what moves on
it stands still meanwhile. `MapPage` sets it.

`onUserGesture(self) { gesture in … }` tells of every gesture (`.pan .zoom .rotate .pitch`).

Touches: `onLongPress`, `onEmptyTap`, and `pickPoint`, which while set gets every tap ("Pick a spot on the map").

## A layer

```swift
final class CinemaLayer: MapLayer {
    private let store: CinemaStore
    init(store: CinemaStore) { self.store = store }

    func attach(to surface: MapSurface) {
        surface.observe { [weak self, weak surface] in       // again whenever something it read changes
            guard let self, let surface else { return }
            surface.setMarkers(store.shown.map { c in
                var m = MapMarker(id: c.id, coordinate: c.coordinate,
                                  icon: .place(symbol: "popcorn"))
                m.name = c.name
                m.band = .places
                m.rank = .place                              // without a rank it cannot be tapped
                m.selected = c.id == store.openID
                return m
            })
        }
    }

    func tapped(_ id: String, at coordinate: CLLocationCoordinate2D) { store.open(id) }
}
```

Added once in `MapPage.addLayers()`: `app.map.add(CinemaLayer(store: cinema))`. `app.map.remove(layer)` takes it off
with all it drew.

- **`setMarkers` and `setShapes` take the whole list**; the map finds what changed by `id`. Give things stable ids.
- **Signs of places never lie on each other**, whichever layers they are of: in the band `.places` only the one with the smaller `importance` is there, and the
  other comes nearer in (`MapSignRoom`). One that is not there has no name, cannot be tapped and is not said. A pan changes nothing, and one that is seen
  stays when more important ones come into view. None lies on "© swisstopo, OpenStreetMap" once the map is at rest, but the open one.
- `setMarkers(…, moving: 1)` lets markers glide to their new places for a second.
- `cameraSettled(_:)` is the place to choose what to draw for `viewport.bounds` and `viewport.zoom`. Hold back what is out
  of view: a few hundred markers are fine, thousands are not.
- `themeChanged(_:)`: icons are drawn again by themselves. Only a layer that draws in its own way needs it.
- `moveMarkers(["friend": here], moving: 1)` moves markers and does nothing else (no diffing, no new names): for what moves
  many times a second.
- `zooms` of a marker or shape (`ZoomSpan(from: 14, to: 17)`, as the web's `minzoom` and `maxzoom`): it fades in and out at
  those while the map is moved, without the layer choosing again.
- What makes room for a layer that shows something to look at (a journey, a hike, a piste map):
  `surface.setStops(.edges)` leaves of the stops only the numbered platforms from
  near, `.none` nothing; `nil` takes it back. It ends by itself with the layer. `app.map.shownStops` says what is left.

### Icons and names

A `MapIcon` is a picture drawn once per `key`, size and theme, and shared. **The key must name everything the drawing
depends on.** Markers are never SwiftUI views.

A `name` is written beside the icon only where it covers no icon and no more important name (`importance`: smaller goes
first; a lower band goes after a higher one). `nameStyle.sides` says where it may go, the best place first. The name of the
`selected` marker is always shown.

`scale` and `fade` (`ZoomCurve`) let an icon grow and come in with the zoom, as the web's `icon-size` and `icon-opacity`.
The open one is 1.25 times as large, with a spring.

VoiceOver reads a marker with a `rank` by its `spoken` or `name`, as a button. One that cannot be tapped is silent, unless
it has a `spoken`: give one to what tells the traveller something (the journey's stops, boards and levels have it).

### Shapes

```swift
MapShape(id: "slope", geometry: .line(points), stroke: .systemBlue, width: ZoomCurve([(10, 2), (17, 6)]), band: .lines)
MapShape(id: "reach", geometry: .area(outline, holes: []), fill: UIColor(Palette.accent).withAlphaComponent(0.2), band: .areas)
MapShape(id: "hiking", geometry: .tiles(tiles), alpha: 0.6, band: .base)
```

`MapTiles.swisstopo("ch.astra.wanderland")` makes such tiles. MapLibre keeps those seen on the phone and enlarges the service's
last ones past its last zoom. At zooms outside the shape's `zooms` none are loaded. Say the source beside what switches them on
("© swisstopo, SchweizMobil").

A line with an outline is two shapes, the outline with the lower `order`. `dash` is in line widths, as the web's
`line-dasharray`. `trim: 0.3...1` draws only that part of a `.line` (in shares of its length on the map: `JourneyMapParts.share(of:atKm:)`
works it out from kilometres): the way behind you and the way ahead are two shapes of one line, and as you go only their `trim`
changes. A dynamic `UIColor` follows light and dark.

A followed journey is told every second where the traveller is. `JourneyMapDrawing` reads its ways and looks for its stops along them once,
until they are others, and moves the `trim` by no less than two points on the screen. While the world in 3D covers the flat map, a shape's new
way goes to MapLibre only when the flat map is seen again (`PlacedShape.isBehind`). The stops, boards and names are gone through when one of
them is passed, not with the line.

### What lies on top

`MapBand`, lowest first: base, areas, lines, journey, stops, places, vehicles, pins, user. `order` sorts within a band.
Shapes always lie under markers.

### Taps

One recognizer for the whole map. What is under the finger goes first, by `MapTapRank` (vehicle, pin, place, stop, line);
else the nearest within 22 points, so a small thing on its own has a reach of 44. An area is meant only where nothing else
is that near. Of two alike the upper one, then the one whose middle is nearer. A layer that draws without markers answers
`hits(at:)`.

### A pin in the hand

A long press on a marker with `isMovable` takes hold of it (`MapHost.lift`, `Haptic.lift`): larger, over the others, its foot 28 points above where it was taken, as nobody sees through a finger. The map stays
still under it, and whatever its layer draws meanwhile leaves it there. Let go, the layer is asked (`moved(_:to:)`): it stays, or glides back. It also goes back where it was held and not moved, or let go over
the sheet or off the free part of the map. VoiceOver has no such gesture: what it moves has to be changed in another way too.

`JourneyMapLayer` has the trip's start, destination and stops on the way so (`Search/MovedPin.swift`): the place is set and the journeys are planned again, as from the trip's card. Where none are found its pin stays alone on the map, to be moved on. An end that an add-on's way
covers stays, and a stop on the way where the engine takes only stations. While a trip is followed its start and destination can be moved as well: they are asked whether it ends (`EndFollowing`), and it is
planned again from there.

## Vehicles

`VehicleLayer` draws what a `VehicleSource` knows; `LiveVehiclesStore` is one. The source says which vehicles there are, the
engine's time, which one is followed or open. It owns a `VehicleLayout` (pure, tested), which the layer moves on: where each
vehicle is, how its parts lie along the way, who waits behind whom. They are on until somebody
turns them off (`Settings.liveVehicles`; the web has them off at first).

| Zoom | What is drawn |
|---|---|
| 14 | A dot in the line's colour, the followed one its badge; further out nothing, but for a journey's own rides |
| 15 | Every carriage at its true length, bending with the way (`VehicleMake`: the fleets' own measures), above it the line's number on its colour |
| 17 | Where it goes, for as many as have room (the open one always); the doors of the one followed, and the sectors of the platform it comes to |

- Neither arrow nor pictogram on the badges: the body shows what it is and the way it goes. One that is not in the timetable has a
  dashed line inside its badge, and its card says so.
- Without live data (the timetable only, or data that is old) its badge is an outline in the line's colour with neutral words, not filled, its dot a ring, and VoiceOver says so. Its body is as solid as any other, flat and in 3D
  (`VehicleLook.inWorld`). The web app draws such vehicles fainter; here pale already means that something is hidden, behind a house or in a tunnel, and one look cannot say both.
- No answer for 45 s: all are faded, and gone after 120 s. While one is followed the others step back; nothing lies over the one that is followed but its badge.
- In a tunnel a carriage is pale: you see it through the ground. Trains and trams have their own
  tunnels: a street's trams often run right above the railway's.
  Where a track in the open lies right over a tunnel and goes its way (Zürich's hall over the through line, the S18 over the S-Bahn at Stadelhofen, Aarau) the ride is on the one its way lies nearer to, over the whole
  stretch the two share (`RailTunnels.shared`): where they cross, the wrong one is the nearer for a train's length. The world in 3D goes by its heights once it knows them; this is for the flat map and until then.
- Tilted, the bodies have sides and windows: pictures laid over each side, not paths.
- VoiceOver goes through those on the free part of the map, the nearest its middle first. Sorted once when the map was moved and
  has come to rest: until then each keeps its place, a new one comes last (`SpokenOrder`).
- While the map moves, new pictures and layers are made for 3 ms a frame at most; until its turn a vehicle stays a dot. Its
  parts are laid out anew every fourth frame only; between, the whole body is moved, turned and scaled with the ground as one layer.
  On the flat map all vehicles together are drawn anew some 20 times a second, and between go with the ground as one; more often while one
  is followed, or it would tremble where it stands on the screen (`VehicleLayer.stands`).

### None inside another

The engine knows vehicles from their times, not from GPS, and the ways it sends are OpenStreetMap's middle lines. So that no two lie
in each other:

- **On the drawn rails** (`TrackMatch`): the engine's ways are rounded to a metre and are OpenStreetMap's, the drawn rails are the survey's (swisstopo's tiles lie within 0.4 m of `rails.bin`). So a train was 0.3 m beside its rails
  mostly, over a metre on 4 % of the open line, up to 13 m where a line was moved and up to 40 m in tunnels. The whole way of every train, tram, metro and rack railway is laid on the survey's lines, all at once: the nearest ones
  that lead on into each other (a look every 20 m, for trams 10). To go over to another track without points costs as much as 300 m beside it, in tunnels far more, so a way that wanders between two tracks stays on one. Where a corner
  is cut off or an older line shown, the survey's goes on if it is as long. A track more than 3 m aside in the open is taken to be another one: where the survey lacks one of two, both directions would else go along the same. Where only
  two lines meet they are one track, however sharp a tram's curve is drawn there. On no track (abroad, a newer line) the engine's way stays with all of its points and comes over softly within 60 m or more. Each place is as far along as before,
  so times and speeds stay; where that would let a train hurry or crawl (over a quarter off its pace, as where the engine cuts off a corner in a tunnel) it goes evenly over 150 m before and after (`TrackNet.even`). Heights, the followed journey's line and what a vehicle waits for go by the same line. (A ride that comes without its stops' places on its way is laid between its two ends: `TrackNet.lay`.) A way goes on from the end of the one before it and keeps that beginning when it is the way behind, so that the rear coaches stay on their track. The line of a journey is held back until its tracks are read (a tenth of a second on a Mac), for 6 s at most
  (`JourneyMapDrawing.waiting`), so that it does not go aside once it is there. Each way is laid once for all that go along it (`TrackNet.Matched`), away from the main thread: 0.2 ms in the median, 11 ms
  for 90 km on a Mac, kept while it is used and gone with the survey. The marks where trams halt are moved onto the rails too (`VehicleBodies`).
  Trams, metros and rack railways that stand at their line's end lie on the tracks beyond it as trains do (`HopWayData.beyond`), not straight on from the way's last metres. To look at one: the picture `world-ride:46.8364,9.5460,18,60,330,rail`, whose camera
  goes along with the nearest vehicle of a kind.
- **On the right track** (`TrackNet`, `TrackWays`): the engine lays a train on its line's usual track, whatever its platform is that day. The day's boarding points are right, so the train is led over the
  surveyed tracks (swissTLM3D, `rails.bin`, whose lines meet at the points) from the platform's own track to where it is on the engine's way again, 700 m to 2 km from the stop, never back and never
  sideways. The track is chosen once for the way it comes on and the one it goes on, so it leaves from where it stood. Where tracks lie under others it is the one as high as the line's usual one. If it is
  not clear which (a boarding point in the middle of a platform), or no points lead there, the engine's way stays. Where four lines meet the survey does not say whether it is a plain crossing (most are)
  or a double slip: leaving the straighter line there counts as 100 m, so points nearby are taken instead. A platform that changes when the train is near is reached at the stop: it stands on the track it came on,
  fades out and in again on the other one (0.6 s, `Shown.change`), and is never seen going sideways. Its times and its speed stay the engine's: the way along the points counts as long as the
  engine's (2.4 % off at most). All of it is worked out away from the main thread before the train is shown; the survey is read in the background as soon as the map shows vehicles and its first frame is drawn, and goes after 90 s without a new way or with the app. The line of a journey takes the same way.
  Beyond both ends of a way the net gives 210 m more of the same track (`HopWayData.beyond`): a train that turns round at a stop, begins or ends there has half its length on them, and takes its height
  from them too. Straight on at points, and straight on where the track ends.
  At a buffer (the survey's track ends and no other lies there) it also says how many metres are left. Some boarding points are at the buffers, as in the RBS station of Bern: a train comes to stand
  before them and leaves from there (`VehicleBodies.within`), so that none stands beyond its track. It goes at half the pace of its times at first and comes to all of it within three times the metres
  that are missing, or on a shorter way as far as there is room: seen to leave and to halt on time (1.7 s off at most in the first 5 m). Of a way shorter than that it stands beyond the other end, and the
  next way, which knows of the same buffer, goes on from there. What it is kept back by is taken off before that: afterwards it would
  go back through the buffer. The camera that goes with a vehicle, and the flat map while it is dragged, go by its middle as it is drawn; before zoom 15,
  where it is a mark, by the place its times give (`VehicleLayout.drawsBodies`).
  Where tracks lie under others it is the one of the level the way came along on (`TrackNet.under`): under Bern's platform 2 lies a tunnel.
  At the border in Chiasso and Iselle the survey ends, not the track (`TrackNet.abroad`): of the 354 ends of tracks near a railway stop these are the only ones that are no end for its trains.
- **Which track a platform is at** (`PlatformTracks`, `platform-tracks.bin`): the nearest one is not always it. Bern's point for platform 3 lies on platform 4's track, so an IC 61 stood in the way of
  the S 3, which then was held back and lost most of its coaches. OpenStreetMap says which track has which number; where that is another one than the nearest, or not clearly it (6070 points, with those of the sectors), the file names the line of `rails.bin`
  (`python3 apps/ios/scripts/make-platform-tracks.py <answer>…`, see its head; run it after `make-rails.py` and with a new `platforms.bin`: a test tells when it is of another one). Points that stand for two tracks ("41/42") have both: two trains at one get a side each (`TrackWays.berth`).
  Between stations a train keeps to the left track where there are two (`TrackNet.route`): the one on the right counts 1.4 times as long.
- **Buses and funiculars** (`TrackSide`): buses keep to the right half of the road, a funicular's two cars to their own track. A funicular without a loop in `FunicularTracks` is laid on the survey's line as trains are
  (it was up to 8 m beside it), on funiculars' and rack railways' lines only; the last metres into a station that the survey does not have stay the engine's.
- **One waits** (`VehicleTrack`, `VehicleLayout.meet`): ten times a second each looks along its own way, as far as it needs to brake,
  whether another's body or way is in it, round curves, over switches and crossings. The one behind, or the later one, waits and
  catches up; of three that wait in a ring one goes. Of two trains at one platform the one that leaves first is in front. Two whose ways cross in front of a station (over less than
  120 m, from one side of the other to its other): the one that is there first goes, the other one waits before that place, as at a signal. On the open line, where both directions are often drawn on one line, none waits for one that comes. Trains whose tracks are at different heights in the survey do not meet (3.5 m). Only pairs whose surrounding boxes touch are compared, and along a way boxes round
  each eight stretches leave out what is further off than the nearest: the result is the same as when all of it is measured.
- **To the side**: two that come towards each other on one line, or lie closer than they are wide (ways are given to the metre), give way
  by 1.8 m each at most and at 0.8 m a second: trains to the left, buses to the right. In 3D buses go over to their bridge's deck as well ([map-3d.md](map-3d.md), "Beside their way").
- **Shorter**: what of a long train still lies in another is left out, whole carriages from an end. How many it has is not known anyway.
- **In one piece** (`VehicleBodies.seam`): where the way a train goes on to begins on another track than the present one ends on, its coaches would lie across: that way is cut to where it joins, or left away.
- **No longer than 500 m behind its times** (`VehicleLayout.mostBack`): a train whose way another one stands in for minutes by its times, though it is long gone. One that would wait further back than that fades out and is
  where its times have it.
- **Never a leap**: whose departure is known only a minute later is to be a kilometre further on at once. It fades out and in again there, as one that changes its track does (`VehicleMotion.show`).
- A train that turns round stands beyond the end of its way, on the track there, not folded onto it.
- From further away bodies are drawn wider than they are, but never wider than their track or lane.
- **Badges** move along their vehicle to where there is room; one without any goes, the open one's never.
- Tilted, the nearer body covers the one behind it (`VehicleLook.nearer`).

In 15 minutes of real answers (24 Dec 2026, 08:50) the time two lay in each other went from 1621 to 47 s round Bern station, from 2378 to
105 s round Zürich HB and from 501 to 62 s in Olten (all pairs added up); what is left is mostly trams at a stop for two lines.
Two and a half hours of real answers round Bern, Zürich HB, Olten, Luzern, Basel SBB and Lausanne (28 Dec 2026, 997 trains, a picture a second): two lay in each other for 23 s in all;
coaches were left out for 287 s in all; no train was further apart than 0.7 m beyond its couplings.
`VehicleBusyTests` plays nine minutes of each of the six stations at every test run; with `SANTIAGO_BUSY=<folder>` it plays longer recordings and tells what it finds.
The rules were made on those six. At 14 stations they were not made on (28 Dec, 13:57–14:47, an answer a minute): in one another 1 s in all, no coach left out, none more than 0.17 m from its coupling.
With times as an engine with #688 would give them: 16 and 2 s in one another, as many coaches left out.

A train that waits for none and lies where its times have it goes along with them, up to 2 m/s². Were it to speed up as slowly as one that was held up (1.2 m/s²) it would lie 100 to 400 m back each time a departure is known late:
that was more than 100 m for 11 679 s of those 2.5 hours, and is 1257 s now.

### Where a train is

The engine has no positions of trains: nobody publishes them for Switzerland. It has a forecast for each stop, and, a minute or two after it happened, the measured time. What the app makes of that:

- **How it runs between two stops** (`TrainRun`): as fast as the line allows. `rail-speeds.bin` has the speed limits of OpenStreetMap for the tracks of `rails.bin` (68 % of the network;
  `python3 apps/ios/scripts/make-rail-speeds.py <answer>`). Where more than 300 m are not known, or not sent, it goes as on most lines there, and faster or slower as its time wants it; a train speeds up with the power it has, brakes for a slower stretch, and leaves that only with its last coach. The run is
  stretched to the seconds the engine gives the hop. Checked with a phone in a real IC 8 out of Thun: 212 m gone between two moments where the engine's formula had 361 m, this one is within 25 m.
- **When it leaves and comes** (`LikelyTimes`): forecasts lean to one side, so a time that is not measured is moved: long-distance trains leave 18 s later and come 22 s earlier, regional ones 12 and 6 s. A hop gets no shorter
  than nine tenths of what it was: on a short one the train arrives later than told, by up to 17 s, and always before it leaves again. Where that leaves less than any train takes for so many metres it comes later still, by a tenth of the hop at most. That hangs on nothing the picture has: the time does not change as the map is moved.
  A measured time stays.
- **An engine that moves them itself** says what the forecast was (`Vehicle.forecast_dep`): the app reckons from that and takes the later of the two, so no departure is moved twice. One that says nothing has moved nothing.
- **The ride under way** keeps the engine's times, on the map too: its progress, "Get off" and the Live Activity go by them (`likely(_:isRidden:)`).
- **The engine's clock** (`EngineClock`): its answers tell whole seconds, so each is up to one behind; the latest of the last ones counts.

How far from the measured time a train is shown, in seconds: the mean, and in brackets how much later it really was in the middle of all. "With #688" is an engine that puts departures nobody measured later itself:

| | trains | engine today, alone | engine today, app | with #688, alone | with #688, app |
|---|---|---|---|---|---|
| **28 Dec, 13:57–14:47, 16 stations, numbers left as they were** | | | | | |
| Long-distance leaves | 68 | 52.9 (+20) | 47.9 (+2) | 49.0 (+12) | 47.4 (0) |
| Regional leaves | 83 | 36.7 (+24) | 31.3 (+12) | 28.8 (+12) | 28.6 (+6) |
| Long-distance comes | 67 | 42.4 (−25) | 34.5 (−3) | 42.4 (−25) | 34.5 (−3) |
| Regional comes | 83 | 26.7 (−16) | 24.7 (−10) | 26.7 (−16) | 24.7 (−10) |
| **28 Dec, morning, 14 stations, the numbers come from here** | | | | | |
| Long-distance leaves | 185 | 32.4 (+21) | 24.4 (+3) | 27.8 (+16) | 24.2 (+2) |
| Regional leaves | 550 | 22.7 (+14) | 19.9 (+2) | 18.9 (+6) | 19.4 (−1) |
| Long-distance comes | 192 | 42.0 (−24) | 35.8 (−2) | 42.0 (−24) | 35.8 (−2) |
| Regional comes | 517 | 20.4 (−8) | 19.3 (−2) | 20.4 (−8) | 19.3 (−2) |

**What that rests on is little:** one day between Christmas and New Year. The seconds of `LikelyTimes` come from the morning alone, and what was held back to check them is of the same morning. Only the afternoon, at other
stations (Geneva, Fribourg, Neuchâtel, Biel, Lugano, Bellinzona, Chur, St. Gallen, Murten and more), was not looked at before; it says the direction is right and regional trains still leave later than shown. #688 did not run: its
rule was reckoned on the same recordings. The speeds were checked against one ride in one IC 8. A working day with full trains has not been measured.

What is left is how each driver drives and how long the doors stay open: no forecast has that. What an answer says is two to three minutes old on average (`LiveInfo.age_s`), and a departure is known one to two minutes after it.
Nearer than some 20 s only a position gets: the phone's own on a train somebody is in, or the operators' own data, which are not public.

It is all Core Animation layers on one `MapGround`, pictures drawn once and then only moved. A display link runs whenever a
vehicle is known, the map is near enough and somebody sees it; it draws as seldom as nobody sees a difference
(`VehicleLook.due`), and at most 30 times a second in Low Power Mode.

`MapProjection` measures each frame how the ground lies on the screen, from four points, and with the camera's lens where something
at a height is (`point(_:height:)`). What is behind the camera of a tilted map has no point there, and is not drawn.

A frame with 200 vehicles round Zürich HB (`VehicleFleet`: ways of three hops, speeding up and braking, tram marks,
tunnels) takes 0.4 ms at zoom 14.5, 2.2 ms at 15.2, where most are in view, 0.7 ms at 16.5 and 2.3 ms tilted (median; optimised
build, on an M4 Mac). An unoptimised one takes up to 20 times as long.

The tunnels are OpenStreetMap's (`Resources/Data/Map/rail-tunnels.txt`, ODbL, © OpenStreetMap contributors): `node scripts/build-rail-tunnels.mjs` fetches them again.
The tracks in the open over them are swisstopo's (`open-tracks.txt`, 8 KB): `python3 apps/ios/scripts/make-open-tracks.py` makes them from `rails.bin`, so run it after `make-rails.py`.

Not ported: vehicles snapped to the drawn road and buses drawn pale in road tunnels (the web reads both from its vector tiles; the
engine's way is used as it is), the platforms' outlines under a train from near, and the web's full 3D models.

## Stops

Every stop of the timetable with its platforms, bays and piers comes with the app (`Resources/Data/Stops/platforms.bin`,
made by `scripts/build-platforms.sh` from the web app's data) and is read once, off the main actor.

- `StopsMapLayer`: large stations from zoom 9, every station from 12, boats and cable cars from 13, trams and buses from
  14; names from 15.5, each edge with its number from 17 (`StopIndex`), and all of this stays until the map is
  a tenth further away, because its zoom changes a little as it comes to lie on the land (`StopIndex.Detail`). Zoomed out quickly, small stops and all edges but the one with its stop's name go on the way. Where signs would lie on each other the
  more important one stays. Edges are drawn wherever the middle of their stop is, also out of view; the name then goes to
  an edge in view. While a journey is shown only the edges are (`setStops(.edges)`): its own stops have the names. Its limits by zoom hold for a tenth of a zoom, too (`StopIndex.Steady`).
- A tap on a stop opens its departures, on an edge that edge's (`stop.place(edge:)` → `app.open(.departures(…))`).
- `await app.stops?.nearestStops(to: here, count: 5)`: within a kilometre, by their nearest edge.
- More (an edge's level, bearing, sectors, stops in a box): `await PlatformStore.shared.pack()`, see `PlatformPack.swift`.

## Look

The map is to look like Santiago's, not like Apple Maps: a pale ground with few names, and on it what matters to a traveller.

- The ground is swisstopo's light base map as on the web, in the app's colours (`ground-colours.json`: name, light, dark), without its
  stops, or its satellite pictures with names, where rails are white: red is trouble. Our names are white there too, with the dark edge of swisstopo's. The choice is kept, as the web app's `mapView`.
  Where nothing of what is on the screen has a picture and none has come for six seconds, from the network or the cache, a notice says so,
  once (`PictureWatch`), but not while a trip is followed. It goes by the single tiles: MapLibre asks the network for one from the cache
  too, but holds that back until it expires.
- A station is a small square, a stop a dot, both in the accent with the name beside them in the same colour.
- The way ends at a filled drop with a hole and starts at an outlined one (`MapIcon.end`, `.start`); a drop with a glyph is
  something found.
- A ride is one plain line; only a colour that would not stand out has an outline. Its stops are white rings, the platform is a
  small dark plate. A walk is a row of dots, fainter below ground and where the way is only a guess. Under a roof a thin
  line joins them, and from zoom 15.5 small chevrons between them say which way it goes.
- Everything else (places, levels, platform numbers) is a glyph on a small white sheet (dark: charcoal) with a thin edge. `MapTheme`
  has the tones (`sign`, `edge`, `ink`, `accent`, `onAccent`), `MapDraw.swift` the signs.

Tilted, the world in 3D takes over (`map-3d.md`).

![Zoom 8, 12, 15 and 17 in light](images/map-light.jpg)
![Zoom 8, 12, 15 and 17 in dark](images/map-dark.jpg)
![A journey in light and dark, satellite pictures, zoom 18](images/map-journey.jpg)

Not here:

- **Signs at the mouths of tunnels**, for rides and walks: the line alone says that it goes underground. A ride is a hollow line there, on the flat map as in 3D ([Lines](map-3d.md#lines)), a *walk* is fainter: the engine knows its levels.
- **The washed-out map behind a journey** is not needed: the ground is always pale. On satellite pictures there is none.

## The ground and its engine

`node scripts/build-map-style.mjs` fetches swisstopo's styles and writes ours: what is drawn at which zoom, and how wide, stays theirs, the
colours are ours. A new layer of theirs stops the script until it has been given its colours.

- Two layers of views over one map: MapLibre calls `GroundMap.updateUserLocationAnnotationView` right before it draws a frame, and
  `MapHost.moved` puts every marker to where the camera is in that frame. It hands its picture to iOS together with the views' (one
  transaction) only while it has an annotation with a view: one that is never seen sees to that.
- The camera is moved in one place, `MapHost.send`.
- Shapes are sources and layers of the style, under its names (`slot-shapes`) or on top. Another style (dark, satellite) is
  loaded behind a picture of the last one, and all shapes go into it again.
- Of swisstopo's places only those stay that a traveller looks for or finds the way by (`PLACES` in the script): museums, churches, parks,
  hospitals; schools from near; no offices and firms. Where a name of ours stands theirs give way: an unseen layer on top (`name-room`)
  takes the room in MapLibre's own search for collisions. "© swisstopo, OpenStreetMap" (`MapCredit`) takes its room there too, but only at rest: in a move its place on the map is another in every frame.
  Then, and for lines and houses, a still picture under it fades into the ground's colour. In 3D the names of the ground are ours: they keep clear of it in a move, too
  (`reserved` in `MapLabelLayout.place`).
- After every move the map comes to rest once and lays out the names, whether MapLibre tells of it or not (`settleSoon`).
- `MapHost.world` is the way in for the world in 3D: its layer, the height of its ground for markers, names and taps, and
  `showsFlat`, which hides everything flat.

## Offline

Tiles, fonts and signs seen lately stay on the phone (300 MB). `MapKeep` adds two small packs: 2.5 km round where the traveller is, and the
journey that is followed (from near where one walks, boards and gets off, the rides up to zoom 12). Not in Low Data Mode, and round
the traveller not on a ride, nor at the stops of one (`MapKept.Stay`): a train would fetch some 20 MB on its way. They hold a few dozen tiles each:
[swisstopo's terms](https://www.geo.admin.ch/en/general-terms-of-use-fsdi) ask for fair use of the service ("an average of 20,000 users per
day … corresponds to fair use") and that whole datasets for offline use come from the download service. Use is free, also commercially, with the
source named; "©swisstopo" is [enough](https://www.swisstopo.admin.ch/en/terms-of-use-free-geodata-and-geoservices).

## Your location

A dot in the accent, a cone for the way the phone points, and round it how far off it may be. The locate button goes through off, in the middle, and turned
the way you face. The compass is there while the map is turned; a tap puts north up. Near a big station a button under them opens its levels ([world-levels.md](world-levels.md)). The map opens where you were last; without the permission
that place is forgotten, with the map kept round it (`MapKeep.forgetPlace`), and the dot goes.

## Pictures and measuring

`scripts/dev.sh shot <scene> out.png`: `map-bern`, `map-satellite`, `map-3d`, `map-zurich-stops`, `map-vehicles` (from the engine),
`map-fleet` (made up, always the same), `map-tiles` (hiking routes), each with a place of your choice:
`map-bern:47.378,8.540,16,60,30` (latitude, longitude, zoom, pitch, heading). With `-- -santiago.map.offline YES` the map gets no answer from the network;
what the simulator has kept of a place is still there.

`map-journey:Zürich, ETH>Bern@47.3765,8.5480,16` is a journey with the map alone, where you want to look at it.

`map-drift` stands vehicles on discs of the ground while the camera pans, zooms, turns and tilts, and says how far they are
off: one off its disc has slipped.

`map-meter` moves the map over Zürich HB for 12 seconds with 200 vehicles on it and writes on the map how many
frames were late, how long the main thread worked (`cpu`: this counts on a busy Mac), how long it took and with what (`MapCost`; `render` is
MapLibre's drawing, `commit` Core Animation's). `map-meter:bare` is the map alone,
`map-meter:vehicles` and `map-meter:markers` one of the two:

```sh
scripts/dev.sh build SWIFT_OPTIMIZATION_LEVEL=-O     # else it measures the unoptimised code
scripts/dev.sh shot map-meter meter.png --wait 25
```

### To be checked on a phone

- **MapLibre's first use of its shaders.** It has them compiled on the main thread; `map-meter` writes how long that took. In eight of nine runs in
  the simulator it was 48 to 138 ms in all, of which 11 to 17 ms came after the first map, the part `MapWarmUp` can save. In the ninth a single
  shader took 1,044 ms in the middle of a zoom, although `MapWarmUp` had run on that simulator before: so it does not rule the pause out.
  To find: which shader, whether iOS had thrown its cache away, and whether a new installation on a phone pauses at its first zoom out.
  Before the first map of a new installation `MapWarmUp.prepare` therefore draws one picture of 64 pt on MapLibre's own thread, with the ground's layers over a land of three shapes and nothing to fetch (`MapStyle.toPrepare`; both in `Map/MapPrepare.swift`, and `-santiago.prepares NO` starts a debug build without it), and at the
  screen's own scale (`nativeScale`), which MapLibre writes into its programs; the light ground has all of the dark one's, too. How much of the pause goes with it has not been measured. The picture is never cancelled: MapLibre lets the main thread wait for the end of one that is let go of.
  The styles' sources carry no credit (`attribution`): for each picture MapLibre had WebKit read every one on the main thread, 1.6 s on a busy Mac, though the picture shows none. The app's own credit is `MapCredit`.
- **Late frames at 120 Hz.** The aim is at most 1 % for the map alone. The simulator runs at 60 Hz and shares its Mac.
  Measured in turn with the map on MapKit before it, two runs each on a busy Mac, main thread a frame (ms), MapKit → MapLibre:

  | | pan | zoom | zoom again | tilt |
  |---|---|---|---|---|
  | map alone | 4.6, 3.6 → 3.5, 4.1 | 10.7, 5.7 → 9.7, 4.8 | 6.3, 5.3 → 4.8, 4.1 | 6.0, 4.8 → 7.4, 7.0 |
  | with stops and 200 vehicles | 6.2, 6.8 → 6.5, 5.0 | 9.1, 9.8 → 9.4, 6.6 | 8.6, 9.4 → 7.8, 6.5 | 11.2, 11.6 → 14.4, 13.6 |

  So flat it is no slower, and tilted it is 1 to 3 ms slower.

`VehicleLayer` marks its drawing with signposts (category "Vehicles") for Instruments. `MapHostTests` try the map view without a
window: what changed, the order of shapes, insets, zooms, names; `VehicleLayerTests` the vehicles on it.
