// The map as it was last seen where the app opens, on the screen until the map itself is drawn (src/app/map-picture.ts keeps it)
import { FALLBACK, FALLBACK_ZOOM, SAVED_ZOOM, cleanLocation } from '../map-style.ts';
import { LAST_LOCATION, MAP_PICTURE } from '../storage-names.ts';
import { askedFor } from '../extensions/start-time.ts';
import { pictureShift, readPicture } from '../map-picture-format.ts';

// (a reload with only the home sheet open starts where any start does)
const state = history.state as { layers?: { layers?: { k?: string }[] } } | null,
  elsewhere = state?.layers?.layers?.some((l) => l.k !== 'home') ? state : null;
try {
  const html = document.documentElement,
    pic = readPicture(localStorage.getItem(MAP_PICTURE));
  const saved = cleanLocation(JSON.parse(localStorage.getItem(LAST_LOCATION) || 'null')),
    view = localStorage.getItem('mapView') === 'satellite' ? 'satellite' : 'map';
  // (by a media query: asking for the window's size lays the page out, half read, before anything is painted. The height may differ by the browser's bars)
  const near = (side: string, px: number, by: number) =>
    matchMedia(`(min-${side}: ${px - by}px) and (max-${side}: ${px + by}px)`).matches;
  const fits =
    pic &&
    !html.dataset.startFailure &&
    !html.dataset.onboarding &&
    !askedFor(location.hash, location.search, elsewhere) &&
    pic.theme === html.dataset.theme &&
    pic.view === view &&
    near('width', pic.w, 1) &&
    near('height', pic.h, 120) &&
    pic.zoom === (saved ? SAVED_ZOOM : FALLBACK_ZOOM);
  const shift = fits ? pictureShift(pic, saved || FALLBACK) : null;
  if (pic && shift) {
    const img = Object.assign(new Image(), { id: 'mapPicture', alt: '', decoding: 'sync', src: pic.image });
    img.setAttribute('aria-hidden', 'true');
    img.setAttribute('elementtiming', 'map-picture');
    Object.assign(img.style, {
      width: `${pic.w}px`,
      height: `${pic.h}px`,
      transform: `translate(${shift[0]}px,${shift[1]}px)`,
    });
    document.getElementById('map')!.after(img);
  }
} catch {}
