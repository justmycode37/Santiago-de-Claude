// The pages below the opening: each project's picture is drawn in sand, like the bulb and the rocket, and
// things settle in as they are reached. Without this script, or without WebGL, the pictures are plain images.
import { sandPicture } from './sand.js?v=30';

const canObserve = 'IntersectionObserver' in window && 'ResizeObserver' in window;

const rgb = (hex) => [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16));

/** Cassie's own orb (the code that runs in the product), painted for the sand to show. */
async function orb(fig, ink) {
  const { OrbField, ORB_BUILD_SECONDS } = await import('./vendor/cassie-orb.js?v=30');
  const [cx, cy, r] = fig.dataset.orb.split(',').map(Number), half = r * 1.62, field = new OrbField({ color: ink, accent: ink });
  return {
    box: [cx, cy, half],
    draw(ctx, size, seconds, still) {
      const body = size / 2 / 1.62;
      if (still) return field.draw(ctx, size / 2, size / 2, body, 7.4);
      // She speaks for a while, then listens: the orb is lively, then calm.
      const talk = Math.max(0, Math.sin(seconds * 0.55 - 1.2)), energy = 0.5 * talk * talk * (0.75 + 0.25 * Math.sin(seconds * 7.3) * Math.sin(seconds * 3.1));
      field.draw(ctx, size / 2, size / 2, body, 7.4 + seconds, seconds >= ORB_BUILD_SECONDS ? Infinity : seconds, energy);
    },
  };
}

// A picture is turned to sand when it is about to scroll into view, not while the opening is starting.
// `data-src` names another image to read the grains from than the one shown without the script.
function mount(fig) {
  const shown = fig.querySelector('img'), canvas = fig.querySelector('canvas');
  const img = fig.dataset.src ? Object.assign(new Image(), { src: fig.dataset.src }) : shown;
  const go = async () => {
    try {
      const ink = fig.dataset.ink;
      const live = fig.dataset.orb ? await orb(fig, ink) : null;
      // The plain image shows whenever the sand cannot (no WebGL, or a context the browser took away).
      const onShow = (on) => fig.classList.toggle('sand', on);
      if (sandPicture(canvas, img, { key: fig.dataset.key, ink: ink ? rgb(ink) : undefined, live, onShow })) onShow(true);
    } catch (err) {
      console.warn('sand picture failed', err);
    }
  };
  if (img.complete && img.naturalWidth) go();
  else img.addEventListener('load', go, { once: true });
}

if (canObserve) {
  const near = new IntersectionObserver((entries) => {
    for (const e of entries) if (e.isIntersecting) { near.unobserve(e.target); mount(e.target); }
  }, { rootMargin: '50% 0px' });
  for (const fig of document.querySelectorAll('.pic')) near.observe(fig);

  const io = new IntersectionObserver((entries) => {
    for (const e of entries) if (e.isIntersecting) { e.target.classList.add('in'); io.unobserve(e.target); }
  }, { threshold: 0.12, rootMargin: '0px 0px -6% 0px' });
  for (const el of document.querySelectorAll('.reveal')) io.observe(el);
  document.documentElement.classList.add('reveal-on');
}
