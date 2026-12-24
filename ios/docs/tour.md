# The tour and the first start

Port of `src/onboarding.ts` (docs/onboarding.md in the web app). Code: `Santiago/Onboarding`.

**The first start** opens on the map. `LocationCard`, once, says what the position is for and asks the system's question only on
"Continue", where it can be declined. An iPhone in a language that is not one of the app's four gets a line in that language on the card, and on the tour's first
page, that the app has it too (`LanguageOfferLine`): it opens the Language page. The sentences are in `Settings/Model/LanguageOffer.swift`; nothing is asked of Google before a language is chosen.

**The tour** (Settings › Take a tour) is a full-screen cover: welcome, demo, walking speed, access needs. Answers go straight into
`Settings`. Its map (`DemoMapView`, an `MKMapView` of its own, since the app's belongs to `Map/`) is there from the welcome page on,
turning slowly round Hirschengraben.

**The demo** is `DemoTimeline.frame(at:)`, a pure function of time over the web app's own points (`Model/DemoRoute.swift`): the walk to
tram platform B, one stop on tram 9, the walk to the main entrance. `DemoPlayer` runs its clock: the trip at a glance stays at least
3.8 s and until the map is there; after 12 s without one it says so and "Continue" goes on; a finger held on the picture (or on
the button at its edge) plays it at twice the speed; with Reduce Motion "Next" shows each act as a still.

The tram has the official colour of Bern's line 9 (yellow), the walks are grey.

Tests: `OnboardingTests`.
