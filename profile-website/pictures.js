// The shapes behind the sand pictures of our projects: each is painted on a unit square, bright where the
// sand should be dense. Warm white, with the sun and tangerine of the rocket's flame for the accents.
const ink = (a) => `rgba(255, 242, 219, ${a})`;
const SUN = '#ffd44a', TANG = '#ff7340';

/** Aha!: a play button, for lessons you watch, with the spark of the moment it clicks. */
function aha(c) {
  const cx = 0.48, cy = 0.54, r = 0.31;
  let g = c.createRadialGradient(cx - 0.1, cy - 0.12, 0.02, cx, cy, r);
  g.addColorStop(0, ink(0.2)); g.addColorStop(1, ink(0.03));
  c.fillStyle = g;
  c.beginPath(); c.arc(cx, cy, r, 0, Math.PI * 2); c.fill();
  g = c.createLinearGradient(cx - r, cy - r, cx + r, cy + r);
  g.addColorStop(0, ink(1)); g.addColorStop(1, ink(0.22));
  c.strokeStyle = g; c.lineWidth = 0.034;
  c.beginPath(); c.arc(cx, cy, r, 0, Math.PI * 2); c.stroke();
  g = c.createLinearGradient(cx - 0.1, cy - 0.15, cx + 0.18, cy + 0.1);
  g.addColorStop(0, '#fff2db'); g.addColorStop(0.55, SUN); g.addColorStop(1, TANG);
  c.fillStyle = g; c.strokeStyle = g; c.lineJoin = 'round'; c.lineWidth = 0.035;
  c.beginPath(); c.moveTo(cx - 0.085, cy - 0.135); c.lineTo(cx - 0.085, cy + 0.135); c.lineTo(cx + 0.15, cy); c.closePath();
  c.fill(); c.stroke();
  // The spark: a four-pointed star and a few grains thrown off it.
  const sx = 0.82, sy = 0.2;
  c.fillStyle = ink(1);
  c.beginPath();
  for (let i = 0; i < 8; i++) {
    const a = (i / 8) * Math.PI * 2 - Math.PI / 2, rr = i % 2 ? 0.022 : 0.105;
    c.lineTo(sx + Math.cos(a) * rr, sy + Math.sin(a) * rr);
  }
  c.closePath(); c.fill();
  for (const [x, y, s] of [[0.93, 0.36, 0.014], [0.68, 0.1, 0.012], [0.94, 0.1, 0.009]]) { c.beginPath(); c.arc(x, y, s, 0, Math.PI * 2); c.fill(); }
}

/** Santiago: a pin at the end of a route with its stops. */
function santiago(c) {
  const px = 0.6, py = 0.36, r = 0.185, tip = 0.72;
  // The route, in from the left, stop by stop.
  c.strokeStyle = ink(0.75); c.lineWidth = 0.013; c.lineCap = 'round';
  c.setLineDash([0.03, 0.03]);
  c.beginPath(); c.moveTo(0.1, 0.9); c.bezierCurveTo(0.34, 0.92, 0.2, 0.62, 0.4, 0.66); c.bezierCurveTo(0.52, 0.685, 0.5, 0.74, px, tip + 0.01); c.stroke();
  c.setLineDash([]);
  for (const [x, y] of [[0.1, 0.9], [0.283, 0.752]]) {
    c.fillStyle = '#000'; c.beginPath(); c.arc(x, y, 0.03, 0, Math.PI * 2); c.fill();
    c.strokeStyle = ink(0.9); c.lineWidth = 0.014; c.beginPath(); c.arc(x, y, 0.024, 0, Math.PI * 2); c.stroke();
  }
  // Where the pin stands.
  c.strokeStyle = ink(0.4); c.lineWidth = 0.01;
  c.beginPath(); c.ellipse(px, tip + 0.012, 0.12, 0.032, 0, 0, Math.PI * 2); c.stroke();
  c.strokeStyle = ink(0.18);
  c.beginPath(); c.ellipse(px, tip + 0.012, 0.2, 0.054, 0, 0, Math.PI * 2); c.stroke();
  // The pin: a drop, lit from the upper left.
  const g = c.createRadialGradient(px - 0.07, py - 0.08, 0.01, px, py + 0.05, 0.36);
  g.addColorStop(0, ink(1)); g.addColorStop(0.5, ink(0.55)); g.addColorStop(1, ink(0.14));
  c.fillStyle = g;
  c.beginPath();
  c.arc(px, py, r, Math.PI * 0.82, Math.PI * 0.18, false);
  c.quadraticCurveTo(px + 0.09, py + 0.2, px, tip);
  c.quadraticCurveTo(px - 0.09, py + 0.2, px + Math.cos(Math.PI * 0.82) * r, py + Math.sin(Math.PI * 0.82) * r);
  c.closePath(); c.fill();
  c.fillStyle = '#000'; c.beginPath(); c.arc(px, py, 0.078, 0, Math.PI * 2); c.fill();
  const d = c.createRadialGradient(px, py, 0, px, py, 0.045);
  d.addColorStop(0, SUN); d.addColorStop(1, TANG);
  c.fillStyle = d; c.beginPath(); c.arc(px, py, 0.04, 0, Math.PI * 2); c.fill();
}

/** Cassie: the orb she speaks from, her voice across it and its sound either side. */
function cassie(c) {
  const cx = 0.5, cy = 0.5, r = 0.29;
  const g = c.createRadialGradient(cx - 0.11, cy - 0.13, 0.01, cx, cy, r);
  g.addColorStop(0, ink(0.85)); g.addColorStop(0.45, ink(0.3)); g.addColorStop(1, ink(0.06));
  c.fillStyle = g; c.beginPath(); c.arc(cx, cy, r, 0, Math.PI * 2); c.fill();
  c.strokeStyle = ink(0.5); c.lineWidth = 0.012; c.beginPath(); c.arc(cx, cy, r, 0, Math.PI * 2); c.stroke();
  // Her voice: bars across the middle.
  const hs = [0.05, 0.1, 0.19, 0.3, 0.4, 0.27, 0.34, 0.17, 0.09, 0.045], n = hs.length, span = 0.4;
  const b = c.createLinearGradient(0, cy - 0.2, 0, cy + 0.2);
  b.addColorStop(0, SUN); b.addColorStop(1, TANG);
  c.strokeStyle = b; c.lineWidth = 0.024; c.lineCap = 'round';
  hs.forEach((hh, i) => {
    const x = cx - span / 2 + (span * i) / (n - 1);
    c.beginPath(); c.moveTo(x, cy - hh / 2); c.lineTo(x, cy + hh / 2); c.stroke();
  });
  // Sound, going out.
  c.lineWidth = 0.014;
  [[0.37, 0.55, 0.5], [0.45, 0.3, 0.42]].forEach(([rr, al, sw]) => {
    c.strokeStyle = ink(al);
    c.beginPath(); c.arc(cx, cy, rr, -sw, sw); c.stroke();
    c.beginPath(); c.arc(cx, cy, rr, Math.PI - sw, Math.PI + sw); c.stroke();
  });
}

export const PICTURES = { aha, santiago, cassie };
