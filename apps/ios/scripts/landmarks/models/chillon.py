"""Château de Chillon on its rock in Lake Geneva, near Montreux: the keep of the 11th century, the halls of the counts of Savoy along the lake (13th century), the round towers, the
square gate tower and the walls of the landward side, the wall walks and the four courts.

Measured: swissSURFACE3D of 2024 (every roof: its corners are fitted to the scan to about 5 cm; stepped gables, chimneys, the batter of the walls, the courts), swissBUILDINGS3D (the lines of the walls), SWISSIMAGE of
2023. Read off photos solved against the scan (views/chillon.json): windows, balconies, latrines, machicolations, clock, bridge.
  lake: JoachimKohler-HB, "Château de Chillon mit Autobahn-IMG 0823" (CC BY-SA 4.0); airwest: Alexey M., "Chillon-Castle-aerial-3" (CC BY-SA 4.0); aireast: VeerayaVSK, "Chateau Chillon" (CC BY-SA 4.0);
  northwest: Falk2, "C3.36 Chillon" (CC BY-SA 4.0); south: Norbert Aepli, "2009-08-27 Lake Geneva 373" (CC BY 3.0); east: Marie-Lan Nguyen, "Chateau de Chillon 28-08-2016 n01" (CC BY 4.0); southeast: Santi Garcia,
  "Chateau de Chillon - panoramio" (CC BY 3.0). Only looked at: the courts by Marie-Lan Nguyen (CC BY 4.0). All on Wikimedia Commons.
Not seen in any photo: the court side of the northern wings; the outer wall between the northern and the middle tower stands behind trees (its slits repeat those further south).
Left out: the grids before the windows, painted arms, the dial of the sun, down-pipes, the jetty.
Frame: north up, no turn. Heights: water 372.1, courts 378.6 to 385.8, eaves of the halls about 393, ridge 400.0, eaves of the keep 407.8, its ridge 413.8."""

import math
import numpy as np
from shapely.geometry import LineString, Point, Polygon
from shapely.ops import nearest_points
from kit import build as kit
from kit.build import Opening as O, circle
from castle import sheet, slope

STONE, LIME, SAND, ROOF, RED, WOOD, LEAD, DARK = (
    'rubble',
    'plaster',
    'molasse',
    'tile-brown',
    'tile',
    'wood-dark',
    'zinc',
    'dark',
)

# the corners of all roofs: name, x, y, height over 300 m; and the roofs made of them, counter-clockwise from above
_P = '''
    C1 -25.3 2.1 100.03; C2 -27.05 9.75 100.01; C3 -23.8 32 100.19; C4 -31.1 0.15 93.47; C5 -33.5 9.45 93.29; C6 -31.2 25.4 93.35;
    C7 -30.4 31.5 93.30; C8 -28.4 38.8 92.95; C9 -23.6 38.3 93.59; C10 -20.6 35.2 96.90; C11 -18.4 28.6 92.96; C12 -20.75 10 92.30;
    C13 -19.35 3.9 92.35; B1 -22 -5.85 98.66; B2 -25.3 2.4 98.78; B3 -28.9 -7.85 92.03; B4 -31.3 0.4 92.64; B5 -17.4 -4.5 93.95; B6 -19.4 4.1 93.01;
    A1 -22 -5.95 98.91; A2 -12.7 -29 98.89; A3 -29 -8.1 90.72; A4 -17.9 -34.9 90.95; A5 -15.65 -3.75 91.63; A6 -7.35 -22.85 90.78;
    E1 -13.45 -29.17 97.73; E2 -9 -32.6 97.67; E3 -18 -34.4 90.65; E4 -11.5 -40 90.39; E5 -9 -37.2 94.10; E6 -4.6 -32.6 94.49; E7 -3.2 -30.4 91.58;
    E8 -10 -25.3 91.81; E9 -7.1 -21.6 89.33; E10 -1.2 -26 89.02; E11 -4.2 -29.4 91.43; D1 -17.1 36.3 102.79; D2 -15.8 36.9 102.87; D3 -23.7 38 96.64;
    D4 -20.2 27.6 95.55; D5 -8.9 32.9 95.64; D6 -14 42.6 97.16; Dk4 -18.65 32 98.7; Dk5 -12.1 34.75 98.35; K1 -7 4.7 113.81; K2 -5 5.6 113.75;
    K3 -9.6 -2.05 107.92; K4 1.8 2.8 107.66; K5 -2.2 11.95 107.94; K6 -13.5 7.1 108.09; G1 -12.1 -39.5 90.49; G2 -7.8 -43 90.51; G3 -3.2 -45 90.45;
    G4 11.2 -50.1 90.67; G5 -13.5 -40.4 89.12; G6 -8.6 -44.5 89.03; G7 -3.6 -46.1 89.08; G8 12.95 -51.9 89.6; G9 -10.2 -38.9 89.30;
    G10 -6.9 -42.4 89.47; G11 -2.8 -43.8 89.10; G12 10.5 -48.6 89.25; G13 13.1 -41.6 90.71; G14 14.75 -41.9 89.80; G15 11.7 -41.9 88.75;
    F1 -8.9 -41 87.88; F2 -7.15 -42.95 88.16; F3 -1.15 -45.05 87.46; F4 11.2 -49.4 86.95; F5 12.25 -42 83.77; F6 9.1 -40.3 83.54; F7 3.2 -37.5 83.54;
    F8 -5 -32.9 83.81; F9 -9 -37.4 86.52; T1 16.4 -35.5 101.46; T2 10.6 -42.85 93.38; T3 10.6 -30.1 94.32; T4 22.2 -30.2 92.58; T5 23.4 -40.3 92.90;
    H1 19.2 -23.6 92.53; H2 20.2 -30.4 92.97; H3 14.8 -23.6 88.84; H4 14.7 -30.4 88.36; H5 22.4 -23.4 89.49; H6 23.6 -30 89.77; J1 5.4 -17.5 91.24;
    J2 17.1 -17.5 91.13; J3 16.3 -8.8 86.58; J4 5.4 -8.8 86.69; M1 5.4 -8.8 88.52; M2 5.4 -4.4 88.60; M3 5.4 -0.8 84.98; M4 10.4 -1 85.19;
    M5 9.7 -8.8 85.49; L1 -1.7 -28.8 92.33; L2 1.9 -22 93.56; L3 5 -18.3 94.82; L4 16.8 -18.4 94.58; L5 -4.2 -28.6 90.42; L6 -2.3 -27.4 91.57;
    L7 0.7 -21.4 92.66; L8 3 -17 93.37; L9 -3.2 -30.9 92.33; L10 -0.7 -29.5 91.20; L11 2.9 -22.4 92.48; L12 4 -21.8 92.21; L13 16.1 -22 91.94;
    L14 5.25 3.5 94.85; L15 4.1 7.5 94.88; L16 3 2.6 93.33; L17 1.9 6.6 93.43; L18 6 -17.25 94.53; L19 6 3.8 94.62; L20 4.9 7.6 94.60;
    L21 16.2 -17.25 94.27; N1 1 16.5 94.74; N2 -9.6 33.2 94.83; N3 -1.5 16 93.28; N4 -11.5 32 93.47; N5 2.1 13.8 94.66; N6 -0.2 12.9 93.21;
    N7 1.75 16.9 94.27; N8 -8.7 33.6 94.25; N9 3 14 94.30; Q1 -1 8.5 98.72; Q2 4.1 10.6 98.65; Q3 -3.2 11.85 96.64; Q4 2.85 14.25 96.57;
    Q5 0.3 5.5 96.80; Q6 5 7.4 96.73; R1 -14.35 31.2 88.77; R2 -2.2 11.6 88.74; R3 -0.8 16.3 90.91; R4 -11.35 32.6 90.76; V1 -8.8 31.8 94.42;
    V2 1 36.8 94.42; V3 -11.1 36 91.49; V4 -1.5 41.1 91.33; V5 -5.6 27.4 91.08; V6 2.7 31.8 91.20; W1 3.35 29.5 88.54; W2 10 18.6 88.65;
    W3 12.6 10.2 88.64; W4 1.6 28.2 87.45; W5 7.1 18.2 87.26; W6 10.5 8.6 87.40; W7 4.35 30.1 88.10; W8 10.4 19.4 88.15; W9 13.45 10.4 88.10;
    W10 14.2 3.1 88.55; W11 15.7 -5.2 88.66; W12 17.1 -16.8 88.61; W13 11.5 3.4 87.49; W14 13.1 -4.8 87.61; W15 14.1 -8.8 87.80; W16 15.25 3.4 88.10;
    W17 16.75 -5.1 88.29; W18 18.1 -16.7 88.21; W19 15.1 -16.8 87.79; X1 12.8 2.6 89.15; X2 10.4 10 89.02; X3 11.6 2.4 88.53; X4 9.7 9.4 88.59;
    Y1 -20.9 17 92.23; Y2 -18.75 28.9 92.12; Y3 -15.3 30.3 90.51; Y4 -16.2 17.2 89.86; Y5 -21 9.8 89.01; Y6 -17.7 9 87.24; Y7 -19.8 5 89.09;
    Y8 -16.6 5.8 87.13; Y9 -20 16.8 89.08; Y10 -16.6 16.6 87.28; Z1 -19.4 3.2 89.25; Z2 -17.1 -3.4 89.39; Z3 -16.3 4.4 87.34; Z4 -13.6 -2 87.23;
    Z5 -16.8 -4.1 92.39; Z6 -9.7 -1 92.66; Z7 -17.65 -1.55 91.15; Z8 -10.6 1.5 91.38; Z9 -14.6 5.4 107.46; Z10 -12.6 6.4 108.41; Z11 -12.1 0.6 107.71;
    Z12 -9.9 -0.2 108.46; U1 -28.6 38.75 90.0; U2 -26 44.3 89.75; U3 -20.3 39.95 94.35; U4 -26 44.35 89.35; U5 -21.6 49.1 89.5; U6 -18.6 41.9 94.63;
    U7 -14.75 43.6 92.8; U8 -16.2 45.6 94.6; U9 -20 51.2 89.3; O1 -17.1 47.2 91.54; O2 -9.4 53 91.74; O3 -20.1 51.4 89.05; O4 -15.9 54.8 88.58;
    O5 -9.6 53.5 91.2; O6 -14.9 43.6 87.59; O7 -10.2 47.8 88.22; O8 -8.5 50 89.12; O9 -4.9 39.2 88.32; O10 -2.4 40.6 89.48; O11 -0.9 40 89.96;
    O12 -7.6 51 89.74; S1 8.5 -33 83.75; S2 9 -41 83.78; S3 11.2 -33 85.32; S4 11.2 -41.8 85.07; S5 12.4 -22.2 84.29; S6 12.4 -30.45 84.39;
    S7 15.45 -22.2 86.03; S8 15.4 -30.45 86.12; i1 24.4 -26 82.52; i2 37 -21.7 82.69; i3 23.6 -29.2 80.15; i4 40.6 -23.7 80.23; i5 23.2 -23.4 80.36;
    i6 38.1 -18.1 80.32; b1 28.3 -20.1 81.97; b2 29.3 -23.3 81.99; b3 25.3 -18.7 79.61; b4 30.4 -17.1 79.88; b5 27 -22.4 80.10; b6 31.3 -21 80.11;
    U10 -22.4 37.5 94; U11 -14.4 41.4 92.6; U12 -20.3 38.7 94.4'''
P = {n: (float(x), float(y), 300 + float(z)) for n, x, y, z in (q.split() for q in _P.split(';'))}
_F = '''
    Clake1=C1 C2 C5 C4; Clake2=C2 C3 C7 C6 C5; Cnw=C3 C8 C7; Cn=C3 C10 C9 C8; Ccourt=C2 C12 C11 C10 C3; Ccourt1=C1 C13 C12 C2; Blake=B1 B2 B4 B3;
    Bcourt=B1 B5 B6 B2; Alake=A1 A3 A4 A2; Acourt=A1 A2 A6 A5; Elake=E1 E3 E4 E5 E2; Eeast=E2 E5 E6; Ecourt=E1 E2 E6 E7 E11 E8; Elow=E8 E11 E10 E9;
    Dn=D1 D2 D6 D3; Dw=Dk4 D1 D3 D4; Ds1=D1 Dk4 Dk5 D2; Ds2=Dk4 D4 D5 Dk5; De=Dk5 D5 D6 D2; Kn=K1 K2 K5 K6; Ke=K2 K4 K5; Ks=K1 K3 K4 K2; Kw=K1 K6 K3;
    G1o=G1 G5 G6 G2; G2o=G2 G6 G7 G3; G3o=G3 G7 G8 G4; G1i=G1 G2 G10 G9; G2i=G2 G3 G11 G10; G3i=G3 G4 G12 G11; Gei=G4 G13 G15 G12; Geo=G4 G8 G14 G13;
    F1f=F1 F2 F3 F7 F8 F9; F2f=F3 F4 F5 F6 F7; Tw=T1 T3 T2; Tn=T1 T4 T3; Te=T1 T5 T4; Ts=T1 T2 T5; Hw=H1 H3 H4 H2; He=H1 H2 H6 H5; J=J1 J2 J3 J4;
    Me=M1 M5 M4 M2; Mn=M2 M4 M3; L1i=L1 L2 L7 L6 L5; L2i=L2 L3 L8 L7; L1o=L1 L9 L10 L11 L2; L2o=L2 L11 L12 L3; L3s=L3 L12 L13 L4; L3n=L3 L4 L21 L18;
    L4w=L3 L14 L16 L8; L4e=L3 L18 L19 L14; L5w=L14 L15 L17 L16; L5e=L14 L19 L20 L15; N1w=N1 N2 N4 N3; N1e=N1 N7 N8 N2; N2w=N5 N1 N3 N6;
    N2e=N5 N9 N7 N1; Qn=Q1 Q2 Q4 Q3; Qs=Q1 Q5 Q6 Q2; R=R1 R2 R3 R4; Vn=V1 V2 V4 V3; Vs=V1 V5 V6 V2; Wa=W1 W4 W5 W2; Wao=W1 W2 W8 W7; Wb=W2 W5 W6 W3;
    Wbo=W2 W3 W9 W8; Wc=W10 W13 W14 W11; Wco=W10 W11 W17 W16; Wd=W11 W14 W15 W19 W12; Wdo=W11 W12 W18 W17; X=X1 X2 X4 X3; Y1f=Y1 Y4 Y3 Y2;
    Y2f=Y5 Y6 Y10 Y9; Y3f=Y7 Y8 Y6 Y5; Z1f=Z1 Z2 Z4 Z3; Z2f=Z5 Z6 Z8 Z7; Z3f=Z9 Z11 Z12 Z10; U1f=U2 U1 U10 U12 U3; U2f=U6 U8 U9 U5 U4 U3; U3f=U6 U7 U8; U4f=U6 U3 U12 U11 U7;
    O1f=O1 O2 O5 O4 O3; O2f=O1 O6 O7 O8 O2; O3f=O7 O9 O10 O8; O4f=O10 O11 O12 O8; O5f=O2 O8 O12 O5; join=L1 L5 E11 E7 L9; Sl=S1 S2 S4 S3; Sm=S5 S6 S8 S7; in_=i1 i2 i6 i5; is_=i1 i3 i4 i2;
    ie=i2 i4 i6; bn=b1 b4 b3; bw=b1 b3 b5 b2; be=b1 b2 b6 b4'''
F = {k.strip(): [P[c] for c in s.split()] for k, s in (q.split('=') for q in _F.split(';'))}

# the outer walls where they stand upright, counter-clockwise: x, y, and how far the foot stands out at 371.0, 373.6, 376.0 and 378.5 m
WEST = [
    (0.95, 35.85, 2.0, 1.6, 0.8, 0.4),
    (-1.0, 39.25, 2.0, 1.6, 0.8, 0.4),
    (-1.8, 40.65, 2.0, 1.7, 1.0, 0.5),
    (-8.5, 51.25, 2.0, 1.7, 1.0, 0.5),
    (-9.55, 52.85, 2.8, 1.8, 1.0, 0.7),
    (-15.95, 54.5, 2.8, 1.7, 1.0, 0.7),
    (-19.8, 51.2, 2.0, 1.2, 0.7, 0.5),
    (-21.5, 49.0, 1.0, 0.3, 0, 0),
    (-25.9, 43.9, 0.7, 0.2, 0, 0),
    (-28.5, 39.2, 0.8, 0.2, 0, 0),
    (-28.0, 38.6, 1.4, 0.3, 0, 0),
    (-30.0, 31.4, 2.0, 1.0, 0.4, 0.4),
    (-30.6, 25.3, 2.4, 1.4, 0.7, 0.7),
    (-33.1, 9.7, 1.0, 0.3, 0.1, 0.1),
    (-32.25, 4.9, 0.6, 0, 0, 0),
    (-30.95, 0.25, 0.5, 0, 0, 0),
    (-27.87, -7.45, 0.5, 0, 0, 0),
    (-28.2, -7.6, 0.6, 0, 0, 0),
    (-17.15, -34.25, 1.0, 0, 0, 0),
    (-16.9, -34.9, 1.8, 1.5, 0.9, 0.5),
    (-11.4, -38.9, 1.8, 1.4, 0.9, 0.5),
    (-12.7, -40.3, 0.9, 0, 0, 0),
    (-8.0, -43.9, 0.9, 0, 0, 0),
    (12.45, -51.2, 1.4, 0, 0, 0),
    (14.1, -42.0, 1.6, 1.0, 0.4, 0),
]
EAST = [
    (17.8, -16.65, 2.4, 1.4, 0.8, 0.4),
    (16.45, -5.1, 2.6, 1.4, 0.8, 0.3),
    (15.0, 3.3, 2.6, 1.4, 0.8, 0.3),
    (13.2, 10.3, 1.6, 1.1, 0.7, 0.3),
    (10.05, 19.3, 1.7, 1.1, 0.7, 0.3),
    (4.3, 29.9, 1.8, 1.2, 0.8, 0.4),
]
LEVELS = (371.0, 373.6, 376.0, 378.5, 381.0)
V = [q[:2] for q in WEST]
W = [q[:2] for q in EAST]
HALL = (10, 11, 12)  # the pieces of WEST whose foot goes up to the slates at 382.4

_T = 'thin, and in the scan only as points not classed as building: '
_box = lambda x, y, r: [(x - r, y - r), (x + r, y - r), (x + r, y + r), (x - r, y + r)]
IGNORE = [
    (_box(-6, 5.1, 2.2), 414.1, 427, _T + 'the flagpole of the keep (points up to 425.4) and its two spikes'),
    (_box(-16.5, 36.6, 1.6), 403.1, 406, _T + "the spikes of the lord's tower (points up to 405.1)"),
    (_box(16.5, -35.5, 1.2), 401.5, 405, 'the spike of the gate tower: photos from the east and south'),
    (_box(4.6, 34, 1.2), 400.0, 403, 'the spike of the northern round tower: photos'),
    (_box(15.9, 7.3, 1.2), 399.4, 403, 'the spike of the middle round tower: photos'),
    (_box(19.9, -20.3, 1.2), 399.0, 403, 'the spike of the southern round tower: photos'),
    (_box(-10.3, 52.2, 1.2), 395.3, 398, 'the spike of the northern turret: photos'),
    (_box(12, -50.25, 1.3), 393.8, 397, _T + 'the tip of the southern turret, and its spike in the photos'),
    (_box(-21.8, -5.7, 1.4), 399.4, 402, _T + 'the chimney on the middle gable (points up to 401.3)'),
]


def build(b):
    global LOD
    LOD = b.lod
    if b.lod == 2:
        return far(b)
    foot(b)
    halls(b)
    north(b)
    keep(b)
    inner(b)
    south(b)
    gate_tower(b)
    round_towers(b)
    walks(b)
    bridge(b)
    courts(b)


# --- helpers


def fan(names):
    return [(f[0], f[i], f[i + 1]) for n in names for f in [F[n]] for i in range(1, len(f) - 1)]


def level(x, y, tri):
    """The height of the roof over a point: of the piece it lies in, or of the nearest."""
    q = Point(x, y)
    a, c, d = min(tri, key=lambda t: Polygon([p[:2] for p in t]).distance(q))
    g = Polygon([p[:2] for p in (a, c, d)])
    if g.distance(q) > 0.3:
        q = nearest_points(g, q)[0]
        x, y = q.x, q.y
    n = np.cross(np.subtract(c, a), np.subtract(d, a))
    return a[2] - (n[0] * (x - a[0]) + n[1] * (y - a[1])) / n[2]


def top(a, c, names):
    """The line in which a wall from a to c meets the roof: [(u, z)]."""
    T = fan(names)
    l = math.dist(a, c)
    g = LineString([a, c])
    at = lambda u: (a[0] + (c[0] - a[0]) * u / l, a[1] + (c[1] - a[1]) * u / l)
    U = {0.0, l}
    for t in T:
        for i in range(3):
            x = g.intersection(LineString([t[i][:2], t[(i + 1) % 3][:2]]))
            if x.geom_type == 'Point':
                U.add(math.dist(a, x.coords[0]))
    U = sorted(U)
    out = []
    for p, q in zip(U, U[1:]):
        if q - p < 0.05:
            continue
        m = Point(*at((p + q) / 2))
        t = min(T, key=lambda t: Polygon([e[:2] for e in t]).distance(m))
        for u in (p, q):
            z = level(*at(u), [t])
            if not out or math.dist(out[-1], (u, z)) > 0.05:
                out.append((u, z))
    k = 1
    while k < len(out) - 1:  # (points on a straight line go)
        (u0, z0), (u1, z1), (u2, z2) = out[k - 1 : k + 2]
        if u2 - u0 > 1e-6 and abs(z0 + (z2 - z0) * (u1 - u0) / (u2 - u0) - z1) < 0.03:
            out.pop(k)
        else:
            k += 1
    return out


def up(b, a, c, z0, names, mat, ops=(), d=0.1):
    """A wall from a to c up to the underside of a roof."""
    t = [(u, z - d) for u, z in top(a, c, names)]
    z1 = min(z for _, z in t)
    b.wall(a, c, z0, z1, mat, ops, [q for q in t[::-1] if q[1] > z1 + 1e-6 or 1e-6 < q[0] < t[-1][0] - 1e-6] or None)


def house(b, poly, z0, names, mat=STONE, ops={}, start={}, skip=()):
    """Walls round a footprint (counter-clockwise) up to its roof. start: where single walls begin instead of z0."""
    for i in range(len(poly)):
        if i not in skip:
            up(b, poly[i], poly[(i + 1) % len(poly)], start.get(i, z0), names, mat, ops.get(i, ()))


def back(b, poly, edges, z0, names, mat=STONE):
    """The inner side of walls whose top shows beside a roof that does not quite reach them."""
    if b.lod:
        return
    for i in edges:
        a, c = poly[i], poly[(i + 1) % len(poly)]
        l = math.dist(a, c)
        nx, ny = -(c[1] - a[1]) / l * 0.03, (c[0] - a[0]) / l * 0.03
        up(b, (c[0] + nx, c[1] + ny), (a[0] + nx, a[1] + ny), z0, names, mat)


def roof(b, names, mat=ROOF, t=0.2, under=False):
    """A group of roof faces; the underside of a roof over walls shows only from near."""
    if b.lod and not under:
        b.lod = 2
        sheet(b, [F[n] for n in names.split()], t, mat)
        b.lod = 1
    else:
        sheet(b, [F[n] for n in names.split()], t, mat)


def beside(p, q):
    """The outward direction at each corner of an open line, so that pieces moved out keep meeting."""
    e = [((c[1] - a[1]) / math.dist(a, c), (a[0] - c[0]) / math.dist(a, c)) for a, c in zip(p, p[1:])]
    e = [e[0]] + e + [e[-1]]
    out = []
    for (x0, y0), (x1, y1) in zip(e, e[1:]):
        k = max(0.6, 1 + x0 * x1 + y0 * y1)
        out.append(((x0 + x1) / k, (y0 + y1) / k))
    return out[q]


def slit(u, z, w=0.22, h=1.3):
    return O(u, z, w, h, depth=0.35, glass=DARK)


def hole(u, z, w, h, **k):
    return O(u, z, w, h, **{**dict(depth=0.35, glass=DARK), **k})


def cross(u, z, w=1.45, h=2.1, at=0.62):
    return O(u, z, w, h, depth=0.22, bars=(2, (at,)), bar=0.15, bar_mat=SAND)


def double(u, z, w=1.3, h=1.75, eye=0.36):
    """Two round-headed lights with a small round one over them."""
    if LOD:
        return O(u, z, w * 0.85, h, 'arch', depth=0.28)
    return kit.twin(
        u,
        z,
        w,
        h + 0.55,
        w * 0.41,
        h,
        eye=eye,
        eye_z=z + h + 0.02,
        shape='pointed',
        depth=0.28,
        plate=0.07,
        frame_mat=LIME,
    )


def gothic(u, z, w=1.25, h=2.45):
    return (
        O(u, z, w * 0.85, h, 'pointed')
        if LOD
        else kit.twin(
            u,
            z,
            w,
            h,
            w * 0.39,
            h * 0.7,
            eye=w * 0.34,
            eye_z=z + h * 0.68,
            shape='pointed',
            depth=0.3,
            plate=0.08,
            frame_mat=SAND,
        )
    )


def bar(b, P, s0, s1, z0, z1, d, back, mat):
    """A block on a wall or free of it, closed on all sides."""
    b._block(P, s0, s1, z0, z1, d, mat, back=back)
    b.face([P(s1, z0, back), P(s0, z0, back), P(s0, z1, back), P(s1, z1, back)], mat)


def crown(b, P, l, out, z0, zt, n, w, h, mat, slots=(), strips=None, drop=0.75, ends=(0, 0)):
    """A parapet standing out over a wall on n small arches between corbels: P, l the wall below, z0 where the arches spring, zt its
    top: a height or [(u, z)]; ends: how much stays closed at the two corners."""
    Q = lambda s, z, d=0.0: P(s, z, d + out)
    p = (l - sum(ends)) / n
    t = zt if isinstance(zt, list) else [(0, zt), (l, zt)]
    z1 = min(z for _, z in t)
    g = [q for q in t[::-1] if q[1] > z1 + 1e-6] or None
    ops = (
        [O(ends[0] + p * (i + 0.5), z0, w, h, 'arch', depth=out, glass=None, foot=True) for i in range(n)]
        if b.lod == 0
        else []
    )
    b._wall(Q, l, z0, z1, mat, [*ops, *slots], g, None, strips)
    b.face([P(0, z0, 0), Q(0, z0), Q(0, t[0][1]), P(0, t[0][1], 0)], mat)
    b.face([Q(l, z0), P(l, z0, 0), P(l, t[-1][1], 0), Q(l, t[-1][1])], mat)
    if b.lod:  # (from afar a slope stands for the corbels)
        k = max(1, int(round(l / strips))) if strips else 1
        for i in range(k):
            u, v = l * i / k, l * (i + 1) / k
            b.face([P(u, z0 - drop, 0), P(v, z0 - drop, 0), Q(v, z0), Q(u, z0)], mat)
        return
    for i in range(n + 1):
        s0, s1 = 0 if i == 0 else ends[0] + p * i - (p - w) / 2, l if i == n else ends[0] + p * i + (p - w) / 2
        e = [
            (-0.02, z0),
            (out, z0),
            (out, z0 - 0.3 * drop),
            (0.45 * out, z0 - 0.62 * drop),
            (0.4 * out, z0 - drop),
            (-0.02, z0 - drop),
        ]
        A, C = ([P(s, z, d) for d, z in e] for s in (s0, s1))
        b.face(A[::-1], mat)
        b.face(C, mat)
        for j in range(1, 5):
            b.face([A[j], C[j], C[j + 1], A[j + 1]][::-1], mat)


def bay(b, P, u, z0, z1, w, out, mat, lid=ROOF, rise=0.35, **k):
    """A latrine or a small oriel on a wall, with a slate over it."""
    if b.lod == 2:
        return
    s0, s1 = u - w / 2, u + w / 2
    bar(b, P, s0, s1, z0, z1, out, -0.05, mat)
    a, c = s0 - 0.12, s1 + 0.12
    q = [P(a, z1 - 0.05, out + 0.18), P(c, z1 - 0.05, out + 0.18), P(c, z1 + rise, -0.05), P(a, z1 + rise, -0.05)]
    r = [(x, y, z - 0.12) for x, y, z in q]
    b.face(q, lid)
    if b.lod:
        return
    b.face(r[::-1], lid)
    for i in (0, 1, 3):
        j = (i + 1) % 4
        b.face([r[i], r[j], q[j], q[i]], lid)


def balcony(b, P, s0, s1, z, out, zr, posts, rise=1.1, doors=()):
    """A wooden balcony under its own roof, on struts: from s0 to s1 along the wall, floor z, eave zr."""
    if b.lod == 2:
        return
    bar(b, P, s0, s1, z - 0.18, z, out, -0.05, WOOD)
    h = 0.95
    if b.lod == 0:
        bar(b, P, s0, s1, z + 0.02, z + h, out, out - 0.07, WOOD)
        for s in (s0, s1 - 0.07):
            b._block(P, s, s + 0.07, z + 0.02, z + h, out - 0.07, WOOD)
        for i in range(posts):
            s = s0 + (s1 - s0 - 0.14) * i / (posts - 1)
            b._block(P, s, s + 0.14, z + h, zr + 0.1, out, WOOD, back=out - 0.14)
            b.beam(P(s + 0.07, z - 0.12, out - 0.2), P(s + 0.07, z - 1.0, 0), 0.14, 0.14, WOOD)
        for u, w, hh in doors:
            b._block(P, u - w / 2, u + w / 2, z, z + hh, 0.03, DARK)
    else:
        b._block(P, s0, s1, z, z + h, out, WOOD)
    a, c = s0 - 0.25, s1 + 0.25
    q = [P(a, zr, out + 0.4), P(c, zr, out + 0.4), P(c, zr + rise, -0.05), P(a, zr + rise, -0.05)]
    r = [(x, y, e - 0.12) for x, y, e in q]
    b.face(q, ROOF)
    b.face(r[::-1], WOOD)
    for i in (0, 1, 3):
        j = (i + 1) % 4
        b.face([r[i], r[j], q[j], q[i]], ROOF)


def stepped(b, a, c, steps, z0, thick, mat=STONE):
    """A gable wall with steps: from a to c, `thick` in the middle of that line; steps: [(from, to, top)] in metres."""
    P, l = b.on_wall(a, c)
    t = thick / 2
    if b.lod:
        steps = [
            (p[0], q[1], (p[2] + q[2]) / 2) for p, q in zip(steps[::2], [*steps[1::2], steps[-1]])
        ]  # (half as many steps)
    o = [(0, z0), (l, z0)]
    for s0, s1, z in steps[::-1]:
        o += [(s1, z), (s0, z)]
    b.face([P(s, z, t) for s, z in o], mat)
    b.face([P(s, z, -t) for s, z in o][::-1], mat)
    for (s, z), (s1, z1) in zip(o[1:], o[2:] + o[:1]):
        if math.dist((s, z), (s1, z1)) > 1e-6:
            b.face([P(s, z, t), P(s, z, -t), P(s1, z1, -t), P(s1, z1, t)], mat)


def stair(l, k, z0, zk, z1, n0, n1, w=0.0):
    """Steps up from z0 to zk at k (a flat piece w wide) and down to z1 at l."""
    A, B = k - w / 2, k + w / 2
    s = [(A * i / n0, A * (i + 1) / n0, z0 + (zk - z0) * i / n0) for i in range(n0)]
    return (
        s
        + ([(A, B, zk)] if w else [])
        + [(B + (l - B) * i / n1, B + (l - B) * (i + 1) / n1, zk - (zk - z1) * (i + 1) / n1) for i in range(n1)]
    )


def stack(b, x, y, z0, z1, w=0.75, d=None, turn=0.0, mat=SAND, open_=True):
    """A chimney of the castle: a shaft, holes under its little roof."""
    if b.lod == 2:
        return
    d = d or w
    with b.at(x, y, 0, turn=turn):
        if b.lod:
            b.box(-w / 2, -d / 2, z0, w / 2, d / 2, z1, mat)
            return
        z = z1 - 0.75
        b.box(-w / 2, -d / 2, z0, w / 2, d / 2, z, mat)
        b.box(-w / 2 + 0.08, -d / 2 + 0.08, z - 0.05, w / 2 - 0.08, d / 2 - 0.08, z1 - 0.3, DARK)
        for sx in (-1, 1):
            for sy in (-1, 1):
                x0, y0 = sx * (w / 2 - 0.09), sy * (d / 2 - 0.09)
                b.box(x0 - 0.09, y0 - 0.09, z, x0 + 0.09, y0 + 0.09, z1 - 0.3, mat, top=False)
        q = kit.rect(-w / 2 - 0.1, -d / 2 - 0.1, w / 2 + 0.1, d / 2 + 0.1)
        b.prism(q, z1 - 0.32, z1 - 0.22, mat, top=False, bottom=True)
        b.pyramid(q, z1 - 0.22, z1, mat)


def pinnacle(b, x, y, z0, z1, r=0.42):
    """A round chimney with openings under its pointed cap."""
    if b.lod == 2:
        return
    b.lathe(x, y, [(r, z0), (r, z1 - 1.5), (r + 0.05, z1 - 1.45), (r + 0.05, z1 - 1.3), (0, z1)], SAND, 10, 40)
    if b.lod == 0:
        for i in range(4):
            t = math.pi / 2 * i + 0.3
            c, s = math.cos(t), math.sin(t)
            P = lambda u, z, d: (x + c * d - s * u, y + s * d + c * u, z)
            b._block(P, -0.11, 0.11, z1 - 2.3, z1 - 1.65, r + 0.02, DARK, back=r - 0.12)


def spike(b, x, y, z, h, r=0.09):
    if b.lod < 2:
        b.lathe(x, y, [(r, z - 0.3), (r * 0.6, z + h * 0.6), (0, z + h)], LEAD, 6, 60)


def posts(b, a, c, n, z0, z1, w=0.2):
    if b.lod:
        return
    for i in range(n):
        t = i / (n - 1)
        x, y = a[0] + (c[0] - a[0]) * t, a[1] + (c[1] - a[1]) * t
        b.box(x - w / 2, y - w / 2, z0, x + w / 2, y + w / 2, z1, WOOD, top=False)


# --- the parts


def first(i, table=WEST):
    """Where the upright part of an outer wall begins."""
    if table is WEST and i in HALL:
        return 383.6
    k = 4
    while k > 0 and not table[i][2 + k - 1] and not table[i + 1][2 + k - 1]:
        k -= 1
    return LEVELS[k]


def far(b):
    """The castle from afar: each roof with walls straight down from its border."""

    def mass(names, z0, mat=STONE, lid=ROOF, name='castle'):
        r = lambda p: tuple(round(v, 2) for v in p)
        E = {}
        with b.part(name):
            for f in (F[n] for n in names.split()):
                b.add(f, [(0, i, i + 1) for i in range(1, len(f) - 1)], lid)
                for p, q in zip(f, [*f[1:], f[0]]):
                    E[r(p), r(q)] = (p, q)
            for (p, q), (u, v) in E.items():
                if (q, p) not in E:
                    b.face([(*u[:2], z0), (*v[:2], z0), v, u], mat)

    for names in (
        'Clake1 Clake2 Cnw Cn Ccourt Ccourt1',
        'Blake Bcourt',
        'Alake Acourt',
        'U1f U2f U3f U4f',
        'O1f O2f O3f O4f O5f',
    ):
        mass(names, 371.0)
    mass('Elake Eeast Ecourt Elow', 371.0, LIME)
    mass('Dn Dw Ds1 Ds2 De', 380.0)
    mass('Vn Vs', 379.0)
    mass('Kn Ke Ks Kw', 380.0)
    mass('Qn Qs', 380.0)
    mass('Tw Tn Te Ts', 371.0)
    mass('Hw He', 371.0)
    mass('in_ is_ ie', 377.4, WOOD, RED, 'bridge')
    with b.part('castle'):  # the walls with their covered walks, as thin houses
        for line, w, z0, z1, h, mat in (
            (
                [(-11.0, 32.0), (-1.0, 16.1), (2.4, 6.8), (3.4, 2.7), (3.4, -17.1), (-2.4, -28.2)],
                2.1,
                379.0,
                392.8,
                1.6,
                STONE,
            ),
            ([(4.6, -18.6), (16.5, -18.6)], 1.2, 378.0, 392.6, 1.6, STONE),
            ([(13.3, 10.3), (10.2, 19.3), (4.3, 29.8)], 1.3, 371.0, 387.6, 0.9, STONE),
            ([(17.9, -16.7), (15.1, 3.3)], 1.3, 371.0, 387.7, 0.9, STONE),
            ([(-12.9, -40.5), (-8.2, -44.2), (12.6, -51.5), (14.4, -42)], 1.4, 371.0, 389.2, 1.1, LIME),
        ):
            I = kit.offset(line, -w, closed=False)
            M = kit.offset(line, -w / 2, closed=False)
            for i in range(len(line) - 1):
                a, c, A, C, m, n = line[i], line[i + 1], I[i], I[i + 1], M[i], M[i + 1]
                b.face([(*a, z0), (*c, z0), (*c, z1), (*a, z1)], mat)
                b.face([(*C, z0), (*A, z0), (*A, z1), (*C, z1)], mat)
                b.face([(*a, z1), (*c, z1), (*n, z1 + h), (*m, z1 + h)], ROOF)
                b.face([(*C, z1), (*A, z1), (*m, z1 + h), (*n, z1 + h)], ROOF)
                if i == 0:
                    b.face([(*A, z0), (*a, z0), (*a, z1), (*m, z1 + h), (*A, z1)], mat)
                if i == len(line) - 2:
                    b.face([(*c, z0), (*C, z0), (*C, z1), (*n, z1 + h), (*c, z1)], mat)
        for x, y, z in ((4.55, 33.94, 399.95), (15.9, 7.25, 399.35), (19.85, -20.3, 398.95)):
            b.lathe(x, y, [(3.5, 371), (3.6, 389.8), (4.2, 393.4)], STONE, 7, 40)
            b.lathe(x, y, [(4.2, 393.4), (0, z)], ROOF, 7, 40)
        for x, y, m in ((-10.3, 52.3, STONE), (12.0, -50.25, LIME)):
            b.lathe(x, y, [(1.1, 387.5), (1.2, 392)], m, 5, 40)
            b.lathe(x, y, [(1.3, 392), (0, 395.2)], RED, 5, 40)
        g = [(3.4, -17), (3.4, 2.5), (-9.3, -1.3), (-7.2, -8.8), (-2, -20.2)]
        b.prism(g, 378, 382.9, STONE, top=False)
        b.flat(g, 382.9, 'green-roof')
        b.flat([(-9, -39), (12, -46), (15, -30), (15, -19), (4, -19), (-4, -30)], 378.6, 'paving')
        b.flat([(-15, 44), (-11, 36), (-4.8, 39.4), (-10.1, 47.8)], 385.75, 'paving')
    with b.part('keep'):
        b.flag(-6.0, 5.0, 413.5, 11.9, w=2.2, face=60)


def foot(b):
    """The foot of the outer walls: a slope down into the lake."""
    with b.part('foot'):
        for T, pts in ((WEST, V), (EAST, W)):
            at = lambda i, k: (lambda o, n: (pts[i][0] + n[0] * o, pts[i][1] + n[1] * o))(
                0 if k > 3 else T[i][2 + k], beside(pts, i)
            )
            for i in range(len(T) - 1):
                z = first(i, T)
                hall = T is WEST and i in HALL
                L = [k for k in range(5) if LEVELS[k] <= z]
                if hall:
                    L = [0, 1, 2]
                if b.lod:
                    L = sorted({0, L[len(L) // 2], L[-1]})
                for k, m in zip(L, L[1:]):
                    b.add(
                        [
                            (*at(i, k), LEVELS[k]),
                            (*at(i + 1, k), LEVELS[k]),
                            (*at(i + 1, m), LEVELS[m]),
                            (*at(i, m), LEVELS[m]),
                        ],
                        [(0, 1, 2), (0, 2, 3)],
                        STONE,
                    )
                if hall:
                    a, c = at(i, 3), at(i + 1, 3)
                    ops = {10: (), 11: [slit(1.1, 378.95)], 12: [slit(u, 378.9) for u in (0.3, 4.4, 8.45, 12.45)]}[i]
                    b.wall(a, c, 376.0, 382.4, STONE, ops)
                    b.face([(*a, 382.4), (*c, 382.4), (*V[i + 1], 383.6), (*V[i], 383.6)], STONE)


def halls(b):
    """The four buildings along the lake, from the north: the hall of the count, the short one with the latrine, the hall of the bailiff, the southern one."""
    S = {i: first(i) for i in range(len(V) - 1)}
    with b.part('great hall'):
        q = [V[15], (-19.7, 4.1), (-21.5, 9.5), (-18.7, 28.8), (-22.1, 38.2), V[10], V[11], V[12], V[13], V[14]]
        house(
            b,
            q,
            380.5,
            ['Clake1', 'Clake2', 'Cnw', 'Cn', 'Ccourt', 'Ccourt1'],
            STONE,
            {
                2: [cross(4.0, 389.9, 1.3, 1.8), cross(9.0, 389.9, 1.3, 1.8)],
                5: [
                    double(3.5, 389.4),
                    double(3.3, 383.75, 1.25, 1.65),
                    hole(2.9, 386.7, 0.3, 0.7),
                    hole(0.95, 386.1, 0.3, 0.5),
                ],
                6: [double(3.6, 384.55, 1.35, 1.8), cross(5.15, 389.5)],
                7: [
                    double(2.35, 384.55, 1.35, 1.8),
                    double(7.15, 384.6, 1.35, 1.8),
                    double(12.0, 384.6, 1.35, 1.8),
                    cross(9.8, 389.5),
                ],
                8: [slit(1.3, 378.2), hole(4.0, 382.45, 0.8, 2.0)],
                9: [double(0.7, 389.7, 1.3, 1.65)],
            },
            {5: S[10], 6: S[11], 7: S[12], 8: S[13], 9: S[14]},
        )
        roof(b, 'Clake1 Clake2 Cnw Cn Ccourt Ccourt1')
        if b.lod == 0:  # the slates over the thicker foot
            P, _ = b.on_wall(V[12], V[13])
            bar(b, P, 0.1, 8.8, 383.45, 383.62, 0.42, -0.05, ROOF)
            bar(b, P, 0.1, 11.5, 382.42, 382.58, 0.75, -0.05, ROOF)
        P, _ = b.on_wall(V[13], V[15])
        balcony(b, P, 1.1, 7.8, 382.4, 1.25, 384.95, 4, 1.3, [(2.4, 0.8, 1.9)])
        pinnacle(b, -28.75, 32.45, 392.6, 399.7)
        stack(b, -20.9, 17.2, 391.5, 399.4, 0.8)
        stack(b, -20.1, 21.0, 392.5, 397.3, 0.6)
    with b.part('short hall'):
        q = [V[16], (-17.5, -4.3), (-19.7, 4.1), V[15]]
        P, _ = b.on_wall(V[15], V[16])
        house(
            b,
            q,
            379.4,
            ['Blake', 'Bcourt'],
            STONE,
            {
                1: [hole(3.0, 380.5, 2.6, 2.9, shape='arch')],
                3: [
                    O(2.95, 390.0, 0.48, 1.45, 'arch', depth=0.3),
                    O(3.65, 390.0, 0.48, 1.45, 'arch', depth=0.3),
                    hole(3.2, 387.4, 0.26, 0.9),
                    hole(4.9, 387.4, 0.26, 0.9),
                    O(4.1, 383.75, 0.5, 1.45, 'arch', depth=0.3),
                    O(4.75, 383.75, 0.5, 1.45, 'arch', depth=0.3),
                    hole(4.42, 385.5, 0.38, 0.38, shape='round'),
                    hole(6.6, 384.1, 0.3, 1.0),
                    slit(2.0, 379.9),
                    slit(3.6, 377.9),
                    hole(3.2, 374.3, 1.0, 2.1),
                ],
            },
            {3: S[15]},
        )
        roof(b, 'Blake Bcourt')
        balcony(b, P, -1.4, 3.1, 382.35, 1.2, 384.9, 3, 1.25, [(1.9, 0.8, 1.9)])
        bay(b, P, 6.85, 388.2, 390.75, 2.7, 0.85, STONE, rise=0.4)
        if b.lod == 0:
            b._block(P, 6.35, 7.25, 388.6, 390.7, 0.88, DARK)
            bar(b, P, 6.2, 7.4, 388.45, 389.35, 1.2, 0.8, WOOD)
        for x, y, z in ((-19.75, 1.6, 393.4), (-18.65, -1.5, 393.4)):
            b.dormer(
                x + 0.35, y, 70, z, 0.9, 0.75, 1.4, wall=WOOD, roof=ROOF, kind='shed', pitch=8, over=0.15, glass=False
            )
    with b.part('west gable north'):
        stepped(b, (-31.0, 0.65), (-19.4, 4.35), stair(12.18, 5.85, 394.1, 399.4, 393.6, 7, 7, 1.2), 383, 0.6)
        pinnacle(b, -25.65, 2.55, 399, 404.3)
    with b.part('bailiff'):
        q = [V[17], V[18], (-7.7, -22.5), (-15.9, -4.2)]
        P, _ = b.on_wall(V[17], V[18])
        back(b, q, (0, 1, 3), 390.6, ['Alake', 'Acourt'])
        house(
            b,
            q,
            379.2,
            ['Alake', 'Acourt'],
            STONE,
            {
                0: [
                    hole(1.7, 389.5, 0.55, 0.95, glass='glass'),
                    gothic(2.3, 385.7, 1.25, 2.35),
                    gothic(2.35, 382.1),
                    hole(4.0, 376.5, 0.3, 0.45),
                    hole(1.0, 378.5, 0.2, 0.55),
                    cross(7.7, 388.0),
                    cross(14.1, 388.0),
                    cross(21.0, 388.0),
                    O(24.55, 388.0, 0.5, 1.4, 'arch', depth=0.25),
                    O(25.15, 388.0, 0.5, 1.4, 'arch', depth=0.25),
                    gothic(8.0, 382.0),
                    gothic(12.8, 382.0),
                    gothic(17.5, 382.1),
                    gothic(22.0, 382.2),
                    hole(25.1, 384.3, 0.2, 1.1),
                    slit(10.3, 376.8),
                    slit(14.4, 376.8),
                    slit(18.9, 376.8),
                    slit(23.4, 376.8),
                    O(18.95, 374.2, 0.85, 1.85, glass='door', depth=0.2),
                ],
                2: [
                    cross(9.7, 387.4, 1.3, 1.6),
                    cross(13.8, 387.4, 1.3, 1.6),
                    cross(5.2, 387.4, 1.3, 1.6),
                    hole(12.7, 382.5, 1.2, 1.4, glass='glass'),
                    hole(6.4, 380.2, 1.4, 2.3, shape='arch', glass='door'),
                    hole(16.4, 382.0, 1.2, 2.2, shape='arch', glass='door'),
                ],
            },
            {0: S[17]},
        )
        roof(b, 'Alake Acourt', under=True)
        balcony(b, P, 3.4, 6.3, 386.35, 1.15, 388.8, 2, 0.9, [(4.6, 0.75, 1.9)])
        bay(b, P, 0.45, 384.5, 387.3, 1.35, 0.8, STONE)
        bay(b, P, 1.0, 380.5, 383.4, 1.3, 0.8, STONE)
        stack(b, -10.8, -19.6, 391.6, 397.9, 0.8, turn=68)
        stack(b, -12.2, -15.8, 391.8, 396.7, 0.8, turn=68)
        b.dormer(
            -14.9, -6.3, 67, 392.0, 1.0, 0.8, 2.0, wall=WOOD, roof=ROOF, kind='shed', pitch=8, over=0.15, glass=False
        )
    with b.part('west gable middle'):
        stepped(b, (-28.75, -7.85), (-16.2, -4.2), stair(13.07, 7.1, 392.0, 399.1, 393.0, 8, 7, 1.3), 379, 0.6)
        stack(b, -22.0, -5.75, 398.5, 401.3, 0.9, turn=16)
    with b.part('west gable south'):
        stepped(b, (-17.9, -33.7), (-7.8, -23.2), stair(14.57, 7.0, 391.9, 399.8, 391.2, 8, 8, 1.2), 379, 0.6)
        stack(b, -15.75, -31.3, 395, 399.5, 0.93, turn=46)
        stack(b, -11.4, -26.9, 397.2, 400.2, 0.93, turn=46)
    with b.part('southern hall'):
        q = [
            V[19],
            V[20],
            (-10.4, -37.7),
            (-3.5, -30.2),
            (-4.15, -29.3),
            (-1.35, -26.3),
            (-7.5, -22.4),
            (-8.2, -23.1),
            (-17.1, -34.3),
        ]
        P, _ = b.on_wall(V[19], V[20])
        back(b, q, (3, 4, 6), 383, ['Elake', 'Eeast', 'Ecourt', 'Elow'], LIME)
        back(b, q, (5,), 387.8, ['Elake', 'Eeast', 'Ecourt', 'Elow'], LIME)
        house(
            b,
            q,
            378.4,
            ['Elake', 'Eeast', 'Ecourt', 'Elow'],
            LIME,
            {
                0: [
                    hole(2.2, 387.8, 0.5, 0.65, glass='glass'),
                    hole(4.6, 387.7, 1.0, 0.7, glass='glass'),
                    O(2.4, 384.9, 0.8, 1.35, depth=0.2),
                    O(4.7, 384.95, 0.7, 1.3, depth=0.2),
                    O(5.2, 382.1, 0.8, 1.4, depth=0.2),
                ],
                2: [
                    O(5.6, 383.5, 0.45, 1.2, 'arch'),
                    O(7.2, 383.5, 0.45, 1.45, 'arch'),
                    O(7.95, 383.5, 0.45, 1.45, 'arch'),
                    hole(8.2, 378.65, 1.3, 2.4, shape='arch', glass='door'),
                ],
                5: [cross(3.0, 386.2, 1.2, 1.5)],
            },
            {0: S[19]},
            (7,),
        )
        roof(b, 'Elake Eeast Ecourt Elow', under=True)
        stack(b, -8.55, -35.75, 386, 397.8, 1.0, 0.7, turn=47, mat=LIME)
        spike(b, -12.6, -29.8, 397.7, 2.0, 0.07)
        if b.lod < 2:  # the wooden bay over the lake
            bar(b, P, 0.4, 4.6, 379.3, 380.5, 1.35, -0.05, WOOD)
            bar(b, P, 0.52, 4.48, 380.62, 381.4, 1.2, -0.05, 'glass')
            q = [P(-0.1, 381.3, 1.85), P(5.0, 381.3, 1.85), P(4.7, 384.4, -0.05), P(0.2, 384.4, -0.05)]
            r = [(x, y, z - 0.14) for x, y, z in q]
            b.face(q, ROOF)
            b.face(r[::-1], WOOD)
            for i in (0, 1, 3):
                j = (i + 1) % 4
                b.face([r[i], r[j], q[j], q[i]], ROOF)
            if b.lod == 0:
                for i in range(6):
                    s = 0.4 + 4.08 * i / 5
                    b._block(P, s, s + 0.12, 380.45, 381.35, 1.35, WOOD, back=1.2)
                for s in (0.6, 1.9, 3.2, 4.4):
                    b.beam(P(s, 379.35, 1.2), P(s, 377.3, 0.2), 0.16, 0.16, WOOD)


def north(b):
    """The tower of the lord, the chapel and the buildings round the northern terrace."""
    S = {i: first(i) for i in range(len(V) - 1)}
    slot = lambda *u, z=395.85: [hole(x, z, 0.36, 0.6) for x in u]
    with b.part("lord's tower"):
        house(
            b,
            [(-19.9, 28.3), (-9.6, 33.2), (-14.3, 41.9), (-23.0, 37.7)],
            381,
            ['Dn', 'Dw', 'Ds1', 'Ds2', 'De'],
            STONE,
            {
                0: [cross(6.9, 390.4, 1.55, 2.5), cross(6.9, 385.6, 1.4, 1.9), *slot(2.0, 5.2, 9.0, z=394.6)],
                1: [*slot(2.5, 5.1, 7.9), *slot(4.0, 7.6, z=394.6)],
                2: slot(0.8, 3.4, 5.7, 8.1),
                3: slot(2.0, 5.0, 8.0, z=395.3),
            },
        )
        roof(b, 'Dn Dw Ds1 Ds2 De')
        spike(b, -17.0, 36.35, 402.8, 2.4)
        spike(b, -15.9, 36.85, 402.85, 2.4)
        stack(b, -16.3, 40.4, 397.6, 401.2, 0.95, turn=26)
        stack(b, -18.5, 39.6, 397.6, 400.7, 0.95, turn=26)
    with b.part('chapel'):
        house(
            b,
            [(-5.7, 27.6), (2.2, 31.8), V[0], V[1], V[2], (-11.1, 35.9), (-8.1, 31.4)],
            381.5,
            ['Vn', 'Vs'],
            STONE,
            {0: [O(2.8, 386.2, 0.85, 1.85, 'arch', depth=0.3), O(6.8, 387.6, 0.75, 2.1, 'pointed', depth=0.3)]},
            {2: S[0], 3: S[1]},
        )
        roof(b, 'Vn Vs')
        stepped(b, (-1.65, 40.6), (1.4, 34.6), stair(6.73, 3.9, 392.0, 395.3, 394.0, 4, 3, 1.2), 384, 0.55)
        if b.lod == 0:  # the bell
            with b.at(-0.2, 36.9, 0, turn=26.9):
                b.box(-0.27, -0.75, 395, 0.27, 0.75, 397.7, STONE)
                q = kit.rect(-1.75, -0.75, -0.2, 0.75)
                b.prism(q, 393.8, 395.2, WOOD)
                for x in (-1.65, -0.35):
                    for y in (-0.65, 0.65):
                        b.box(x - 0.08, y - 0.08, 395.1, x + 0.08, y + 0.08, 396.5, WOOD, top=False)
                e = kit.rect(-2.0, -0.95, -0.2, 0.95)
                b.prism(e, 396.35, 396.5, WOOD, top=False, bottom=True)
                b.pyramid(e, 396.5, 397.3, ROOF)
    with b.part('north-west wing'):
        q = [V[9], V[10], (-22.0, 38.2), (-15.6, 41.3), (-14.0, 42.0), V[6], V[7], V[8]]
        back(b, q, (0, 3, 4, 5), 382, ['U1f', 'U2f', 'U3f', 'U4f'])
        back(b, q, (6, 7), 388.5, ['U1f', 'U2f', 'U3f', 'U4f'])
        house(
            b,
            q,
            385.6,
            ['U1f', 'U2f', 'U3f', 'U4f'],
            STONE,
            {
                6: [cross(u, 386.05, 1.3, 2.1) for u in (2.0, 3.85, 5.7)]
                + [cross(u, 380.95, 1.35, 2.75, 0.5) for u in (1.85, 3.7, 5.55)],
                7: [hole(3.6, 387.8, 0.22, 0.55), O(2.5, 373.9, 2.7, 1.8, 'arch', depth=0.5, glass=STONE)],
            },
            {0: S[9], 5: 381.0, 6: S[7], 7: S[8]},
        )
        roof(b, 'U1f U2f U3f U4f')
        P, _ = b.on_wall(V[7], V[8])
        bay(b, P, -0.45, 384.95, 387.75, 1.3, 0.85, STONE)
        bay(b, P, 0.4, 379.4, 382.2, 1.3, 0.85, STONE)
        stepped(b, (-25.0, 43.6), (-20.6, 40.2), stair(5.56, 5.4, 390.9, 395.0, 395.0, 6, 1), 385, 0.5)
        stepped(
            b,
            (-19.85, 50.8),
            (-15.0, 44.0),
            [
                *stair(8.35, 6.2, 390.5, 395.4, 394.6, 7, 1),
            ],
            385,
            0.55,
        )
        stack(b, -15.6, 44.9, 394, 398.8, 0.95, 1.2, turn=36)
    with b.part('northern wing'):
        house(
            b,
            [V[6], (-15.3, 43.7), (-10.1, 47.9), (-4.7, 39.3), V[2], V[3], V[4], V[5]],
            385.6,
            ['O1f', 'O2f', 'O3f', 'O4f', 'O5f'],
            STONE,
            {
                4: [
                    gothic(1.3, 380.8, 1.15, 2.4),
                    gothic(9.75, 380.8, 1.15, 2.4),
                    hole(3.3, 386.0, 0.4, 0.5),
                    hole(7.2, 386.0, 0.4, 0.5),
                ],
                6: [
                    gothic(3.2, 380.7),
                    O(3.25, 385.7, 1.0, 0.85, depth=0.2, glass=STONE),
                    hole(2.5, 387.2, 0.35, 0.35),
                ],
                7: [gothic(2.9, 380.7), O(2.6, 385.75, 0.9, 0.75, depth=0.3, glass=DARK), hole(3.0, 387.35, 0.5, 0.4)],
            },
            {4: S[2], 5: S[3], 6: S[4], 7: S[5]},
            (3,),
        )
        roof(b, 'O1f O2f O3f O4f O5f', under=True)
        stack(b, -6.6, 45.6, 388, 391.0, 0.7, turn=32)
    turret(b, 'north turret', -10.3, 52.3, 1.15, 388.3, 392.35, 395.2, 2.2)


def turret(b, name, x, y, r, z0, z1, tip, h):
    with b.part(name):
        b.lathe(
            x,
            y,
            [(0.1, z0 - 0.9), (r * 0.6, z0 - 0.55), (r * 0.72, z0 - 0.3), (r, z0), (r, z1)],
            LIME if 'south' in name else STONE,
            b.pick(16, 8, 5),
            40,
        )
        b.lathe(
            x,
            y,
            [(r, z1 - 0.1), (r + 0.28, z1 - 0.1), (r + 0.28, z1), (r * 0.72, z1 + (tip - z1) * 0.45), (0, tip)],
            RED,
            b.pick(16, 8, 5),
            40,
        )
        spike(b, x, y, tip, h, 0.07)
        if b.lod == 0:
            for t in range(6):
                a = math.radians(60 * t + 20)
                c, s = math.cos(a), math.sin(a)
                P = lambda u, z, d: (x + c * d - s * u, y + s * d + c * u, z)
                b._block(P, -0.2, 0.2, z1 - 2.3, z1 - 1.75, r + 0.03, DARK, back=r - 0.1)


def keep(b):
    with b.part('keep'):
        q = [(-9.35, -1.35), (1.4, 3.0), (-2.3, 11.6), (-13.1, 6.9)]
        z0, z1, i = 379.0, 408.3, 0.52
        e = kit.offset(q, -i)
        W3 = dict(w=0.62, h=0.85, z=406.7)
        w = lambda *u: [hole(x, W3['z'], W3['w'], W3['h'], depth=0.3) for x in u]
        ops = [
            [*w(1.9, 5.5, 9.0), O(9.0, 389.8, 1.2, 1.75, 'arch', depth=0.35, glass=DARK), slit(8.4, 387.6, 0.25, 0.95)],
            w(3.0, 6.2),
            w(2.5, 6.0, 9.3),
            [*w(2.6, 6.2), hole(1.6, 402.3, 0.26, 0.45), hole(7.0, 402.3, 0.26, 0.45), hole(4.6, 397.1, 0.65, 1.2)],
        ]
        for k in range(4):
            a, c = q[k], q[(k + 1) % 4]
            A, C = e[k], e[(k + 1) % 4]
            slope(b, a, c, z0, z1, (A[0] - a[0], A[1] - a[1]), (C[0] - c[0], C[1] - c[1]), STONE, ops[k])
        roof(b, 'Kn Ke Ks Kw', under=True)
        spike(b, -7.0, 4.7, 413.8, 2.9, 0.11)
        spike(b, -5.05, 5.6, 413.75, 2.9, 0.11)
        if b.lod < 2:
            b.flag(-6.0, 5.0, 413.5, 11.9, w=2.2, face=60)


def gallery(b, a, c, z, zt, n, d=0.12):
    """The wooden front of a covered walk: a parapet, posts and the dark behind it."""
    if b.lod:
        return
    P, l = b.on_wall(a, c)
    bar(b, P, 0, l, z, z + 1.0, d, -0.02, WOOD)
    b.face([P(0, z + 1.0, 0.02), P(l, z + 1.0, 0.02), P(l, zt, 0.02), P(0, zt, 0.02)], DARK)
    for i in range(n + 1):
        s = (l - 0.16) * i / n
        b._block(P, s, s + 0.16, z + 1.0, zt, d, WOOD)


def inner(b):
    """The covered walks and walls between the courts."""
    with b.part('inner walls'):
        house(
            b,
            [(-1.0, 16.1), (1.2, 16.7), (-8.1, 31.4), (-11.3, 32.4)],
            380,
            ['N1w', 'N1e'],
            STONE,
            {1: [hole(3.0, 392.6, 0.3, 0.55), hole(9.0, 392.6, 0.3, 0.55)]},
        )
        house(b, [(0.4, 13.1), (2.3, 13.8), (1.2, 16.7), (-1.0, 16.1)], 380, ['N2w', 'N2e'])
        roof(b, 'N1w N1e N2w N2e')
        gallery(b, (-11.3, 32.4), (-1.0, 16.1), 391.0, 393.1, 7)
        house(
            b,
            [(0.1, 5.9), (4.3, 7.6), (3.1, 11.7), (2.3, 13.8), (-1.5, 12.4)],
            380,
            ['Qn', 'Qs'],
            STONE,
            {1: [hole(2.2, 393.0, 0.4, 0.9)]},
        )
        roof(b, 'Qn Qs', under=True)
        stepped(b, (-1.0, 12.75), (2.4, 13.9), [(0, 0.75, 396.9), (0.75, 2.5, 397.6), (2.5, 3.59, 397.0)], 390, 0.5)
        house(
            b,
            [(3.4, -17.1), (5.45, -17.3), (5.5, 3.7), (3.4, 2.7)],
            381,
            ['L4w', 'L4e'],
            STONE,
            {1: [hole(10.7, 392.55, 0.3, 0.55), hole(17.2, 392.55, 0.3, 0.55), hole(4.2, 392.55, 0.3, 0.55)]},
        )
        house(b, [(3.4, 2.7), (5.5, 3.7), (4.3, 7.6), (2.4, 6.8)], 381, ['L5w', 'L5e'])
        roof(b, 'L4w L4e L5w L5e L3n L3s L1i L2i L1o L2o join')
        gallery(b, (3.4, 2.7), (3.4, -17.1), 390.6, 393.0, 8)
        q = [
            (-1.1, -29.1),
            (0.2, -26.5),
            (2.9, -21.4),
            (4.8, -18.6),
            (5.0, -17.9),
            (3.4, -17.1),
            (2.5, -19.1),
            (1.1, -21.5),
            (-1.9, -27.7),
            (-3.6, -28.7),
            (-3.3, -30.3),
        ]
        house(
            b,
            q,
            378.4,
            ['L1i', 'L2i', 'L1o', 'L2o', 'join'],
            STONE,
            {
                1: [hole(2.6, 378.65, 2.2, 2.9, shape='arch'), hole(4.7, 385.4, 0.45, 1.3)],
                6: [hole(1.4, 379.5, 2.0, 2.6, shape='arch')],
            },
        )
        gallery(b, (0.2, -26.5), (2.9, -21.4), 389.6, 391.9, 3)
        gallery(b, (2.9, -21.4), (4.8, -18.6), 389.6, 391.9, 2)
        house(
            b,
            [(4.8, -18.6), (16.1, -18.7), (16.2, -17.45), (5.2, -17.45)],
            378.4,
            ['L3s', 'L3n'],
            STONE,
            {0: [hole(3.0, 385.5, 0.9, 1.4, glass='glass'), hole(7.0, 378.65, 1.6, 2.4, shape='arch', glass='door')]},
        )
        if b.lod < 2:  # the southern walk stands out over the court
            b.prism([(4.9, -18.3), (4.5, -21.3), (16.0, -21.5), (16.0, -18.3)], 389.1, 389.4, WOOD, bottom=True)
            P, l = b.on_wall((4.5, -21.3), (16.0, -21.5))
            bar(b, P, 0, l, 389.4, 390.4, 0, -0.1, WOOD)
            if b.lod == 0:
                for i in range(6):
                    s = (l - 0.16) * i / 5
                    b._block(P, s, s + 0.16, 390.4, 392.1, 0, WOOD, back=-0.16)
    with b.part('lean-tos'):
        for n in ('R', 'Y1f', 'Y2f', 'Y3f', 'Z1f'):
            roof(b, n, under=True)
        posts(b, (-13.9, 30.6), (-2.3, 12.0), 7, 383.3, 388.8)
        posts(b, (-15.7, 29.9), (-16.5, 17.6), 5, 383.3, 389.8)
        posts(b, (-17.0, 16.4), (-18.0, 9.2), 4, 383.3, 387.3)
        house(
            b,
            [(-16.6, -3.9), (-9.8, -0.9), (-10.7, 1.3), (-17.6, -1.8)],
            379.4,
            ['Z2f'],
            STONE,
            {0: [hole(3.6, 381.8, 2.7, 2.9, shape='arch')]},
        )
        roof(b, 'Z2f')
        house(b, [(5.5, -17.3), (16.3, -17.3), (15.2, -9.2), (5.5, -9.0)], 380, ['J'], skip=(0,))
        roof(b, 'J')
        q = [(5.5, -8.9), (8.9, -8.9), (9.4, -2.3), (5.5, -2.0)]
        back(b, q, (0, 1), 383, ['Me', 'Mn'])
        house(b, q, 380.4, ['Me', 'Mn'])
        roof(b, 'Me Mn')


def south(b):
    """The southern court: the wall walk on its corbels, the sheds, the gatehouse."""
    S = {i: first(i) for i in range(len(V) - 1)}
    with b.part('southern wall'):
        q = [
            V[21],
            V[22],
            V[23],
            V[24],
            (12.3, -41.8),
            (10.9, -49.2),
            (-1.2, -44.9),
            (-7.2, -42.8),
            (-9.5, -40.6),
            (-11.4, -38.9),
        ]
        N = ['G1o', 'G2o', 'G3o', 'G1i', 'G2i', 'G3i', 'Gei', 'Geo']
        names = N
        ops = [
            (),
            [
                hole(4.6, 380.1, 0.75, 0.8),
                hole(4.65, 377.85, 0.6, 0.6),
                hole(11.2, 380.65, 1.0, 0.8),
                hole(11.9, 379.0, 1.25, 0.7),
                hole(8.2, 375.7, 1.05, 2.4, shape='arch', depth=0.5),
                hole(14.2, 375.7, 1.05, 2.4, shape='arch', depth=0.5),
                slit(17.2, 379.3),
                slit(5.6, 378.7, 0.18, 1.0),
            ],
            [slit(3.2, 379.7), slit(5.5, 379.9), hole(5.5, 377.0, 0.9, 0.4)],
        ]
        for i, (o, n, w, sl) in enumerate(
            (
                (0.4, 6, 0.68, (1.5, 4.2)),
                (0.4, 22, 0.68, (1.2, 3.4, 5.6, 7.8, 10.0, 12.2, 14.4, 16.6, 18.8)),
                (0.4, 8, 0.8, (2.0, 3.85, 5.8, 7.6)),
            )
        ):
            a, c = q[i], q[i + 1]
            b.wall(a, c, S[21 + i], 387.4, LIME, ops[i])
            k = [(x + m[0] * 0.4, y + m[1] * 0.4) for (x, y), m in ((q[j], beside(q[:4], j)) for j in (i, i + 1))]
            g = lambda p, r: (
                p[0] + (p[0] - r[0]) * 0.5 / math.dist(p, r),
                p[1] + (p[1] - r[1]) * 0.5 / math.dist(p, r),
            )
            k = [g(k[0], k[1]) if i == 0 else k[0], g(k[1], k[0]) if i == 2 else k[1]]
            Q, l = b.on_wall(*k)
            P = lambda s, z, d=0.0, Q=Q: Q(s, z, d - 0.4)
            t = [(u, z - 0.1) for u, z in top(P(0, 0, o)[:2], P(l, 0, o)[:2], names)]
            crown(
                b,
                P,
                l,
                o,
                386.35,
                [t[0], t[-1]],
                n,
                w,
                0.95,
                LIME,
                [hole(u, 388.05, 0.2, 0.55, depth=0.2) for u in sl if u < l - 0.5],
                ends=((0, 0.4), (0.4, 0.4), (0.4, 0))[i],
            )
        house(b, q, 378.5, names, LIME, {}, {}, (0, 1, 2))
        roof(b, ' '.join(N))
        gallery(b, (10.9, -49.2), (-1.2, -44.9), 387.65, 389.0, 5)
        gallery(b, (12.3, -41.8), (10.9, -49.2), 387.65, 389.1, 3)
        P, _ = b.on_wall(V[22], V[23])  # the buttress
        A = [P(s, 371, d) for s, d in ((-0.6, 0), (-0.6, 2.2), (2.9, 2.2), (2.9, 0))]
        C = [P(s, 381.6, d) for s, d in ((0.1, 0), (0.1, 0.25), (2.7, 0.25), (2.7, 0))]
        for i in range(3):
            b.add([A[i], A[i + 1], C[i + 1], C[i]], [(0, 1, 2), (0, 2, 3)], LIME)
        b.face([C[0], C[1], C[2], C[3]], LIME)
    turret(b, 'south turret', 12.0, -50.25, 1.1, 387.2, 391.35, 394.7, 1.6)
    with b.part('sheds'):
        house(
            b,
            [
                (-8.9, -39.5),
                (-8.3, -42.0),
                (-1.2, -44.9),
                (10.9, -49.2),
                (12.0, -42.0),
                (9.7, -41.6),
                (2.4, -38.6),
                (-5.6, -33.3),
            ],
            378.4,
            ['F1f', 'F2f'],
            LIME,
            {
                6: [hole(2.0, 378.65, 1.2, 2.2, glass='door'), O(4.6, 379.6, 1.1, 1.2), O(7.2, 379.6, 1.1, 1.2)],
                5: [hole(2.0, 378.65, 1.2, 2.2, glass='door'), O(5.0, 379.6, 1.1, 1.2)],
            },
        )
        roof(b, 'F1f F2f')
        house(b, [(8.6, -33.1), (9.2, -41.6), (11.0, -41.8), (10.9, -33.0)], 378.4, ['Sl'], LIME)
        house(b, [(12.45, -22.4), (12.5, -30.4), (15.3, -30.4), (15.4, -22.4)], 378.4, ['Sm'])
        roof(b, 'Sl')
        roof(b, 'Sm')


def gate_tower(b):
    """The square tower with the clock, and the gatehouse beside it."""
    with b.part('gate tower'):
        q = [(10.8, -30.45), (11.0, -42.1), (14.3, -42.05), (23.0, -40.1), (21.8, -30.6)]
        names = ['Tw', 'Tn', 'Te', 'Ts']
        up(
            b,
            q[0],
            q[1],
            378.4,
            names,
            LIME,
            [hole(7.0, 392.0, 0.65, 0.95), hole(5.0, 388.6, 0.9, 1.15), hole(8.1, 388.9, 0.7, 0.95)],
        )
        up(b, q[1], q[2], 371.0, names, STONE)
        up(b, q[4], q[0], 378.4, names, STONE)
        Z = [(371.0, 0.9), (376.0, 0.35), (386.0, -0.62), (391.75, -0.7)]
        n = beside(q[1:], 2)
        at = lambda k, i: {
            2: (q[2][0] + 0.21 * Z[k][1], q[2][1] - 0.98 * Z[k][1]),
            3: (q[3][0] + n[0] * Z[k][1], q[3][1] + n[1] * Z[k][1]),
            4: (q[4][0] + 0.99 * Z[k][1], q[4][1] + 0.12 * Z[k][1]),
        }[i]
        ops = {
            (0, 2): [],
            (1, 2): [hole(3.9, 378.3, 1.0, 0.65, shape='segment'), hole(4.1, 382.5, 0.8, 1.3)],
            (2, 2): [O(3.6, 386.7, 4.9, 3.6, 'pointed', depth=0.8, glass=STONE, rise=3.0)],
            (1, 3): [hole(5.6, 382.85, 0.75, 1.35), hole(6.6, 378.5, 0.85, 0.55)],
        }
        for k in range(3):
            for i in (2, 3):
                a, c, A, C = at(k, i), at(k, i + 1), at(k + 1, i), at(k + 1, i + 1)
                slope(
                    b,
                    a,
                    c,
                    Z[k][0],
                    Z[k + 1][0],
                    (A[0] - a[0], A[1] - a[1]),
                    (C[0] - c[0], C[1] - c[1]),
                    STONE,
                    ops.get((k, i), ()),
                )
        e = [q[2], q[3], q[4]]
        b.face([(*at(3, 2), 390.0), (*q[2], 390.0), (*q[2], 371.0), (*at(3, 2), 371.0)], STONE)
        b.face([(*at(3, 4), 371.0), (*q[4], 371.0), (*q[4], 390.0), (*at(3, 4), 390.0)], STONE)
        if b.lod == 0:
            P, _ = b.on_wall(at(3, 2), at(3, 3))
            b._block(P, 2.3, 3.15, 388.2, 389.4, -0.7, DARK, back=-0.9)
        for a, c, sl in ((e[0], e[1], (1.5, 4.2, 7.0)), (e[1], e[2], (2.4, 5.0, 7.5))):
            P, l = b.on_wall(a, c)
            Q = lambda s, z, d=0.0, P=P: P(s, z, d - 0.7)
            crown(
                b,
                Q,
                l,
                0.7,
                390.35,
                [(u, z - 0.1) for u, z in top(a, c, names)],
                7,
                (l - 0.7) / 7 * 0.74,
                1.2,
                STONE,
                [hole(u, 392.25, 0.32, 0.65, depth=0.25) for u in sl],
                drop=0.95,
                ends=(0, 0.7) if c is e[1] else (0.7, 0),
            )
            if b.lod == 0:
                b._block(P, 0, l, 391.85, 392.0, 0.08, STONE)
        P, _ = b.on_wall(at(2, 3), at(2, 4))
        if b.lod < 2:
            b._block(P, 3.55, 6.95, 386.75, 390.25, 0.1, SAND)
        b.clock(at(2, 3), at(2, 4), 5.25, 388.9, 1.2, ring=SAND, hands='bronze', proud=0.16)
        roof(b, 'Tw Tn Te Ts')
        spike(b, 16.4, -35.5, 401.4, 2.4, 0.12)
        stack(b, 12.1, -39.7, 394, 398.35, 0.85, turn=0, mat=LIME)
        b.dormer(
            11.75,
            -35.6,
            270,
            394.4,
            1.0,
            0.85,
            1.4,
            wall=LIME,
            roof=ROOF,
            pitch=42,
            over=0.15,
            win=(0.55, 0.65),
            bars=None,
        )
    with b.part('gatehouse'):
        q = [(15.3, -30.5), (22.8, -29.9), (21.8, -23.7), (16.0, -23.9), (15.3, -27.0)]
        names = ['Hw', 'He']
        house(b, q, 378.4, names, STONE, skip=(1,))
        b.wall(
            q[1],
            q[2],
            371.0,
            388.0,
            STONE,
            [
                O(3.6, 383.0, 0.62, 1.3, glass=DARK, depth=0.3),
                slit(1.8, 383.0, 0.18, 1.5),
                slit(5.6, 383.0, 0.18, 1.5),
                O(3.1, 377.85, 2.3, 2.7, 'arch', depth=0.5, glass='door'),
            ],
        )
        P, l = b.on_wall(q[1], q[2])
        up(b, q[0], q[1], 371.0, names, STONE)
        crown(
            b,
            P,
            l,
            0.5,
            386.95,
            level(22.8, -27, fan(names)) - 0.1,
            7,
            0.5,
            0.5,
            STONE,
            [hole(u, 388.85, 0.28, 0.5, depth=0.2) for u in (1.3, 3.0, 4.7)],
            drop=0.6,
        )
        roof(b, 'Hw He')


def round_towers(b):
    """The three towers towards the land: round outside, flat towards the courts."""
    #        name     x, y, shaft, parapet, eave; turn; back corners of the wall and of the eave; foot of arches, eave, roof [(radius, z)], tip, arches
    for name, x, y, r0, r1, r2, turn, wall, eave, zk, ze, prof, spire, n, ops in (
        (
            'north tower',
            4.55,
            33.94,
            3.14,
            3.7,
            3.98,
            18.7,
            [(3.75, 29.5), (0.85, 35.6)],
            [(3.2, 28.6), (0.6, 36.1)],
            390.3,
            393.95,
            [(3.05, 395.35), (0, 399.95)],
            402.2,
            13,
            [(2.6, 387.4), (5.0, 387.4), (8.0, 387.4), (3.4, 383.2)],
        ),
        (
            'middle tower',
            15.9,
            7.25,
            3.45,
            4.03,
            4.3,
            14.7,
            [(13.1, 2.75), (11.2, 9.75)],
            [(12.6, 2.1), (10.5, 10.1)],
            389.95,
            393.4,
            [(3.1, 395.2), (0, 399.35)],
            401.5,
            16,
            [(2.9, 387.6), (5.6, 387.6), (9.0, 387.6), (4.3, 383.6)],
        ),
        (
            'south tower',
            19.85,
            -20.3,
            3.57,
            4.1,
            4.35,
            0.0,
            [(16.1, -23.9), (16.1, -16.75)],
            [(15.6, -24.6), (15.6, -16.0)],
            390.1,
            393.35,
            [(3.1, 395.0), (0, 398.95)],
            401.3,
            14,
            [(5.1, 387.65), (3.5, 386.7), (9.0, 387.6)],
        ),
    ):
        with b.part(name):
            m = b.pick(16, 7, 5)
            arc = lambda r: [
                (
                    x + r * math.cos(math.radians(turn - 90 + 180 * i / m)),
                    y + r * math.sin(math.radians(turn - 90 + 180 * i / m)),
                )
                for i in range(m + 1)
            ]
            a0, a1 = turn - 90, turn + 90
            low = 371.0
            shaft = [hole(u, z, 0.55, 0.85) for u, z in ops] + [slit(5.6, 380.0, 0.18, 1.2)]
            b.bow(x, y, r0, a0, a1, low, zk + 0.95, STONE, shaft)
            P, l = b.on_bow(x, y, r0, a0, a1)
            st = 1.6 * b.pick(1, 2, 3)
            k = int(math.ceil(l / st))
            L = l * r1 / r0
            P1, l1 = b.on_bow(x, y, r1, a0, a1)
            st = l1 / n if b.lod == 0 else l1 / b.pick(1, 7, 4)
            C = b._chords(P1, l1, n if b.lod == 0 else b.pick(1, 7, 4))
            Q = lambda s, z, d=0.0: C(s, z, d - (r1 - r0))
            crown(
                b,
                Q,
                l1,
                r1 - r0,
                zk,
                ze - 0.05,
                n,
                l1 / n * 0.74,
                l1 / n * 0.9,
                STONE,
                [hole(l1 * (i + 0.5) / 5, ze - 0.95, 0.34, 0.65, depth=0.2) for i in range(5)],
                st,
                0.75,
            )
            A, B = arc(r1), arc(r0)
            w = [wall[0], *A, wall[1]]
            for a, c in ((wall[0], B[0]), (B[-1], wall[1])):
                b.wall(a, c, low if name != 'x' else 380, zk, STONE)
            for a, c in ((wall[0], A[0]), (A[-1], wall[1])):
                b.wall(a, c, zk - 0.2, ze - 0.05, STONE)
            for a, c, s in ((wall[0], A[0], 1), (A[-1], wall[1], 1)):
                b.face([(*a, zk - 0.2), (*(B[0] if a is wall[0] else a), zk - 0.2), (*c, zk - 0.2)], STONE)
            b.wall(
                wall[1],
                wall[0],
                380.0,
                ze - 0.05,
                STONE,
                [hole(3.2, ze - 3.2, 0.6, 0.9), hole(5.0, ze - 1.3, 0.8, 0.8)],
            )
            e = [eave[0], *arc(r2), eave[1]]
            ring = lambda f, z: [(x + (px - x) * f, y + (py - y) * f, z) for px, py in e]
            under = [(*p, ze - 0.2) for p in w]
            b.rings([under, ring(1, ze - 0.2), ring(1, ze)], ROOF, 0)
            b.rings([ring(1, ze), *[ring(r / r2, z) for r, z in prof[:-1]]], ROOF, 40)
            t = ring(prof[-2][0] / r2, prof[-2][1])
            b.add([*t, (x, y, prof[-1][1])], [(i, (i + 1) % len(t), len(t)) for i in range(len(t))], ROOF, 40)
            spike(b, x, y, prof[-1][1] - 0.1, spire - prof[-1][1] + 0.1, 0.12)


def walks(b):
    """The outer wall between the round towers with its covered walk."""
    I = kit.offset(W, -1.1, closed=False)
    at = {
        3: [slit(u, 387.05, 0.16, 0.65) for u in (2.0, 6.5)] + [hole(4.3, 387.0, 0.35, 0.5)],
        4: [slit(u, 387.05, 0.16, 0.65) for u in (2.0, 5.2, 8.4)]
        + [hole(u, 387.0, 0.35, 0.5) for u in (3.6, 6.8, 10.0)],
        0: [
            hole(4.0, 387.0, 0.35, 0.5),
            slit(6.9, 387.05, 0.16, 0.65),
            hole(9.4, 387.0, 0.35, 0.5),
            slit(1.4, 385.4, 0.2, 0.6),
            slit(10.2, 384.95, 0.17, 0.7),
            hole(4.1, 384.6, 0.6, 0.55, shape='round'),
        ],
        1: [
            slit(1.4, 387.0, 0.14, 0.7),
            hole(4.1, 386.75, 2.4, 0.95, depth=0.5),
            slit(2.2, 385.1, 0.2, 0.6),
            slit(5.0, 385.15, 0.2, 0.6),
        ],
    }
    with b.part('outer wall'):
        for i, names in ((0, 'Wd Wdo'), (1, 'Wc Wco'), (3, 'Wb Wbo'), (4, 'Wa Wao')):
            n = names.split()
            house(b, [W[i], W[i + 1], I[i + 1], I[i]], 379.5, n, STONE, {0: at[i]}, {0: first(i, EAST)})
            roof(b, names, under=True)
        house(b, [(11.9, 3.0), (12.7, 2.8), (10.4, 9.8), (9.9, 9.3)], 380.5, ['X'])
        roof(b, 'X')
        for a, c, k in (
            (W[0], W[1], (15.3, -16.4, 13.4, -4.9)),
            (W[1], W[2], (13.4, -4.9, 11.9, 3.2)),
            (W[3], W[4], (10.33, 9.95, 7.4, 18.3)),
            (W[4], W[5], (7.4, 18.3, 1.9, 28.2)),
        ):
            p, q = k[:2], k[2:]
            P, l = b.on_wall(q, p)
            if b.lod == 0:
                bar(b, P, 0, l, 385.0, 385.25, 0, -1.6, WOOD)
                bar(b, P, 0, l, 385.25, 386.2, 0, -0.08, WOOD)
                for i in range(5):
                    s = (l - 0.18) * i / 4
                    b._block(P, s, s + 0.18, 386.2, 387.5, 0, WOOD, back=-0.18)
                    b._block(P, s, s + 0.18, 380.2, 385.0, -0.05, WOOD, back=-0.23)


def bridge(b):
    """The covered wooden bridge on its stone piers."""
    with b.part('bridge'):
        a, c = (22.6, -28.4), (39.0, -23.1)
        P, l = b.on_wall(a, c)
        w = 4.4
        bar(b, P, 0, l, 377.35, 377.8, 0, -w, WOOD)
        roof(b, 'in_ is_ ie', RED, under=True)
        roof(b, 'bn bw be', RED, under=True)
        for u in (2.7, 6.4, 10.0, 13.4):
            for d in (-0.55, -w + 0.55)[: b.pick(2, 1, 1)]:
                x, y, _ = P(u, 0, d)
                with b.at(x, y, 0, turn=17.9):
                    e = lambda r, z: [(-r, -r, z), (r, -r, z), (r, r, z), (-r, r, z)]
                    b.rings([e(0.62, 371.0), e(0.42, 376.7)], SAND) if b.lod < 2 else None
                    if b.lod == 0:
                        b.box(-0.55, -0.55, 376.7, 0.55, 0.55, 377.3, SAND, bottom=True)
        if b.lod == 2:
            return
        for d in (-0.1, -w + 0.22):
            for i in range(b.pick(6, 3, 0)):
                s = (l - 0.2) * i / (b.pick(6, 3, 1) - 1)
                b._block(P, s, s + 0.2, 377.75, 380.5, d, WOOD, back=d - 0.2)
            if b.lod == 0:
                bar(b, P, 0, l, 377.95, 378.25, d - 0.05, d - 0.15, WOOD)
                bar(b, P, 0, l, 378.65, 378.85, d - 0.05, d - 0.15, WOOD)
        bar(b, P, l - 0.5, l + 0.6, 371.0, 377.6, 0.2, -w - 0.2, STONE)
        q = [(27.1, -21.7), (30.7, -20.6), (29.9, -18.1), (26.3, -19.2)]
        b.prism(q, 371.0, 380.0, STONE, top=False)


def courts(b):
    """Floors where swisstopo's ground lies lower than the courts, the raised garden with its wall."""
    with b.part('courts'):
        f = lambda pts: b.face([(x, y, z) for x, y, z in pts], 'paving')
        f([(-15.0, 44.0, 385.75), (-11.0, 36.0, 385.75), (-4.8, 39.4, 385.75), (-10.1, 47.8, 385.75)])
        f(
            [
                (-9.2, -39.0, 378.6),
                (0, -46, 378.6),
                (11.0, -46, 378.6),
                (15.0, -30, 378.6),
                (15.0, -19, 378.6),
                (4, -19, 378.6),
                (0.5, -26, 378.6),
                (-4.0, -30.0, 378.6),
            ]
        )
        f(
            [
                (-16.2, -4.0, 382.05),
                (-8.3, -22.5, 379.95),
                (-6.0, -23.8, 379.7),
                (-5.2, -13.0, 380.45),
                (-8.8, -2.0, 382.05),
            ]
        )
        f([(-6.0, -23.8, 379.7), (-1.8, -27.2, 379.2), (1.0, -21.6, 379.35), (-5.2, -13.0, 380.45)])
        f(
            [
                (5.4, -9.2, 383.6),
                (12.6, -9.2, 381.0),
                (14.5, -5.0, 380.6),
                (11.5, 9.5, 380.6),
                (4.5, 7.0, 384.0),
                (5.4, 3.5, 383.9),
            ]
        )
        f([(4.5, 7.0, 384.0), (11.5, 9.5, 380.7), (8.5, 17.6, 380.3), (1.6, 16.6, 384.05)])
        b.face([(8.5, 17.6, 379), (1.6, 16.6, 379), (1.6, 16.6, 384.05), (8.5, 17.6, 380.3)], STONE)
        b.wall((3.5, 2.5), (1.4, 3.0), 379, 382.88, STONE)
        g = [
            (-9.4, -2.4),
            (-7.6, -6.0),
            (-7.2, -8.8),
            (-5.8, -12.0),
            (-5.0, -15.0),
            (-3.4, -18.2),
            (-2.0, -20.2),
            (-0.2, -22.4),
            (1.3, -21.0),
            (3.5, -17.0),
            (3.5, 2.5),
            (1.4, 3.0),
            (-9.3, -1.3),
        ]
        b.flat(g, 382.88, 'green-roof')
        b.lod or [b.wall(g[i], g[(i + 1) % len(g)], 379, 382.88, STONE) for i in (7, 8, 9, 11, 12)]
        if b.lod < 2:
            for a, c in zip(g[:7], g[1:8]):
                P, l = b.on_wall(a, c)
                bar(b, P, 0, l, 378.8, 383.75, 0.0, -0.4, STONE)
        else:
            for a, c in zip(g[:7:3], g[3:8:3]):
                P, l = b.on_wall(a, c)
                b.face([P(0, 378.8), P(l, 378.8), P(l, 383.2), P(0, 383.2)], STONE)
