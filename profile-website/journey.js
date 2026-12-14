// The pages below the opening: text and pictures settle in as they are reached. Without this script, or
// without IntersectionObserver, everything is simply there.
if ('IntersectionObserver' in window) {
  const io = new IntersectionObserver((entries) => {
    for (const e of entries) if (e.isIntersecting) { e.target.classList.add('in'); io.unobserve(e.target); }
  }, { threshold: 0.12, rootMargin: '0px 0px -6% 0px' });
  for (const el of document.querySelectorAll('.reveal')) io.observe(el);
  document.documentElement.classList.add('reveal-on');
}
