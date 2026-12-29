// Copy this file to config.js (it is not committed) to change the settings below.
// Without config.js live data comes from the engine at the address in shared/server.json.
//
// kanteUrl: the Kante engine journeys, departure boards and live data come from (see docs/journeys.md). Leave it
// out for the one of shared/server.json, set e.g. 'http://127.0.0.1:8080' for one on this machine, or '' to switch it off (the app then says that journeys and departures are unavailable; the map,
// search, events and places keep working).
// For a quick test without config.js, add ?kante=http://127.0.0.1:8080 to the page address (only an engine on this
// machine is accepted that way; any other ?kante=<url> is ignored); ?kante=off or ?engine=off switches it off.
// engine.js, the engine's one client, reads it.
//
// The browser answers journeys, walks, departures and trips itself where it can, with the engine's files and live data
// (engine/client/README.md); the engine answers the rest. kanteInBrowser: false leaves all of them to the engine, as
// ?engine=server does for one visit.
//
// appUrl: the address this copy of the app is published at, used for the links it shares (a shared journey). Only
// for a copy whose own address no one else can open, such as an app package that serves the page at
// https://localhost: set it to 'https://justmycode37.github.io/Santiago-de-Claude/'. Left out: the page's own address.
// journeyPreviewUrl: HTTPS origin serving /j/{token}. The host sees the shared itinerary.
// Leave unset on static hosting to keep it in the URL fragment.
window.APP_CONFIG = {
  // journeyPreviewUrl: 'https://preview.example.org',
  // kanteUrl: 'http://127.0.0.1:8080',
  // kanteInBrowser: false,
};
