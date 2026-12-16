// German regional variants (de-DE, de-AT) layered over Swiss German src/i18n/de.json, plus stop-country boarding words (Gleis/Bahnsteig, Kante/Steig). Pure.
export type GermanVariant = 'de-CH' | 'de-DE' | 'de-AT';
type Rules = [RegExp, string][];

/** ss -> ß stem rules after long vowels/diphthongs (short-vowel ss like Klasse/dass/Anschluss stay untouched). */
const SHARP_S: Rules = [
  [/(?<=[aA]u)sser/g, 'ßer'], [/(?<=[aA]u)ssen\b/g, 'ßen'], [/(?<=[äÄ]u)sser/g, 'ßer'], [/(?<=dra)ussen/g, 'ußen'],
  [/(?<=[mM])ässig/g, 'äßig'], [/(?<=[gG]em)äss\b/g, 'äß'], [/(?<=[mM])assnahme/g, 'aßnahme'], [/(?<=[mM])assstab/g, 'aßstab'],
  [/(?<=[sS]chl)iess/g, 'ieß'], [/(?<=[fF]l)iess/g, 'ieß'], [/(?<=[gG]en)iess/g, 'ieß'],
  [/(?<=[fF])uss(?!el)/g, 'uß'], [/(?<=[fF])üsse/g, 'üße'], [/(?<=[gG]r)össe/g, 'öße'], [/(?<=[gG]r)össt/g, 'ößt'], [/(?<=[gG]r)oss/g, 'oß'],
  [/(?<=[hH]e)iss/g, 'iß'], [/(?<=[wW]e)iss/g, 'iß'], [/(?<=[sS]tr)asse/g, 'aße'], [/(?<=[gG]r)üss/g, 'üß'],
  [/(?<=[gG]r)uss\b/g, 'uß'], [/(?<=[bB]l)oss\b/g, 'oß'], [/(?<=[sS]p)ass\b/g, 'aß'], [/(?<=[sS]t)oss/g, 'oß'],
];
const DE_WORDS: Rules = [
  [/\bBillett(?=automat|entwerter)/g, 'Fahrkarten'], [/\bBillettpräferenz/g, 'Ticketpräferenz'], [/\bBillettpreise/g, 'Ticketpreise'],
  [/\bBillettschätzung/g, 'Ticketschätzung'], [/\bBilletten\b/g, 'Tickets'], [/\bBillette\b/g, 'Tickets'], [/\bBillett\b/g, 'Ticket'],
  [/\bVelos\b/g, 'Fahrräder'], [/\bVelostation\b/g, 'Fahrradstation'], [/\bVelovermietung\b/g, 'Fahrradverleih'],
  [/\bVeloparkplatz\b/g, 'Fahrradstellplatz'], [/\bVeloluftpumpe\b/g, 'Fahrradluftpumpe'], [/\bVeloschlauch\b/g, 'Fahrradschlauch'],
  [/\bVelo(?!spot)\b/g, 'Fahrrad'], [/\bPerronkanten\b/g, 'Bahnsteigkanten'], [/\bPerron/g, 'Bahnsteig'], [/\bperron/g, 'bahnsteig'],
  [/\bTrottoir/g, 'Gehweg'], [/\bparkieren/g, 'parken'], [/\bCoiffeure\b/g, 'Friseure'], [/\bCoiffeur\b/g, 'Friseur'],
  [/\bGlace\b/g, 'Eis'], [/\bSpital\b/g, 'Krankenhaus'], [/\bPflästerung/g, 'Pflasterung'], [/\bzuoberst\b/g, 'ganz oben'],
  [/(?<=[rR]ollstuhl)gängig/g, 'gerecht'], [/\bHahnen\b/g, 'Wasserhähne'], [/\bBillett lösen\b/g, 'Ticket kaufen'], [/\blösen\b/g, 'kaufen'],
  // Bay ("Kante B" -> "Steig B"), leaving "Kante-Engine" and floor edges intact
  [/\bTram-Kante\b/g, 'Tram-Steig'], [/\bKante(?=[ \u00a0](?:[A-Z0-9{]|unbekannt))/g, 'Steig'], [/\bKanten(?= [A-Z0-9{])/g, 'Steige'],
  [/\boder Kante\b/g, 'oder Steig'], [/\bKante oder\b/g, 'Steig oder'], [/^Kante$/g, 'Steig'], [/^Kanten$/g, 'Steige'],
];
const AT_WORDS: Rules = [
  [/\bTrottoir/g, 'Gehsteig'], [/\bGlace\b/g, 'Eis'], [/\bSpital\b/g, 'Spital'], [/\bPflästerung/g, 'Pflasterung'],
  [/\bVelos\b/g, 'Fahrräder'], [/\bVelo(?!spot)\b/g, 'Rad'], [/\bPerron/g, 'Bahnsteig'], [/\bperron/g, 'bahnsteig'], ...DE_WORDS,
];
const FOR: Record<Exclude<GermanVariant, 'de-CH'>, Rules> = { 'de-DE': [...DE_WORDS, ...SHARP_S], 'de-AT': [...AT_WORDS, ...SHARP_S] };

/** Adapt Swiss German UI text to `variant` (product names like Halbtax/GA/Postauto stay unchanged). */
export const germanFor = (text: string, variant: GermanVariant): string =>
  variant === 'de-CH' ? text : FOR[variant].reduce((s, [re, to]) => s.replace(re, to), text);

/** Post-fixes for Google-translated German per variant. */
export const GOOGLE_FIXES: Record<GermanVariant, Rules> = {
  'de-CH': [[/ß/g, 'ss'], [/\bBucht\b/g, 'Kante'], [/\bBuchten\b/g, 'Kanten'], [/\bFahrkarte(n?)\b/g, 'Billett$1'], [/\bWanderung\b/g, 'Fussweg'], [/\bFahrrad\b/g, 'Velo'], [/\bFahrräder\b/g, 'Velos'], [/\bBahnsteig\b/g, 'Gleis']],
  'de-DE': [[/\bBucht\b/g, 'Steig'], [/\bBuchten\b/g, 'Steige'], [/\bWanderung\b/g, 'Fußweg'], [/\bBahnsteig\b/g, 'Gleis']],
  'de-AT': [[/\bBucht\b/g, 'Steig'], [/\bBuchten\b/g, 'Steige'], [/\bWanderung\b/g, 'Fußweg']],
};
const SWISS_STOP = { Platform: 'Gleis', 'Pl.': 'Gl.', Bay: 'Kante', Pier: 'Steg', 'Platform {1}': 'Gleis {1}', 'Bay {1}': 'Kante {1}' };
const STOP: Record<string, Record<string, string>> = {
  ch: SWISS_STOP, li: SWISS_STOP,
  de: { Platform: 'Gleis', 'Pl.': 'Gl.', Bay: 'Steig', Pier: 'Anleger', 'Platform {1}': 'Gleis {1}', 'Bay {1}': 'Steig {1}' },
  at: { Platform: 'Bahnsteig', 'Pl.': 'Bstg.', Bay: 'Steig', Pier: 'Steg', 'Platform {1}': 'Bahnsteig {1}', 'Bay {1}': 'Steig {1}' },
};
export const stopWord = (english: string, country: string | null | undefined): string | undefined =>
  (country && /^[a-z]{2}$/.test(country) && STOP[country]?.[english]) || undefined;

/** Replace masked boarding-point nouns ("Gleis {1}" -> "Bahnsteig {1}") to match the stop's country. */
export function stopWordsIn(t: string, reader: GermanVariant, country: string | null | undefined): string {
  const from = STOP[reader.slice(3).toLowerCase()], to = country && /^[a-z]{2}$/.test(country) ? STOP[country] : undefined;
  if (!from || !to || from === to) return t;
  for (const k of ['Platform {1}', 'Bay {1}']) {
    const a = from[k].split(' ')[0], b = to[k].split(' ')[0];
    if (a !== b) t = t.replace(new RegExp(`(?<![\\p{L}])${a}(?= \\{\\d+\\})`, 'gu'), b);
  }
  return t;
}
/** Map BCP-47 language tag to German variant (de-AT -> de-AT, de-CH/LI/bare de -> de-CH, other de-* -> de-DE, else null). */
export function germanOfTag(tag: string | null | undefined): GermanVariant | null {
  const m = /^de(?:-([a-z]{2}))?\b/i.exec(String(tag || ''));
  if (!m) return null;
  const r = (m[1] || '').toUpperCase();
  return r === 'AT' ? 'de-AT' : r && r !== 'CH' && r !== 'LI' ? 'de-DE' : 'de-CH';
}
