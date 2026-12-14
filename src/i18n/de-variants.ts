// ---- German for Germany and for Austria, as variants of the app's Swiss German (src/i18n/de.json): a small table of
//      the differences applied over the Swiss text, not three copies of the file. Settings › Language offers
//      "Deutsch (Schweiz)", "Deutsch (Deutschland)", "Deutsch (Österreich)" (src/translate.ts). And the words of a
//      stop follow the country the stop is in, whatever the reader's German: a Swiss reader in Munich boards at
//      "Gleis 5", in Vienna at "Bahnsteig 5" (ÖBB's word: its shop writes "Innsbruck Hbf, Bahnsteig 4"); a bus
//      leaves from "Kante B" in Switzerland, "Steig B" in Germany and Austria. Pure (the tests import it). ----

/** The app's German: Swiss (the file as written), German, Austrian. */
export type GermanVariant = 'de-CH' | 'de-DE' | 'de-AT';
type Rules = [RegExp, string][];

/**
 * ss → ß where standard German writes ß (after a long vowel or a diphthong), by a list of stems; every other ss stays
 * ("Klasse", "geschlossen", "dass", "Anschluss", "lassen", "Adresse"). The list covers every such word of de.json
 * (tools/test_de_variants.mts checks that no other ss-word of it would change) and the common ones Google may bring.
 */
const SHARP_S: Rules = [
  [/(?<=[aA]u)sser/g, 'ßer'], [/(?<=[aA]u)ssen\b/g, 'ßen'], [/(?<=[äÄ]u)sser/g, 'ßer'], [/(?<=dra)ussen/g, 'ußen'],
  [/(?<=[mM])ässig/g, 'äßig'], [/(?<=[gG]em)äss\b/g, 'äß'], [/(?<=[mM])assnahme/g, 'aßnahme'], [/(?<=[mM])assstab/g, 'aßstab'],
  [/(?<=[sS]chl)iess/g, 'ieß'], [/(?<=[fF]l)iess/g, 'ieß'], [/(?<=[gG]en)iess/g, 'ieß'],
  [/(?<=[fF])uss(?!el)/g, 'uß'], [/(?<=[fF])üsse/g, 'üße'],
  [/(?<=[gG]r)össe/g, 'öße'], [/(?<=[gG]r)össt/g, 'ößt'], [/(?<=[gG]r)oss/g, 'oß'],
  [/(?<=[hH]e)iss/g, 'iß'], [/(?<=[wW]e)iss/g, 'iß'], [/(?<=[sS]tr)asse/g, 'aße'], [/(?<=[gG]r)üss/g, 'üß'],
  [/(?<=[gG]r)uss\b/g, 'uß'], [/(?<=[bB]l)oss\b/g, 'oß'], [/(?<=[sS]p)ass\b/g, 'aß'], [/(?<=[sS]t)oss/g, 'oß'],
];

/** Swiss words → the words of Germany (a German reader's own text: settings, notes, sentences without a stop). */
const DE_WORDS: Rules = [
  [/\bBillett(?=automat|entwerter)/g, 'Fahrkarten'], [/\bBillettpräferenz/g, 'Ticketpräferenz'], [/\bBillettpreise/g, 'Ticketpreise'],
  [/\bBillettschätzung/g, 'Ticketschätzung'], [/\bBilletten\b/g, 'Tickets'], [/\bBillette\b/g, 'Tickets'], [/\bBillett\b/g, 'Ticket'],
  [/\bVelos\b/g, 'Fahrräder'], [/\bVelostation\b/g, 'Fahrradstation'], [/\bVelovermietung\b/g, 'Fahrradverleih'],
  [/\bVeloparkplatz\b/g, 'Fahrradstellplatz'], [/\bVeloluftpumpe\b/g, 'Fahrradluftpumpe'], [/\bVeloschlauch\b/g, 'Fahrradschlauch'],
  [/\bVelo(?!spot)\b/g, 'Fahrrad'],
  [/\bPerronkanten\b/g, 'Bahnsteigkanten'], [/\bPerron/g, 'Bahnsteig'], [/\bperron/g, 'bahnsteig'],
  [/\bTrottoir/g, 'Gehweg'], [/\bparkieren/g, 'parken'], [/\bCoiffeure\b/g, 'Friseure'], [/\bCoiffeur\b/g, 'Friseur'],
  [/\bGlace\b/g, 'Eis'], [/\bSpital\b/g, 'Krankenhaus'], [/\bPflästerung/g, 'Pflasterung'],
  [/\bzuoberst\b/g, 'ganz oben'], [/(?<=[rR]ollstuhl)gängig/g, 'gerecht'], [/\bHahnen\b/g, 'Wasserhähne'],
  [/\bBillett lösen\b/g, 'Ticket kaufen'], [/\blösen\b/g, 'kaufen'],
  // a bus's or tram's bay: "Kante B" in Switzerland, "Steig B" here (not the Kante engine, nor the edges of a floor)
  [/\bTram-Kante\b/g, 'Tram-Steig'], [/\bKante(?=[  ](?:[A-Z0-9{]|unbekannt))/g, 'Steig'], [/\bKanten(?= [A-Z0-9{])/g, 'Steige'],
  [/\boder Kante\b/g, 'oder Steig'], [/\bKante oder\b/g, 'Steig oder'], [/^Kante$/g, 'Steig'], [/^Kanten$/g, 'Steige'],
];
/** …and of Austria: as Germany's, with Austria's own where they differ. */
const AT_WORDS: Rules = [
  [/\bTrottoir/g, 'Gehsteig'], [/\bGlace\b/g, 'Eis'], [/\bSpital\b/g, 'Spital'], [/\bPflästerung/g, 'Pflasterung'],
  [/\bVelos\b/g, 'Fahrräder'], [/\bVelo(?!spot)\b/g, 'Rad'],
  [/\bPerron/g, 'Bahnsteig'], [/\bperron/g, 'bahnsteig'],
  ...DE_WORDS,
];
const FOR: Record<Exclude<GermanVariant, 'de-CH'>, Rules> = { 'de-DE': [...DE_WORDS, ...SHARP_S], 'de-AT': [...AT_WORDS, ...SHARP_S] };

/** A text of the app's Swiss German as `variant` writes it (Halbtax, GA, Postauto stay: products' names). */
export function germanFor(text: string, variant: GermanVariant): string {
  if (variant === 'de-CH') return text;
  let s = text;
  for (const [re, to] of FOR[variant]) s = s.replace(re, to);
  return s;
}

/** Google's German made the reader's: Swiss words and no ß for Switzerland (as before), standard spelling elsewhere. */
export const GOOGLE_FIXES: Record<GermanVariant, Rules> = {
  'de-CH': [[/ß/g, 'ss'], [/\bBucht\b/g, 'Kante'], [/\bBuchten\b/g, 'Kanten'], [/\bFahrkarte(n?)\b/g, 'Billett$1'],
    [/\bWanderung\b/g, 'Fussweg'], [/\bFahrrad\b/g, 'Velo'], [/\bFahrräder\b/g, 'Velos'], [/\bBahnsteig\b/g, 'Gleis']],
  'de-DE': [[/\bBucht\b/g, 'Steig'], [/\bBuchten\b/g, 'Steige'], [/\bWanderung\b/g, 'Fußweg'], [/\bBahnsteig\b/g, 'Gleis']],
  'de-AT': [[/\bBucht\b/g, 'Steig'], [/\bBuchten\b/g, 'Steige'], [/\bWanderung\b/g, 'Fußweg']],
};

/** The words of a stop (the masked English as translate.ts asks: "Platform {1}"), by the stop's country as
 *  src/station-id.ts's countryOf() gives it (lowercase). */
const SWISS_STOP = { Platform: 'Gleis', 'Pl.': 'Gl.', Bay: 'Kante', Pier: 'Steg', 'Platform {1}': 'Gleis {1}', 'Bay {1}': 'Kante {1}' };
const STOP: Record<string, Record<string, string>> = {
  ch: SWISS_STOP,
  li: SWISS_STOP,
  de: { Platform: 'Gleis', 'Pl.': 'Gl.', Bay: 'Steig', Pier: 'Anleger', 'Platform {1}': 'Gleis {1}', 'Bay {1}': 'Steig {1}' },
  at: { Platform: 'Bahnsteig', 'Pl.': 'Bstg.', Bay: 'Steig', Pier: 'Steg', 'Platform {1}': 'Bahnsteig {1}', 'Bay {1}': 'Steig {1}' },
};
/** How a stop's word reads in German when the stop is in `country` (the English, numbers masked); undefined when
 *  it is not one of a stop's words or the country is not one of these. */
export const stopWord = (english: string, country: string | null | undefined): string | undefined =>
  (country && /^[a-z]{2}$/.test(country) && STOP[country]?.[english]) || undefined;
/** A translated text that names a stop's boarding point by its number ("… fährt ab Gleis {1}."), numbers still masked:
 *  the word before the number as the stop's country says it, where the reader's German says it otherwise (a reader
 *  in Germany, a stop in Austria: "Gleis {1}" → "Bahnsteig {1}"). */
export function stopWordsIn(t: string, reader: GermanVariant, country: string | null | undefined): string {
  const from = STOP[reader.slice(3).toLowerCase()], to = country && /^[a-z]{2}$/.test(country) ? STOP[country] : undefined;
  if (!from || !to || from === to) return t;
  for (const k of ['Platform {1}', 'Bay {1}']) {
    const a = from[k].split(' ')[0], b = to[k].split(' ')[0];
    if (a !== b) t = t.replace(new RegExp(`(?<![\\p{L}])${a}(?= \\{\\d+\\})`, 'gu'), b);
  }
  return t;
}

/** The variant for a browser language ("de-DE", "de-AT", "de-CH", "de"): Austria's, Germany's (and the other German
 *  speaking regions'), else Switzerland's (the app's own, and bare "de"). null: not German. */
export function germanOfTag(tag: string | null | undefined): GermanVariant | null {
  const m = /^de(?:-([a-z]{2}))?\b/i.exec(String(tag || ''));
  if (!m) return null;
  const region = (m[1] || '').toUpperCase();
  return region === 'AT' ? 'de-AT' : region && region !== 'CH' && region !== 'LI' ? 'de-DE' : 'de-CH';
}
