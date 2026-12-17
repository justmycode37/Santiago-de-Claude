interface EventListing {
  id: string;
  cat: 'language' | 'food' | 'legal' | 'jobs' | 'workshop' | 'community' | 'sport' | 'kids' | 'health';
  title: string;
  coordinates: LngLat;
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

type EventSeries = Omit<EventListing, keyof EventSession> & { sessions: EventSession[] };
