"""The app's file of a vehicle, `<id>.svm` (read by `World/Model/VehicleModel.swift`), and its pictures.

`SVM2`, the length of the head (u32), the head (JSON), then what it names: each page (LZMA, as an xz stream), all shapes in one piece (deflate) and the pictures from above (PNG). A corner is 16 bytes: x (from the car's middle), y, z in
millimetres (3 × i16), material and openness (2 × u8), normal (3 × i8, 127 = 1), which axle it turns about to stay level (u8; 0: none), then either u and v in the page (2 × u16) or red, green, blue and gloss (4 × u8).
Pages are ASTC 6 × 6 with all their smaller levels, alpha: how much of it is glass. `top`: the car from above, a PNG (`top.py`)."""

import json, lzma, struct, zlib
import numpy as np
from .shape import Mesh
from . import top

PAGE, BLOCK = 1024, 6


def _shrink(a):
    """Half the size, colours weighted alike (in light, not in its code)."""
    f = a.astype(np.float32)
    f[..., :3] = (f[..., :3] / 255) ** 2.2
    f = (f[0::2, 0::2] + f[1::2, 0::2] + f[0::2, 1::2] + f[1::2, 1::2]) / 4
    f[..., :3] = f[..., :3] ** (1 / 2.2) * 255
    return np.clip(np.round(f), 0, 255).astype(np.uint8)


def compress(page, quality=60.0):
    """All levels of a page down to 8 × 8, one after the other."""
    import astc_encoder as A

    c = A.ASTCConfig(
        A.ASTCProfile.LDR,
        BLOCK,
        BLOCK,
        1,
        quality,
        A.ASTCConfigFlags.USE_PERCEPTUAL if hasattr(A.ASTCConfigFlags, 'USE_PERCEPTUAL') else A.ASTCConfigFlags(0),
    )
    out, sizes = [], []
    ctx = A.ASTCContext(c, 4) if _threads(A) else A.ASTCContext(c)
    while page.shape[0] >= 8:
        h, w = page.shape[:2]
        raw = ctx.compress(A.ASTCImage(A.ASTCType.U8, w, h, 1, page.tobytes()), A.ASTCSwizzle.from_str('RGBA'))
        assert len(raw) == ((w + BLOCK - 1) // BLOCK) * ((h + BLOCK - 1) // BLOCK) * 16
        out.append(raw)
        sizes.append(len(raw))
        page = _shrink(page)
    return b''.join(out), sizes


def _threads(A):
    try:
        A.ASTCContext(A.ASTCConfig(A.ASTCProfile.LDR, 6, 6), 4)
        return True
    except TypeError:
        return False


def pack(cars, page=PAGE, pad=4):
    """Puts the canvases onto pages, all of one car on one page. -> (pages as arrays, {(car, face): (page, x, y, w, h)})"""
    pages, places, state = [], {}, []
    for c in sorted(cars, key=lambda c: -c.length):
        faces = {'side': c.side, 'roof': c.roof}
        if c.left.touched:
            faces['left'] = c.left
        if c.front.touched:
            faces['front'] = c.front
        if c.rear.touched:
            faces['rear'] = c.rear
        pics = {k: v.pixels() for k, v in faces.items()}
        for i in range(len(state) + 1):
            if i == len(state):
                state.append([])
                pages.append(np.zeros((page, page, 4), np.uint8))
            shelves = [list(s) for s in state[i]]
            spots = {}
            for k, a in sorted(pics.items(), key=lambda q: (-q[1].shape[0], -q[1].shape[1])):
                h, w = a.shape[0] + 2 * pad, a.shape[1] + 2 * pad
                if w > page or h > page:
                    raise SystemExit(
                        f'{c.v.id}/{c.name}: {k} takes {w} × {h} pixels, more than a page: give it a smaller px'
                    )
                s = next((s for s in shelves if s[2] + w <= page and h <= s[1] and h >= s[1] * 0.6), None) or next(
                    (s for s in shelves if s[2] + w <= page and h <= s[1]), None
                )
                if not s:
                    y = max((q[0] + q[1] for q in shelves), default=0)
                    if y + h > page:
                        break
                    s = [y, h, 0]
                    shelves.append(s)
                spots[k] = (s[2] + pad, s[0] + pad, a)
                s[2] += w
            if len(spots) == len(pics):
                break
            if i == len(state) - 1 and not state[i]:
                raise SystemExit(f'{c.v.id}/{c.name} does not fit on one page: give it a smaller px')
        state[i] = shelves
        for k, (x, y, a) in spots.items():
            h, w = a.shape[:2]
            pages[i][y - pad : y + h + pad, x - pad : x + w + pad] = np.pad(a, ((pad, pad), (pad, pad), (0, 0)), 'edge')
            places[c.name, k] = (i, x, y, w, h)
    return pages, places


def corners(car, mesh, places, page=PAGE):
    """The mesh as the chip reads it: corners (n × 16 bytes) and their numbers."""
    rows = []
    # (its corners are kept in millimetres from its middle, in 16 bits)
    if car.length > 65:
        raise SystemExit(f'{car.v.id}/{car.name} is {car.length} m long: 65 m at most')
    for i, (P, N, uv, kind, mat, sh) in enumerate(mesh.parts):
        n = len(P)
        r = np.zeros((n, 16), np.uint8)
        q = np.clip(np.round((P - [car.length / 2, 0, 0]) * 1000), -32767, 32767).astype('<i2')
        r[:, 0:6] = q.view(np.uint8).reshape(n, 6)
        r[:, 6] = mat
        r[:, 7] = np.clip(np.round(sh * 255), 0, 255)
        r[:, 8:11] = np.clip(np.round(N * 127), -127, 127).astype(np.int8).view(np.uint8)
        r[:, 11] = mesh.turns.get(i, 0)
        if kind == 'face':
            r[:, 12:16] = (
                (np.clip(np.array([place(car, places, f, p) for f, p in zip(uv, P)]) / page, 0, 1) * 65535)
                .round()
                .astype('<u2')
                .view(np.uint8)
                .reshape(n, 4)
            )
        else:
            r[:, 12:16] = np.clip(np.round(uv), 0, 255)
        rows.append(r)
    all_ = np.concatenate(rows)
    keys, first, number = np.unique(all_, axis=0, return_index=True, return_inverse=True)
    order = np.argsort(first)
    rank = np.empty(len(order), int)
    rank[order] = np.arange(len(order))
    return keys[order], rank[number.ravel()].astype(np.uint32)


def place(car, places, face, p):
    """Where a point of the car is in its page, pixels. A face nobody painted takes the neighbour's."""
    x, y, z = p
    L, w = car.length, car.width / 2
    if face == 'left' and (car.name, 'left') not in places:
        face = 'side'
    if face == 'front' and (car.name, 'front') not in places:
        face, x = 'side', L
    if face == 'rear' and (car.name, 'rear') not in places:
        face, x = 'side', 0
    _, px, py, pw, ph = places[car.name, face]
    u, v = {
        'side': (x / L, (z - car.z0) / (car.height - car.z0)),
        'left': (x / L, (z - car.z0) / (car.height - car.z0)),
        'front': ((y + w) / (2 * w), (z - car.z0) / (car.height - car.z0)),
        'rear': ((w - y) / (2 * w), (z - car.z0) / (car.height - car.z0)),
        'roof': (x / L, (y + w) / (2 * w)),
    }[face]
    return px + min(max(u, 0), 1) * pw, py + (1 - min(max(v, 0), 1)) * ph


def order(tri):
    """The triangles as they are: the chip's own order is good enough for so few."""
    return tri


def lined(V, I):
    """A level as it packs best, half as large as it is otherwise: of each corner how it differs from the one before (in its eight 16-bit words), of each number how far it is below the highest
    so far; and then the first byte of all of them, the second of all, and so on."""
    w = V.reshape(-1, 16).view('<u2')
    d = np.diff(w, axis=0, prepend=np.zeros((1, 8), '<u2')).astype('<u2')
    I = I.astype(np.int64)
    high = np.maximum.accumulate(np.concatenate([[0], I[:-1]]))
    n = ((high - I) & 0xFFFF).astype('<u2')
    return d.view(np.uint8).reshape(-1, 16).T.tobytes() + n.view(np.uint8).reshape(-1, 2).T.tobytes()


class File:
    """What a vehicle's file is put together from."""

    def __init__(self, id):
        self.head = {'id': id, 'pages': [], 'cars': []}
        self.blobs, self.shapes, self.at = [], [], 0

    def put(self, raw, packed=None):
        d = raw if packed is None else packed
        self.blobs.append(d)
        r = [self.at, len(d), len(raw)]
        self.at += len(d)
        return r

    def page(self, raw, sizes):
        """(LZMA makes it a fifth smaller than deflate; unpacking one takes about a millisecond more. For the shapes it is not worth that: in columns deflate does nearly as well.)"""
        x = lzma.compress(
            raw,
            lzma.FORMAT_XZ,
            lzma.CHECK_CRC32,
            filters=[{'id': lzma.FILTER_LZMA2, 'preset': 9, 'dict_size': 1 << 20, 'lc': 0, 'lp': 4, 'pb': 4}],
        )
        self.head['pages'].append({'data': self.put(raw, x), 'levels': sizes})

    def level(self, V, I):
        assert len(V) < 65536
        self.shapes.append(lined(V, I))
        return {'corners': len(V), 'numbers': len(I)}

    def save(self, path):
        raw = b''.join(self.shapes)
        z = zlib.compressobj(9, zlib.DEFLATED, -15)
        self.head['shapes'] = self.put(raw, z.compress(raw) + z.flush())
        h = json.dumps(self.head, separators=(',', ':')).encode()
        h += b' ' * (-(8 + len(h)) % 16)
        path.write_bytes(b'SVM2' + struct.pack('<I', len(h)) + h + b''.join(self.blobs))


def write(v, path, quality=60.0):
    pages, places = pack(v.cars)
    f = File(v.id)
    for p in pages:
        f.page(*compress(p, quality))
    note = []
    for c in v.cars:
        pg = places[c.name, 'side'][0]
        lods = []
        for m in c.mesh:
            lods.append(f.level(*corners(c, m, places)))
        rect = lambda f: (
            [round(q / PAGE, 6) for q in (lambda s: (s[1], s[2], s[1] + s[3], s[2] + s[4]))(places[c.name, f])]
            if (c.name, f) in places
            else None
        )
        j = c.join
        join = (
            [0, 0, 0]
            if j is False
            else list(j)
            if j
            else [min(1.5, c.width * 0.55), c.z0 + 0.5, min(c.height - 0.5, 3.45)]
        )
        if len(c.turns) > 4 or len({z for _, z in c.turns}) > 1:
            raise SystemExit(f'{v.id}/{c.name}: four axles at most, all at the same height')
        more = {'turns': {'x': [round(x - c.length / 2, 3) for x, _ in c.turns], 'z': c.turns[0][1]}} if c.turns else {}
        f.head['cars'].append(
            {
                **more,
                'bogies': c.bogies,
                'shared': c.shared,
                'name': c.name,
                'length': round(c.length, 3),
                'width': round(c.width, 3),
                'height': round(c.height, 3),
                'floor': round(c.z0, 3),
                'lean': round(c.lean, 3),
                'cabs': [bool(c.tail), bool(c.nose)],
                'page': pg,
                'join': [round(q, 3) for q in join],
                'faces': {k: r for k in ('side', 'left', 'front', 'rear', 'roof') if (r := rect(k))},
                'doors': c.doors,
                'lods': lods,
                'tone': top.tone(c),
                'top': f.put(top.picture(c, c.mesh[0], pages, places, place)),
            }
        )
        note.append((c.name, [l['numbers'] // 3 for l in lods]))
    f.save(path)
    return pages, note
