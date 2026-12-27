# The base layout

Decided by the user on 23 December 2026, from sketches (`images/layout-sketch.png`: the measure for places, sizes and what is on a page; the
look itself is in [design.md](design.md)). It replaced the map with a sheet that is always there, the ••• fan and the settings button.

Not another maps app and not another timetable form: the app **answers first**. What people open it for, and where the answer is:

| "I have to get to work" | **Now** says when to leave, without typing |
|---|---|
| "What leaves here?" | **Now**, just below |
| "Where is it?" | **Map** |
| "What can I do today?" | **Explore** |
| "I'm on my way" | **the strip** above the tabs, on every page |
| settings, rarely used things | **the side menu** |

## Always there

- **Three tabs** at the bottom: Now, Map (in the middle), Explore. Three symbols that stand free, without a bar, an edge or a word: grey outlines, the chosen one
  filled: the app's own house (`AppSymbol.house`, drawn by `scripts/build-symbols.mjs`; also Home wherever it shows), the map and a signpost,
  on a soft pill (74 × 46 pt, `Palette.chosen`). The pill slides to the next tab, its front edge ahead. Under a finger that slides along the tabs it is a lens of
  clear Liquid Glass that stretches a little and enlarges what is under it, then settles into the pill again. Held long with large text a tab shows its name.
- **The edges of the screen are soft**, subtly, and only behind what always stands there: under the clock and behind the tabs what scrolls gets a little blurred and sinks
  into the page's colour, line by line. At the lower edge of the round buttons and above the strip everything is sharp. On
  what scrolls it is the system's own soft scroll edge (`softEdges()`), by the height of what is in the `safeAreaBar`s; it needs something in them, so room kept free is a
  `BarRoom`, never `Color.clear`. At the foot of Now, Explore and what is opened from them that lets large words through among the tabs, only paler: there it is `EdgeBlur` too
  (`blurredFoot`), a strong blur, full from the strip's lower edge on, with less of the page's colour over photos (`EdgeReach.overPhotos`), so that they keep theirs.
  An opened screen with buttons at its foot gives them to `footBar`, not to a `safeAreaBar`: there, and in the sheet over the map, the same one blur begins behind the buttons, between them and what scrolls
  (over the bar's room and under the bar: what lies under a `safeAreaBar` is not blurred, only paler). While the search is open it lies behind its field and down to the keyboard (`blurredField`).
  Over the map, where nothing scrolls, `EdgeBlur` draws the same, shorter still (`EdgeReach`),
  with a little grain under the colour, so that the few shades between the map and the page make no bands. In a card over the map nothing of what scrolls is seen behind the head,
  nor behind "Show full journey" at the foot (`cardEdges`): large words would stand in others there. It ends within the head's own lower edge.
  Over the aerial photos a pale colour would be a fog: there the photo itself goes on to the end of the screen, a little blurred and darker (`HeldBlur` held at a small radius, and black over it),
  and what stands on it, the clock too, is white (`OnPhoto`, `WhiteClock`); with Increase Contrast or Reduce Transparency it is the page's solid colour as elsewhere. At the start of a list nothing is to be seen
  of it, nor at its end. The strip is glass with some of the page's colour in it, so that its words stay readable over a badge.
- **The strip** above it, as wide as the screen but for its margins: "Where to?" with the pin, and the turn arrow, which opens the timetable with both ends.
  Under way it is the trip instead: line badge, next step in a few words ("Get off at Olten in 4 min"), grey second line, a cross that ends it after a question; a tap
  opens the guide on the map. "Where to?" is in the side menu then ("New trip" and the search): beside the step there is no room for it.
  It stays the same view while pages change (as the song in Apple Music does).
- **Top left** two lines: the side menu. **Top right** one round button at most on Now (where I am), on the map its buttons in a column (design.md).
- No sheet while there is nothing in it. A card, a search, journeys and the guide come up as the sheet over the map, over the strip and the tabs too; its ✕
  or pulling it down brings those back.

## Now

Large heading. A card each for **Work, Home and the usual routes** (saved trips, then the ones searched most; at most four, chosen on the phone;
while the page is on show your position goes to our server with each of them, as for any journey, and Settings › Privacy says so): name, first line and platform, and large at the end *in how many minutes to leave*, with the arrival below. The next one if the first cannot
be reached any more; "from here" is where you are. A tap opens its connections, a swipe to the right pins it on top, one to the left deletes it, holding it offers the same and more ([now.md](now.md), "Swiped"). A place that is where you are already has no card.
Below: **From here**, the departures of the nearest stops as they are today. First day: one quiet row "Add Home and Work", then the departures.
Pull to refresh; minutes go on by themselves; offline what is known, and said so.

**Where to?** is the same search on every page: the strip itself becomes the field and moves up to the keyboard, what is found stands over it. What differs is where it leads.
On **Now and Explore** a destination opens the **timetable** page: from, to and swap, chips for when, via and options, below them the connections. A connection opens as a
page; the round map button, a tap on one of its steps and Start go to the map. The arrow at the strip's end opens the timetable with nothing chosen: saved and
recent places stand under the field then. The arrow back from the timetable ends the trip, unless it is being followed. There is one trip at a time. Places found by kind ("Restaurants") are shown on the map
from every page, as their list is one with it.

## Map

The map as it is, 3D included, all the way to the edges, with nothing on it but the two round buttons, the strip and the tabs. **Where to? from the map** is the same search;
places and ways are shown on the map with the sheet (trip card at the top, connections below), as today. Views (normal, satellite, 3D), events and places on the map
and the piste map: a small sheet behind the **layers button** under the location button.

## Explore

No map, and large photos that make one want to go ([explore.md](explore.md)). **What is good for today** is the cover, one photo from edge to edge for each: up to four suggestions that are true now, with when to leave and how long
the way is: events near you, ski areas, hikes for the season and the light that is left, day trips. Below: large tiles **Skiing, Hiking, Events, Day trips** (Mountain biking in summer in place of skiing), each opening its list, and the weekend.
Only what the app knows; nothing made up, nobody pays to be in it, and a photo that is not of the place is said to be an example. A tile whose add-on is off
turns it on and opens its list. What needs a map opens it on the Map page.

## The side menu

As in the ChatGPT app: on **Now and Explore a swipe from left to right** anywhere brings it in with the finger, but on a card of Now, which is pinned that way: there it begins at the edge of the screen; on the map only the two lines do (a swipe moves the map). The page
**stays where it is and blurs** the further the menu is in: softly all over, and strongly along the whole side the menu comes from, from the top of the screen to its foot. Where words stand
it reaches as far as they do, elsewhere much less far; the contour is so calm that no single line is to be seen in it, and it ends in one long fade (250 pt). The page keeps its colours, and gets no
grey or white layer; over a photo the words have a soft shade close to them instead, so that they are readable over snow (`MenuVeil` has the numbers). The menu's texts slide in over it. Not a
panel, no edge, no shadow. The page itself is not touched: three of the system's blurs lie over it (`MenuBackdrop`, `HeldBlur`), two of them with a mask made from the rows' frames, anew only
when the rows change, never while the finger moves; and nothing goes on once the menu stands still. Over the aerial photos the menu is white on dark, by day too. With Reduce Transparency the
page's solid colour is there instead.

- Now, Map, Explore (large)
- **More**: Stations in 3D, AR camera, Follow a train, Saved places, Events, the piste map (while you are on the slopes), Add-ons. An add-on that is off
  opens its page to turn it on; what the phone cannot do is left out.
- At the bottom, floating: **New trip** (the one filled capsule) and on one piece of glass search, light or dark, settings (a clear gear)

The switch shows what a tap switches **to**: a sun while the app is dark, a moon while it is light. The symbol turns into the other, the whole app fades over and the menu
stays open. It only changes the setting; `WindowLook` puts that on the window, whoever changed it. Held: Light, Dark, Same as the iPhone. VoiceOver: "Switch to light", "Switch to dark". In the background the look is held:
iOS takes the app switcher's pictures there in light and in dark, and every page would be laid out anew for them on the main thread (with a trip followed 2.9 s of work, held 1.7 s,
measured in the simulator). Should the iPhone change its look meanwhile, the app has it as soon as it is opened.

A tap beside it, a swipe back or choosing something closes it. VoiceOver: a page of its own with "Close"; Reduce Motion: it fades; Reduce Transparency: a plain ground.
Right to left everything is mirrored, the swipe too.

## How it is built

- `AppPage` (now, map, explore) in `AppModel.page`; `App/Shell/`: `RootView`, `PageTabs`, `Strip`, `SideMenu`. The pages are `Now/NowPage.swift`, `Map/MapPage.swift`,
  `Explore/ExplorePage.swift`; each stays alive while another is on show, and the map rests while it is covered.
- **At the start only the page the app opens on is made.** The map follows behind it at once ([map-3d.md](map-3d.md), "Before the map is opened"), Explore some seconds later, once nobody drags or types (`MadeAhead`); who opens one before, also by a link, a widget or a notification,
  has it made then. What the app needs without its map is not in `MapPage`: the position and what is asked of it (`MapTraveller`), the stops and tunnels a followed trip knows. The side menu is made when it is first opened.
- Now and Explore have a `NavigationStack` of their own (`app.paths[.now]`), the map's is the sheet's. `app.open(_:)` is still the only way to open something: a route that needs the
  map (`SheetRoute.needsMap`: a guide, a vehicle, slopes, a hike's way) goes to the Map page and its sheet, any other opens on the page that is on show.
- The tabs are a bar of our own, not the system's `TabView`: its bar is a glass capsule with a word under each symbol, and it takes the pages that are not on show out of
  the window, the Metal map too, which then has to begin again.
- The map's sheet is `Map/MapSheet.swift`; what opens over everything (settings, the AR camera, 3D stations, the tour, the trip's small sheets) is presented by the page or by
  that sheet, whichever is on top, one after the other (`App/Shell/Covers.swift`).
- The search (`Strip`, `SearchPageView`) has its field at the foot, on the keyboard: it is where the strip was and where the thumb is.
- The strip asks `StripContent` (search or trip) and knows nothing of tracking itself.
- Scenes for pictures: `now`, `now-first`, `timetable` (and `-start`, `-journey`, `-none`), `map`, `explore`, `side-menu`, `side-menu:0.5` (half way),
  `side-menu-map`, `search-from:explore/Bern`, `strip-trip`, `strip-trip:map`, `map-layers`, `stations`, `notices` and `notices:map` (both kinds at once); `menu-meter` measures the menu's frames. `dev.sh shot … --calm` has
  Reduce Motion and Reduce Transparency on, `-- -santiago.width 375` is as narrow as the smallest iPhone.
