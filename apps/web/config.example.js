// Copy this file to config.js (it is not committed) to change the settings below.
// Without config.js live data comes from the engine at the address in shared/server.json.
//
// kanteUrl sets the source of timetable files, live data, metadata and train formations.
// The browser computes searches, journeys, departures and vehicle maps locally.
// Set '' or use ?kante=off to disable the engine. For local development use
// ?kante=http://127.0.0.1:8080. Links cannot select a different remote host.
//
// appUrl: the address this copy of the app is published at, used for the links it shares (a shared journey). Only
// for a copy whose own address no one else can open, such as an app package that serves the page at
// https://localhost: set it to 'https://justmycode37.github.io/Santiago-de-Claude/'. Left out: the page's own address.
window.APP_CONFIG = {
  // kanteUrl: 'http://127.0.0.1:8080',
};
