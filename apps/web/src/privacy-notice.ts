// What Settings › Privacy says (privacy-page.ts): what stays on the device, and what is sent to whom. Each sentence is true for the website; the iPhone app has
// its own (PrivacyNotice.swift). tests/test_infra.mts holds it to the code: a host the app asks is named here, and every sentence has its own German, French
// and Italian.
import SERVER from '../../../shared/server.json' with { type: 'json' };
export interface PrivacyHost {
  name: string;
  domains: string[];
  gets: string;
}
export interface PrivacyPart {
  head: string;
  /** Before the list; `server` stands between the two. */
  intro?: [string, string];
  says: (string | PrivacyHost)[];
  foot?: string;
}
export const OWN_SERVER = new URL(SERVER.engine).hostname;
export const PRIVACY_INTRO =
  'There are no accounts, ads or analytics. This page explains what stays on your device and what the app sends over the internet.';
export const PRIVACY: PrivacyPart[] = [
  {
    head: 'Stays on this device',
    says: [
      'Your position. Journeys, walks and departures from where you are are worked out on this device.',
      'Home, Work, the places you star, and the ones you pin on the Now page. Journeys to and from them are worked out on this device, too.',
      'Your settings and language, including your walking speed and accessibility preferences.',
      'Your search history. You can switch it off or clear it in Settings.',
      'The last place you were at, to about 10 metres, and a picture of the map there, so that the map opens at once.',
      'The journeys and departures near you that the Now page last showed, and where you were then. They go when you clear your search history or switch it off, and those older than 12 hours when the page next has new ones.',
      'Your measurements while “Adjust to how I walk” is on.',
      'The trips you confirm for fare suggestions, and the travel profile you enter with them.',
      'Journeys you save, the journey you had open, and what an add-on keeps, such as a hike you import.',
      'The timetable and the parts of the map that were loaded, for when there is no network.',
      'The camera’s picture and what AR and Scan read in it.',
    ],
    foot: 'Clearing this website’s data in your browser removes all of it.',
  },
  {
    head: 'Sent to our server',
    intro: [
      'Your device runs searches, plans journeys and calculates vehicle positions. It downloads data from',
      'Cloudflare carries these requests and can read their contents.',
    ],
    says: [
      'Requests for parts of the search index, map and transport network. The files requested can reveal parts of your search, the area you are looking at, and roughly where you are or travel.',
      'The train operator, number and date when the app requests the order of the coaches.',
      'While the app is open, it loads the timetable and the delays of all Switzerland: the same files for everybody.',
      'Your IP address, as every website does.',
    ],
    foot: 'The server stores none of these requests. Cloudflare may keep its own records of the connections.',
  },
  {
    head: 'Shared journeys',
    says: [
      'Anyone with a journey link can see its start, destination, intermediate stops, rides and times. The server does not store the shared journey.',
      'A journey from your location starts in the link at the stop where you get on. On foot all the way, or with a via stop before the first ride, it starts where you stand.',
    ],
  },
  {
    head: 'Sent to others',
    says: [
      {
        name: 'GitHub',
        domains: ['justmycode37.github.io'],
        gets: 'Hosts the app. Requests can reveal the area of the map you look at, station models along a journey, ski and bike areas you view or are in, and event photos you load.',
      },
      {
        name: 'swisstopo',
        domains: ['vectortiles.geo.admin.ch', 'wmts.geo.admin.ch', '3d.geo.admin.ch', 'api3.geo.admin.ch'],
        gets: 'Draws the map. It gets the parts you look at. For when there is no network it also gets the area up to about 2.5 km around you, and the area along a journey you follow. With the Hiking add-on: the hikes you search for, and the path of a hike you open, but not of one you import, for its height profile.',
      },
      {
        name: 'Mapterhorn',
        domains: ['tiles.mapterhorn.com'],
        gets: 'Gives the shape of the land in 3D. It gets the parts of the map you look at.',
      },
      {
        name: 'Wikimedia',
        domains: ['commons.wikimedia.org', 'upload.wikimedia.org', 'thumb.wikimedia.org'],
        gets: 'Holds the photos of places and stops, and part of those in Explore, which are loaded as they are shown. It gets which photos you load, and in Explore that tells what is suggested near you. A few places’ photos are on another website that OpenStreetMap names, and that website then gets the same.',
      },
      {
        name: 'Opendata.ch',
        domains: ['transport.opendata.ch'],
        gets: 'Receives journey stations and times to look up a ticket price.',
      },
      {
        name: 'Google Translate',
        domains: ['translate.googleapis.com'],
        gets: 'Only when you choose a language other than English: the language, and the app’s text on your screen. In German, French and Italian only the few texts the app has no translation of. The names of stops, lines and places and what you type are left out, but a message about a disruption or an event’s text can still name one.',
      },
      {
        name: 'LiftRadar',
        domains: ['liftradar.eu'],
        gets: 'Only while Lift busyness is on, or after you tap “Check which lifts are open” in Ski day: which ski areas it is about.',
      },
      {
        name: 'Lift companies',
        domains: [],
        gets: 'Only when you open a ski area’s piste map: the website of its lift company, or the one that holds its pictures, gets which map you open.',
      },
    ],
    foot: 'Each of these sees your IP address and what is listed.',
  },
];
export const PRIVACY_FOOT = [
  'A link you open, such as a ticket at sbb.ch, takes you to that website with the journey it is for.',
  'Your position comes from your phone or browser, and only after you allow it there.',
];
export const privacyTexts = (): string[] => [
  PRIVACY_INTRO,
  ...PRIVACY.flatMap((p) => [
    p.head,
    ...(p.intro ?? []),
    ...p.says.flatMap((s) => (typeof s === 'string' ? [s] : [...(s.domains.length ? [] : [s.name]), s.gets])),
    ...(p.foot ? [p.foot] : []),
  ]),
  ...PRIVACY_FOOT,
];
