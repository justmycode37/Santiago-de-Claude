const film = document.getElementById('film') as HTMLVideoElement;

async function restartFilm() {
  film.src = film.dataset.film!;
  film.load();
  film.currentTime = 0;
  film.muted = false;
  try {
    await film.play();
  } catch (e) {
    if ((e as Error).name !== 'NotAllowedError') return;
    film.muted = true;
    await film.play().catch(() => {});
  }
}

function togglePlayback() {
  if (!film.muted && !film.paused && !film.ended) return film.pause();
  film.muted = false;
  if (film.ended) film.currentTime = 0;
  film.play().catch(() => {});
  if (!document.fullscreenElement) document.documentElement.requestFullscreen?.().catch(() => {});
}

void restartFilm();
addEventListener('pageshow', (e) => {
  if (e.persisted) void restartFilm();
});
document.addEventListener('keydown', (e) => {
  if (e.code !== 'Space' && e.key !== ' ') return;
  e.preventDefault();
  if (!e.repeat) togglePlayback();
});
film.addEventListener('click', togglePlayback);
