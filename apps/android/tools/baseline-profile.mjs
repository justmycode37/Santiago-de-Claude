// Keep measured app code from profgen dumps made with an unminified release.
// Gradle merges library profiles and R8 maps these signatures to the shipping DEX.
import { readFileSync, writeFileSync } from 'node:fs';

const inputs = process.argv.slice(2);
const write = inputs[0] === '--write';
if (write) inputs.shift();
if (!inputs.length) throw Error('Pass one or more profgen dumpProfile text files');

// A single tap can be post-startup without ever becoming hot. Keep the measured
// path from hit testing through the first card layout, with ART's actual flags.
const placeTap = new Set(
  [
    'map/MapSurface;->selectFeature',
    'map/MapSurface;->positionPopup',
    'map/PinPlacement;->hit',
    'map/PlaceMarkers;->hit',
    'map/PlaceMarkers;->select',
    'map/SearchPinsView;->hit',
    'map/SearchPinsView;->select',
    'community/PlaceStore;->cachedPlaceAt',
    'community/PlaceStore;->find',
    'community/PinCardKt;->pinCardNow',
    'community/PinCardKt;->pinCardOf',
    'community/PinCardKt;->placeCardFor',
  ].map((method) => 'Lapp/omniroute/santiago/' + method),
);

const rules = new Map();
for (const file of inputs) {
  for (const line of readFileSync(file, 'utf8').split(/\r?\n/)) {
    // Map, network and protobuf code runs hot here, but library profiles skip most of it.
    const match =
      /^([HSP]*)((?:Lapp\/omniroute\/santiago\/|Lorg\/maplibre\/|Lkante\/|Lsantiago\/|Lokhttp3\/|Lokio\/|Lcom\/google\/protobuf\/)[^;]+;)(?:->([^()]+)(\(.*\).+))?$/.exec(
        line,
      );
    if (!match) continue;
    const [, flags, owner, name, signature] = match;
    // Generated lambda numbers can shift after any edit. Never turn them into wildcards.
    if (/\$\$|\$\d|\$lambda|\$inlined|\$sam\$|\$default|\$annotations|\$r8\$|access\$/.test(line)) continue;
    // Preserve class preloading, hot loops, screen entry points, and substantive startup
    // methods, constructors included. Avoid compiling every incidental getter and setter called while browsing.
    if (
      name &&
      !flags.includes('H') &&
      !signature.includes('Landroidx/compose/runtime/Composer;') &&
      !placeTap.has(owner + '->' + name)
    ) {
      if (
        !flags.includes('S') ||
        /^(?:get[A-Z]|set[A-Z]|is[A-Z]|has[A-Z]|component\d|copy$|equals$|hashCode$|toString$)/.test(name)
      )
        continue;
    }
    const key = name ? owner + '->' + name + signature : owner;
    const seen = (rules.get(key) || '') + flags;
    rules.set(key, [...'HSP'].filter((f) => seen.includes(f)).join(''));
  }
}
if (![...rules.keys()].some((key) => key.startsWith('Lapp/omniroute/santiago/MainActivity;'))) {
  throw Error('No Santiago launch in these profiles. Use the unminified capture APK.');
}
const text = [...rules.keys()]
  .sort()
  .map((key) => rules.get(key) + key + '\n')
  .join('');
if (write) {
  writeFileSync(new URL('../app/src/main/baseline-prof.txt', import.meta.url), text);
  console.log(`Wrote ${rules.size} rules from ${inputs.length} profiles`);
} else {
  process.stdout.write(text);
}
