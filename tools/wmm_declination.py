"""NOAA's World Magnetic Model 2025 (its coefficients: WMM2025.COF, from ncei.noaa.gov) evaluated here, checked against
NOAA's test values, and fitted for src/compass.ts's declination() over 45-56N, 5-17.5E, 2026-2030.

  uv run --no-project --python 3.11 python -I tools/wmm_declination.py <WMM2025.COF> <WMM2025_TestValues.txt>"""
import math, sys

A, F = 6378.137, 1 / 298.257223563
B = A * (1 - F)
RE = 6371.2
N = 12


def read_cof(path):
    g = [[0.0] * (N + 1) for _ in range(N + 1)]
    h = [[0.0] * (N + 1) for _ in range(N + 1)]
    gd = [[0.0] * (N + 1) for _ in range(N + 1)]
    hd = [[0.0] * (N + 1) for _ in range(N + 1)]
    with open(path) as f:
        lines = f.read().splitlines()
    epoch = float(lines[0].split()[0])
    for ln in lines[1:]:
        p = ln.split()
        if len(p) < 6 or p[0].startswith('9999'):
            continue
        n, m = int(p[0]), int(p[1])
        g[n][m], h[n][m], gd[n][m], hd[n][m] = map(float, p[2:6])
    return epoch, g, h, gd, hd


EPOCH, G, H, GD, HD = read_cof(sys.argv[1])


def field(year, alt_km, lat, lon):
    """Geodetic north, east, down (nT)."""
    phi, lam = math.radians(lat), math.radians(lon)
    e2 = F * (2 - F)
    rc = A / math.sqrt(1 - e2 * math.sin(phi) ** 2)
    p = (rc + alt_km) * math.cos(phi)
    z = (rc * (1 - e2) + alt_km) * math.sin(phi)
    r = math.hypot(p, z)
    phic = math.asin(z / r)
    dt = year - EPOCH
    # Schmidt semi-normalised associated Legendre functions of sin(phic), and their derivatives in phic
    x = math.sin(phic)
    c = math.cos(phic)
    P = [[0.0] * (N + 2) for _ in range(N + 2)]
    dP = [[0.0] * (N + 2) for _ in range(N + 2)]
    P[0][0] = 1.0
    for n in range(1, N + 1):
        for m in range(0, n + 1):
            if n == m:
                k = math.sqrt(1 - 1 / (2 * n)) if n > 1 else 1.0
                P[n][n] = k * c * P[n - 1][n - 1]
                dP[n][n] = k * (c * dP[n - 1][n - 1] - x * P[n - 1][n - 1])
            else:
                a = (2 * n - 1) / math.sqrt(n * n - m * m)
                b = math.sqrt(((n - 1) ** 2 - m * m) / (n * n - m * m)) if n - 1 >= m else 0.0
                P[n][m] = a * x * P[n - 1][m] - (b * P[n - 2][m] if n >= 2 else 0.0)
                dP[n][m] = a * (x * dP[n - 1][m] + c * P[n - 1][m]) - (b * dP[n - 2][m] if n >= 2 else 0.0)
    Xc = Yc = Zc = 0.0
    for n in range(1, N + 1):
        f = (RE / r) ** (n + 2)
        for m in range(0, n + 1):
            g = G[n][m] + dt * GD[n][m]
            h = H[n][m] + dt * HD[n][m]
            cm, sm = math.cos(m * lam), math.sin(m * lam)
            Xc += -f * (g * cm + h * sm) * dP[n][m]
            Yc += f * m * (g * sm - h * cm) * P[n][m] / c
            Zc += -(n + 1) * f * (g * cm + h * sm) * P[n][m]
    d = phic - phi
    X = Xc * math.cos(d) - Zc * math.sin(d)
    Z = Xc * math.sin(d) + Zc * math.cos(d)
    return X, Yc, Z


def decl(year, lat, lon, alt=0.0):
    X, Y, _ = field(year, alt, lat, lon)
    return math.degrees(math.atan2(Y, X))


# check against NOAA's test values
worst = 0.0
with open(sys.argv[2]) as f:
    for ln in f:
        if ln.startswith('#') or not ln.strip():
            continue
        v = [float(s) for s in ln.split()]
        worst = max(worst, abs(decl(v[0], v[2], v[3], v[1]) - v[4]))
print(f'test values: worst declination error {worst:.3f} deg (NOAA rounds to 0.01)')

# the grid: 45-56N, 5-17.5E, every 0.25 deg; years 2026.0-2030.0
pts = [(45 + i * 0.25, 5 + j * 0.25) for i in range(45) for j in range(51)]
YEARS = [2026.0, 2027.0, 2028.0, 2029.0, 2030.0]
rows = [(y, la, lo, decl(y, la, lo)) for y in YEARS for la, lo in pts]
for nm, la, lo in [('Geneva', 46.2, 6.14), ('Bern', 46.95, 7.44), ('Zurich', 47.38, 8.54), ('St. Gallen', 47.42, 9.37),
                   ('Wien', 48.21, 16.37), ('Berlin', 52.52, 13.40), ('Hamburg', 53.55, 10.0), ('Muenchen', 48.14, 11.58),
                   ('Koeln', 50.94, 6.96), ('Flensburg', 54.78, 9.43), ('Goerlitz', 51.15, 14.99)]:
    print(f'  {nm:10s} {decl(2026.95, la, lo):6.2f} deg late 2026, {decl(2027.95, la, lo) - decl(2026.95, la, lo):+.3f}/yr')

LAT0, LNG0, Y0 = 46.95, 7.44, 2026.0


def lsq(cols, ys):
    k = len(cols[0])
    M = [[sum(r[a] * r[b] for r in cols) for b in range(k)] for a in range(k)]
    v = [sum(r[a] * y for r, y in zip(cols, ys)) for a in range(k)]
    for i in range(k):  # Gauss-Jordan
        piv = M[i][i]
        for j in range(k):
            M[i][j] /= piv
        v[i] /= piv
        for r in range(k):
            if r != i:
                fct = M[r][i]
                for j in range(k):
                    M[r][j] -= fct * M[i][j]
                v[r] -= fct * v[i]
    return v


def try_fit(name, feats):
    cols = [feats(la - LAT0, lo - LNG0, y - Y0) for y, la, lo, _ in rows]
    ys = [d for *_, d in rows]
    co = lsq(cols, ys)
    res = [sum(c * x for c, x in zip(co, r)) - y for r, y in zip(cols, ys)]
    rms = math.sqrt(sum(e * e for e in res) / len(res))
    ch = [e for (y, la, lo, _), e in zip(rows, res) if 45.75 <= la <= 47.9 and 5.9 <= lo <= 10.6]
    print(f'{name}: max {max(map(abs, res)):.3f}, rms {rms:.3f}, Switzerland max {max(map(abs, ch)):.3f};',
          ' '.join(f'{c:.5f}' for c in co))
    return co


try_fit('old (lng, t)          ', lambda a, o, t: [1, o, t])
try_fit('lng, lat, t           ', lambda a, o, t: [1, o, a, t])
try_fit('lng, lat, lng*lat, t  ', lambda a, o, t: [1, o, a, o * a, t])
try_fit('+ t*lng               ', lambda a, o, t: [1, o, a, o * a, t, t * o])
try_fit('+ t*lng, t*lat        ', lambda a, o, t: [1, o, a, o * a, t, t * o, t * a])
try_fit('quadratic, t*lng,t*lat', lambda a, o, t: [1, o, a, o * a, o * o, a * a, t, t * o, t * a])

def old(la, lo, y): return 3.28 + 0.234 * (lo - 7.44) + 0.126 * (min(2030, max(2026, y)) - 2026)
def new(la, lo, y):
    a, o, t = la - 46.95, lo - 7.44, min(2030, max(2026, y)) - 2026
    return 3.2797 + 0.2112 * o + 0.021 * a + 0.01246 * o * a + t * (0.12548 - 0.00288 * o + 0.005 * a)
for nm, f in [('old', old), ('new (rounded)', new)]:
    e = [f(la, lo, y) - d for y, la, lo, d in rows]
    ch = [f(la, lo, y) - d for y, la, lo, d in rows if 45.75 <= la <= 47.9 and 5.9 <= lo <= 10.6]
    print(f'{nm}: area max {max(map(abs, e)):.3f}, Switzerland max {max(map(abs, ch)):.3f}')
