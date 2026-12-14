// The pages below the opening: sand pictures of the projects, and text that settles in as it is reached.
import { sandPicture } from './sand.js?v=24';
import { PICTURES } from './pictures.js?v=24';

document.documentElement.classList.add('reveal-on');

for (const canvas of document.querySelectorAll('canvas[data-sand]')) {
  const draw = PICTURES[canvas.dataset.sand];
  if (!draw || !sandPicture(canvas, draw, { grains: Number(canvas.dataset.grains) || 22000 })) canvas.closest('.pic')?.classList.add('no-sand');
}

const io = new IntersectionObserver((entries) => {
  for (const e of entries) if (e.isIntersecting) { e.target.classList.add('in'); io.unobserve(e.target); }
}, { threshold: 0.2, rootMargin: '0px 0px -6% 0px' });
for (const el of document.querySelectorAll('.reveal')) io.observe(el);
