// The stylesheet of the picker and of the list of stations: it comes with them, not with the page.
declare const __LEVELS_CSS__: string | undefined;
let asked: Promise<void> | null = null;
export const styled = (): Promise<void> =>
  (asked ??= new Promise((done) => {
    if (typeof __LEVELS_CSS__ !== 'string') return done();
    const link = Object.assign(document.createElement('link'), { rel: 'stylesheet', href: __LEVELS_CSS__ });
    // (without it everything is there still, only plainer; the next one asks again)
    link.onload = () => done();
    link.onerror = () => (link.remove(), (asked = null), done());
    document.head.append(link);
  }));
