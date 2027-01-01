/** What lies over the map's left edge and foot, in px: a sheet beside it (`sheet`), without one (`side`), and what always stands at its foot. The new look sets its own (src/shell/frame.ts). */
export const mapSpace = { sheet: 444, side: 48, foot: 0 };
/** What the old look's bar takes of the map's foot, px. */
export const mapBarSpace = () =>
  document.body.classList.contains('map-bar')
    ? parseFloat(getComputedStyle(document.body).getPropertyValue('--bar-space')) || 0
    : 0;
