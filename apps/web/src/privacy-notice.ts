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
  'There is no account, no advertising and no analytics. To plan a journey the app has to send some things over the internet. This page lists all of them.';
export const PRIVACY: PrivacyPart[] = [
  {
    head: 'Stays on this device',
    says: [
      'Your position. Journeys, walks and departures from where you are are worked out on this device.',
      'Home, Work, the places you star, and the ones you pin on the Now page. Journeys to and from them are worked out on this device, too.',
      'Your settings and language. The walking and accessibility settings are also sent with the journey requests listed below.',
      'Your search history. You can switch it off or clear it in Settings.',
      'The last place you were at, to about 10 metres, and a picture of the map there, so that the map opens at once.',
      'The journeys and departures near you that the Now page last showed, and where you were then. They go when you clear your search history or switch it off, and those older than 12 hours when the page next has new ones.',
      'The measurements behind “Adjust to how I walk”, while it is on. The walking speed they set is sent like any walking speed.',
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
      'The search, live vehicles, and journeys between places you search for come from our own server:',
      'It is reached through Tailscale, which passes the requests on and cannot read them. The server gets:',
    ],
    says: [
      'What you type in the search, without your position. This happens without planning a journey.',
      'The start and end of a journey and the places on the way, when you have just picked all of them in the search or on the map. A journey with your position, a saved place or a pin in it is not sent.',
      'With such a journey request, the settings it is planned with: walking speed, stairs, escalators and wheelchair access, hills, extra change time, the longest walk and the transport types.',
      'The trains of such a journey, for their delays and the order of their coaches, and the parts of the map its walks need.',
      'The stops whose departures you open, and the vehicles you tap.',
      'The part of the map you look at, once you have moved it away from where you are: for the live vehicles, the departures there, and a kind of place you search for.',
      'While the app is open, it loads the timetable and the delays of all Switzerland: the same files for everybody.',
      'Your IP address, as every website does.',
    ],
    foot: 'The server stores none of these requests. Tailscale may keep its own records of the connections.',
  },
  {
    head: 'Shared journeys',
    says: [
      'A shared journey is its link and nothing else: our server keeps nothing of it. The link says where the journey starts and ends, the stops you added on the way, and its rides with their times. Anyone who has the link can see it. Whoever opens it may ask our server for its stops and trains.',
      'A journey from your location starts in the link at the stop where you get on. On foot all the way, or with a via stop before the first ride, it starts where you stand.',
    ],
  },
  {
    head: 'Sent to others',
    says: [
      {
        name: 'GitHub',
        domains: ['justmycode37.github.io'],
        gets: 'Hosts the app. Some requests tell where you look or travel: the places around the middle of a map you have moved, the 3D models of stations you open or that are on a journey sent to our server, the ski and bike areas you look at, and the pictures of events.',
      },
      {
        name: 'swisstopo',
        domains: ['vectortiles.geo.admin.ch', 'wmts.geo.admin.ch', '3d.geo.admin.ch', 'api3.geo.admin.ch'],
        gets: 'Draws the map. It gets the parts you look at, so also the area around you when the map shows it. With the Hiking add-on: the hikes you search for, and the path of a hike you open, but not of one you import, for its height profile.',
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
        gets: 'Gets the stations and times of a journey you open, for its ticket price. Where our server does not know a train’s coaches, it also gets which train you look at and the day; where it does not know how full the train is, your boarding station and departure time.',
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
  {
    head: 'Only when our server has no answer',
    says: [
      {
        name: 'Photon (Komoot)',
        domains: ['photon.komoot.io'],
        gets: 'What you search. For a kind of place, such as a café, also the middle of a map you have moved, to about 100 m.',
      },
      { name: 'swisstopo', domains: ['api3.geo.admin.ch'], gets: 'What you search.' },
      {
        name: 'OpenStreetMap',
        domains: ['api.openstreetmap.org'],
        gets: 'Which places are in your results, for their opening hours.',
      },
      {
        name: 'Wikidata',
        domains: ['www.wikidata.org'],
        gets: 'Which places are in your results, for their photos.',
      },
    ],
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
