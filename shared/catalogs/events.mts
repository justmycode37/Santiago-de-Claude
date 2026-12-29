export interface EventListing {
  id: string;
  cat: 'language' | 'food' | 'legal' | 'jobs' | 'workshop' | 'community' | 'sport' | 'kids' | 'health';
  title: string;
  coordinates: [lng: number, lat: number];
  city: string;
  venue: string;
  when: string;
  through?: string;
  cost?: string;
  attendance?: string;
  about: string;
  audience: string;
  tags: string[];
  url: string;
  image?: string;
  imageSource?: string;
  areaOnly?: boolean;
}

interface EventSession {
  id: string;
  when: string;
  url: string;
  through?: string;
  cost?: string;
  attendance?: string;
}
export type EventSeries = Omit<EventListing, keyof EventSession> & { sessions: EventSession[] };

export function expandSeries(series: EventSeries[] = []): EventListing[] {
  return series.flatMap(({ sessions, ...event }) => sessions.map((session) => ({ ...event, ...session })));
}

export const listings: EventListing[] = [
  {
    id: 'speak-out-dinner',
    cat: 'food',
    title: 'Free dinner at Speak-Out',
    coordinates: [8.544008, 47.374928],
    city: 'Zürich',
    venue: 'Gassenküche Speak-Out, Häringstrasse 3',
    when: 'Weekdays from 20:00',
    cost: 'Free meal',
    attendance: 'Drop in',
    about: 'A warm meal is served from 20:00. Check the visitor page for seasonal Wednesday closures.',
    audience: 'Open to everyone',
    tags: ['free-food'],
    url: 'https://www.speakout-zueri.ch/besuchen',
  },
  {
    id: 'aoz-german-oerlikon',
    cat: 'language',
    title: 'Beginner German at PBZ Oerlikon',
    coordinates: [8.545239, 47.411751],
    city: 'Zürich',
    venue: 'PBZ Oerlikon, Hofwiesenstrasse 379',
    when: 'Tuesdays, 09:30–11:30',
    cost: 'Free',
    attendance: 'No registration needed',
    about: 'Practise German for everyday situations. See AOZ’s course page for holiday closures.',
    audience: 'Adults in the city of Zürich who speak little or no German',
    tags: ['language', 'newcomers'],
    url: 'https://aoz.ch/de/kurse-und-angebote/deutsch-der-bibliothek',
  },
  {
    id: 'witikon-language-cafe',
    cat: 'language',
    title: 'German conversation café in Witikon',
    coordinates: [8.594219, 47.360008],
    city: 'Zürich',
    venue: 'GZ Witikon, Witikonerstrasse 405',
    when: 'Tuesdays in even-numbered weeks, 11:30–12:30',
    cost: 'Free',
    attendance: 'No registration needed',
    about: 'Practise speaking German in an informal group. The café takes a break during city school holidays.',
    audience: 'Anyone who wants to practise German',
    tags: ['language'],
    url: 'https://gz-zh.ch/gz-witikon/programm/',
  },
  {
    id: 'bbz-advent-2026',
    cat: 'community',
    title: 'Advent gathering at BBZ Zürich',
    coordinates: [8.395218, 47.418839],
    city: 'Dietikon',
    venue: 'BBZ Zürich, Moosmattstrasse 30',
    when: '10 December 2026 from 14:30',
    cost: 'Ask the organizer about cost',
    attendance: 'Advance registration required',
    about:
      'An Advent afternoon gathering at the Swiss Federation of the Blind and Visually Impaired’s community centre. Contact the centre to register.',
    audience: 'Blind and low-vision people',
    tags: ['blind-low-vision'],
    url: 'https://sbv-fsa.ch/bbz/zuerich/',
    through: '2026-12-10T23:59:59+01:00',
  },
  {
    id: 'bbz-ceramics',
    cat: 'community',
    title: 'Clay workshop at BBZ Zürich',
    coordinates: [8.395218, 47.418839],
    city: 'Dietikon',
    venue: 'BBZ Zürich, Moosmattstrasse 30',
    when: 'Usually Tuesdays',
    cost: 'Ask about course and materials fees',
    attendance: 'Contact the organizer',
    about: 'Work with clay at the BBZ. Contact the centre for the next workshop time and availability.',
    audience: 'Blind and low-vision people',
    tags: ['blind-low-vision'],
    url: 'https://sbv-fsa.ch/bbz/zuerich/',
  },
];
