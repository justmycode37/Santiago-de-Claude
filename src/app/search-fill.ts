// Suggestion fill helpers (↖ button): street-without-house-number expansion and town scoping.
const HOUSE_NUMBER = /^(.*\S)\s+(\d+(?:\s?(?:bis|ter|quater)|[a-z])?(?:\s*[./,-]\s*\d*[a-z]?)*)$/iu;
const norm = (s: string) => s.replace(/\s+/g, ' ').trim();
const numbers = (s: string) => s.match(/\d+/g) ?? [];

export function fillText(title: string, kind: string, typed: string): string {
  const name = norm(title);
  if (!name) return typed;
  const m = kind === 'address' ? HOUSE_NUMBER.exec(name) : null;
  if (m && m[1].length >= 2 && /\p{L}/u.test(m[1])) {
    const inStreet = numbers(m[1]);
    const mine = numbers(typed);
    const ownNumber = mine.length > inStreet.length || mine.some((n, i) => !inStreet[i].startsWith(n));
    if (!ownNumber) return `${m[1]} `;
  }
  return `${name} `;
}

export function placeOf(kind: string, subtitle: string | undefined): string | null {
  const t = norm(subtitle || '');
  return kind === 'address' && /^\d{4} \S/.test(t) ? t : null;
}

export function withPlace(text: string, street: string, place: string): string {
  const t = norm(text);
  const st = norm(street);
  if (!st || t.length <= st.length || !onStreet(t, st)) return text;
  return /^ ?\d+ ?[a-z]?$/iu.test(t.slice(st.length)) ? `${t} ${place}` : text;
}

export function onStreet(text: string, street: string): boolean {
  const t = norm(text);
  const st = norm(street);
  return !!st && t.slice(0, st.length).toLocaleLowerCase() === st.toLocaleLowerCase();
}
