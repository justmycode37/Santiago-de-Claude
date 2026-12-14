// The pages below the opening: each project's picture is drawn in sand, like the bulb and the rocket, and
// things settle in as they are reached. Without this script, or without WebGL, the pictures are plain images.
import { sandPicture } from './sand.js?v=28';

const canObserve = 'IntersectionObserver' in window && 'ResizeObserver' in window;

// A picture is turned to sand when it is about to scroll into view, not while the opening is starting.
function mount(fig) {
  const img = fig.querySelector('img'), canvas = fig.querySelector('canvas');
  const go = () => {
    try {
      const made = sandPicture(canvas, img, {
        key: fig.dataset.key,
        grains: Number(fig.dataset.grains) || 22000,
        pulse: fig.dataset.pulse ? fig.dataset.pulse.split(',').map(Number) : null,
      });
      if (made) fig.classList.add('sand');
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
  for (const fig of document.querySelectorAll('.pic:not(.photo)')) near.observe(fig);

  const io = new IntersectionObserver((entries) => {
    for (const e of entries) if (e.isIntersecting) { e.target.classList.add('in'); io.unobserve(e.target); }
  }, { threshold: 0.12, rootMargin: '0px 0px -6% 0px' });
  for (const el of document.querySelectorAll('.reveal')) io.observe(el);
  document.documentElement.classList.add('reveal-on');
}
