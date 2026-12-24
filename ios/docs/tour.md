# The tour and the first start

Port of `src/onboarding.ts` and `onboarding.css` (docs/onboarding.md in the web app). Code: `Santiago/Onboarding`.

**The first start** opens on the map. `LocationCard`, once, says what the position is for and asks the system's question only on
"Continue", where it can be declined (the web asks at once). An iPhone in a language that is not one of the app's four gets a line in that language on the card, and on
the tour's first page, that the app has it too (`LanguageOfferLine`): it opens the Language page. The sentences are in `Settings/Model/LanguageOffer.swift`; nothing is
asked of Google before a language is chosen.

**The tour** (Settings › Take a tour) is a full-screen cover that comes and goes without the system's slide, as on the web: welcome, demo, walking speed, access
needs. Answers go straight into `Settings`. VoiceOver's two-finger scrub leaves it.

**The demo** is `DemoTimeline.frame(at:)`, a pure function of time over the web's own points, speeds and zooms (`Model/DemoRoute.swift`,
`Model/DemoTimeline.swift`): the walk to tram platform B, one stop on tram 9, the walk to the main entrance. `DemoEye` is the camera, which comes after you softly.
`DemoPlayer` runs the clock: the trip at a glance stays at least 3.8 s and until the map is there; after 12 s without one it says so and "Continue" goes on; a finger
held on the picture (or on the button at its edge) plays it at twice the speed; with Reduce Motion "Next" shows each act as a still.

Its map (`DemoMapView`) is a MapLibre view of its own, as the app's belongs to `Map/`: the app's ground (`MapStyle`), over it the houses, 15 m high, and the ways. The
stops and you are views that go with each frame. The tram is red as on the web, not in the yellow of Bern's line 9.

The drawing on the first page, the signs and the colours come from the web's files through `scripts/build-web-look.mjs` (`WebIcon.TourArt`, `WebIcon.Tour`, `Palette.ob…`).

Pictures: `dev.sh shot tour`, `tour-demo`, `tour-speed`, `tour-access`, `first-start`. Tests: `OnboardingTests`.
