// Copy this file to config.js (it is not committed) to change the settings below.
// Without config.js the search uses OpenStreetMap, which needs no key, and live data comes from the hosted engine.
//
// googlePlacesKey: adds Google Places to the place search: Google's predictions while typing, its results list, and
// a place's rating, hours, photos and reviews when you open it, all kept within Google's free monthly caps.
// The key: Google Cloud console → enable "Places API (New)" (and "Maps Embed API" for the free fallback card) →
// Credentials → API key. Restrict it to those two APIs and to your site's address (HTTP referrers), because the
// page sends it from the browser. Set the daily quotas too: docs/places-data.md#place-search-and-google-places.
// googlePlacesMode: 'embed' never calls the Places API (search and lists stay on OpenStreetMap); a place's card
// offers Google's own card (Maps Embed API: free, no limit). Only "Maps Embed API" is needed then.
// googleDailyLimits: lower per-device daily limits than places.ts's ({ details: 10, photo: 10 }).
//
// kanteUrl: the Kante engine journeys, departure boards and live data come from (see docs/journeys.md). Leave it
// out for the hosted engine (https://kante.omniroute.app), set e.g. 'http://127.0.0.1:8080' for one on this
// machine, or '' to switch it off (the app then says that journeys and departures are unavailable; the map,
// search, events and places keep working).
// For a quick test without config.js, add ?kante=http://127.0.0.1:8080 to the page address (only an engine on this
// machine is accepted that way; any other ?kante=<url> is ignored); ?kante=off or ?engine=off switches it off.
// engine.js, the engine's one client, reads it.
//
// formationKey: an opentransportdata.swiss key for the Train Formation Service, only for a test on your own machine:
// the 3D station view then asks the service itself for a train's coaches, instead of the engine (which keeps its
// key on the server). Never on a public site: the page sends it from the browser. docs/train-formation.md
//
// appUrl: the address this copy of the app is published at, used for the links it shares (a shared journey). Only
// for a copy whose own address no one else can open, such as an app package that serves the page at
// https://localhost: set it to 'https://justmycode37.github.io/Santiago-de-Claude/'. Left out: the page's own address.
window.APP_CONFIG = {
  googlePlacesKey: '',
  // googlePlacesMode: 'embed',
  // kanteUrl: 'http://127.0.0.1:8080',
};
