// A journey as a calendar entry (RFC 5545), made on the device: the file is opened by the calendar of the phone or computer.
export interface TripEvent {
  title: string;
  start: number;
  end: number;
  place: string;
  notes: string;
  url?: string;
  id: string;
  made: number;
}
const stamp = (ms: number) => new Date(ms).toISOString().replace(/[-:]|\.\d+/g, '');
const text = (s: string) => s.replace(/([\\;,])/g, '\\$1').replace(/\r?\n/g, '\\n');
/** A line of more than 75 bytes goes on in the next, after a space; no character is cut in two. */
export function fold(line: string): string {
  const enc = new TextEncoder(),
    out: string[] = [];
  let part = '',
    bytes = 0;
  for (const c of line) {
    const n = enc.encode(c).length;
    if (bytes + n > 75) [part, bytes] = [(out.push(part), ' '), 1];
    [part, bytes] = [part + c, bytes + n];
  }
  return [...out, part].join('\r\n');
}
export const calendarFile = (e: TripEvent) =>
  [
    'BEGIN:VCALENDAR',
    'VERSION:2.0',
    'PRODID:-//Santiago//Journey//EN',
    'BEGIN:VEVENT',
    `UID:${e.id}`,
    `DTSTAMP:${stamp(e.made)}`,
    `DTSTART:${stamp(e.start)}`,
    `DTEND:${stamp(e.end)}`,
    `SUMMARY:${text(e.title)}`,
    `LOCATION:${text(e.place)}`,
    `DESCRIPTION:${text(e.notes)}`,
    ...(e.url ? [`URL:${e.url}`] : []),
    'END:VEVENT',
    'END:VCALENDAR',
  ]
    .map(fold)
    .join('\r\n') + '\r\n';
