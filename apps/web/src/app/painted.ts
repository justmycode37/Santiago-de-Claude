/** After the next frame is on the screen (at once in a hidden page, which draws none). */
export const painted = () =>
  new Promise<void>((done) => {
    if (document.hidden || typeof requestAnimationFrame !== 'function') return done();
    const late = setTimeout(done, 250);
    requestAnimationFrame(() => setTimeout(() => (clearTimeout(late), done()), 0));
  });
