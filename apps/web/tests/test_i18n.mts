import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { beforeEach, describe, it } from 'node:test';
import { fileURLToPath } from 'node:url';
import {
  detectLocale,
  getLocale,
  loadLocale,
  onLocaleChange,
  resetI18nForTest,
  setCatalog,
  setLocaleSync,
  t,
} from '../src/i18n.ts';

const TESTS_DIR = path.dirname(fileURLToPath(import.meta.url));
const WEB_DIR = path.dirname(TESTS_DIR);
const REPO_ROOT = path.dirname(path.dirname(WEB_DIR));

function loadSharedDict(lang: 'de' | 'fr' | 'it'): Record<string, string> {
  return JSON.parse(fs.readFileSync(path.join(REPO_ROOT, 'shared/i18n', `${lang}.json`), 'utf8')) as Record<
    string,
    string
  >;
}

function collectSourceFiles(dir: string): string[] {
  const out: string[] = [];
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      if (entry.name === 'gen') continue;
      out.push(...collectSourceFiles(full));
    } else if (entry.name.endsWith('.ts') && entry.name !== 'line-color-data.ts') {
      out.push(full);
    }
  }
  return out;
}

describe('i18n translation and locale detection', () => {
  beforeEach(() => {
    resetI18nForTest();
  });

  it('defaults to English and substitutes numeric and alphabetic placeholders', () => {
    assert.equal(getLocale(), 'en');
    assert.equal(t('Journeys'), 'Journeys');
    assert.equal(t('Platform {1}', '7 A-D'), 'Platform 7 A-D');
    assert.equal(
      t('Now leaves {1} at {2} instead of {3}', 'Olten', '14:07', '14:05'),
      'Now leaves Olten at 14:07 instead of 14:05',
    );
    assert.equal(t('{a} is on time again, leaves at {b}.', 'IC8', '15:02'), 'IC8 is on time again, leaves at 15:02.');
    assert.equal(t('Keep {2} untouched', 'only-one'), 'Keep {2} untouched');
  });

  it('detects Swiss browser locales and falls back to English', () => {
    assert.equal(detectLocale(['de-CH', 'en-US']), 'de');
    assert.equal(detectLocale(['fr-CH']), 'fr');
    assert.equal(detectLocale(['it-IT']), 'it');
    assert.equal(detectLocale(['rm-CH', 'ja-JP']), 'en');
    assert.equal(detectLocale([]), 'en');
  });

  it('loads real shared/i18n catalogs for de, fr, and it and notifies listeners', async () => {
    const seen: string[] = [];
    const unsub = onLocaleChange((loc) => seen.push(loc));

    const fetcher = async (url: string) => {
      const lang = path.basename(url, '.json') as 'de' | 'fr' | 'it';
      return { ok: true, json: async () => loadSharedDict(lang) };
    };

    await loadLocale('de', fetcher);
    assert.equal(getLocale(), 'de');
    assert.equal(t('Earlier'), 'Früher');
    assert.equal(t('Platform {1}', '4'), 'Gleis 4');

    await loadLocale('fr', fetcher);
    assert.equal(t('Earlier'), 'Plus tôt');

    await loadLocale('it', fetcher);
    assert.equal(t('Earlier'), 'Prima');

    await loadLocale('en', fetcher);
    assert.equal(t('Earlier'), 'Earlier');

    assert.deepEqual(seen, ['de', 'fr', 'it', 'en']);
    unsub();
  });

  it('keeps English fallback gracefully when catalog fetch fails offline', async () => {
    await loadLocale('de', async () => {
      throw new Error('offline');
    });
    assert.equal(getLocale(), 'de');
    assert.equal(t('Journeys'), 'Journeys');

    setCatalog('de', { Journeys: 'Verbindungen' });
    setLocaleSync('de');
    assert.equal(t('Journeys'), 'Verbindungen');
  });

  it('verifies every static t() UI key in apps/web/src/ exists in de, fr, and it catalogs', () => {
    const dicts = {
      de: loadSharedDict('de'),
      fr: loadSharedDict('fr'),
      it: loadSharedDict('it'),
    };
    const keys = new Set<string>();
    const files = collectSourceFiles(path.join(WEB_DIR, 'src'));

    for (const file of files) {
      const content = fs.readFileSync(file, 'utf8');
      for (const match of content.matchAll(/\bt\(\s*'([^'\\]+)'/g)) {
        keys.add(match[1]);
      }
      for (const match of content.matchAll(/\bt\(\s*"([^"\\]+)"/g)) {
        keys.add(match[1]);
      }
    }

    assert.ok(keys.size >= 40, `expected at least 40 UI keys, found ${keys.size}`);

    const missing: string[] = [];
    for (const key of [...keys].sort()) {
      for (const [lang, dict] of Object.entries(dicts)) {
        if (!(key in dict)) missing.push(`${lang}: "${key}"`);
      }
    }
    assert.deepEqual(missing, [], `Missing translations in shared/i18n:\n${missing.join('\n')}`);
  });
});
