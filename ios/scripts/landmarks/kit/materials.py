"""The materials of all landmarks: few, true in hue, calm in strength. The order is the format: only add at the end.

Tones are sRGB for the normal map in light and in dark mode, and for the satellite map (nearer to a photo's). `gloss` 0–1 is how much sky a
face mirrors. `course` > 0 are the horizontal joints of dressed stone or boards every so many metres, drawn by the shader (no triangles)."""
from collections import namedtuple

Material = namedtuple('Material', 'name light dark satellite gloss course what')
_ = Material
MATERIALS = [
    _('plaster',    '#EFEDE7', '#6C6D6D', '#DDD9CF', 0.00, 0,    'white or pale plaster'),
    _('bern',       '#D5D3C2', '#63665B', '#B3B29D', 0.00, 0,    'Bernese sandstone, greenish grey'),
    _('bern-rustic','#CECBB9', '#5C5F54', '#A9A793', 0.00, 0.62, 'the same, dressed in courses (plinths, ground floors)'),
    _('molasse',    '#DCD4C2', '#66625A', '#B9B09C', 0.00, 0,    'yellowish-grey sandstone (Zürich, Lausanne, Fribourg)'),
    _('molasse-rustic', '#D4CBB8', '#5E5B53', '#ACA38F', 0.00, 0.62, 'the same in courses'),
    _('limestone',  '#E3DDCF', '#6F6B62', '#CFC6B2', 0.00, 0,    'Jura limestone, warm white'),
    _('limestone-rustic', '#D8D2C3', '#67635B', '#C1B8A4', 0.00, 0.62, 'the same in courses'),
    _('red-stone',  '#C99A8B', '#6B4A42', '#AD7264', 0.00, 0,    'red sandstone (Basel)'),
    _('granite',    '#C6C7C7', '#595B5D', '#A8A8A6', 0.00, 0,    'granite and gneiss, grey'),
    _('rubble',     '#C4BEB1', '#58554E', '#A39B8B', 0.00, 0.45, 'rough stone walls of castles and viaducts'),
    _('concrete',   '#D6D6D3', '#626364', '#BBBAB5', 0.00, 0,    'concrete'),
    _('brick',      '#BE8E7C', '#63463C', '#9F6A56', 0.00, 0,    'brick'),
    _('copper',     '#A3C4B4', '#45635A', '#7FA997', 0.05, 0,    'copper with green patina'),
    _('copper-brown', '#A08D80', '#4A403A', '#7B675A', 0.08, 0,  'copper still brown'),
    _('tile',       '#BF9381', '#5E453B', '#99695A', 0.00, 0,    'clay tiles, red-brown'),
    _('tile-brown', '#A48D81', '#4F433D', '#7C6458', 0.00, 0,    'old plain tiles, brown'),
    _('slate',      '#A2A7AE', '#42464C', '#767B83', 0.05, 0,    'slate'),
    _('zinc',       '#BFC4C8', '#4F5458', '#9BA1A6', 0.12, 0,    'zinc, lead and tin roofs'),
    _('gravel',     '#D3D1CB', '#53534F', '#B3AFA6', 0.00, 0,    'flat roofs with gravel'),
    _('green-roof', '#C3CBB2', '#4A5243', '#8B9671', 0.00, 0,    'planted roofs'),
    _('glass',      '#8FA1AD', '#2F3B44', '#5E707D', 0.55, 0,    'windows'),
    _('glass-green', '#8FB0A8', '#2C423E', '#58807A', 0.55, 0,   'greenish glass of towers (Prime Tower)'),
    _('glass-roof', '#B9CBD3', '#42525B', '#8FA5B0', 0.45, 0,    'glazed roofs and halls'),
    _('steel',      '#9FA5AA', '#4A4F54', '#7D8388', 0.20, 0,    'steel'),
    _('white-metal', '#F1F2F2', '#74777A', '#E2E3E3', 0.10, 0,   'white panels (Roche towers)'),
    _('aluminium',  '#CFD3D6', '#5D6266', '#B4B9BC', 0.25, 0,    'aluminium panels'),
    _('gold',       '#DDBB62', '#A98A3E', '#CDA443', 0.35, 0,    'gilding'),
    _('bronze',     '#8C8268', '#4B4637', '#6B6249', 0.12, 0,    'bronze: statues, doors'),
    _('wood',       '#B39A7E', '#574A3C', '#8B7055', 0.00, 0,    'wood'),
    _('wood-dark',  '#8F7B69', '#453A31', '#665343', 0.00, 0,    'old dark wood'),
    _('window-frame', '#EDEBE4', '#77797A', '#DEDAD0', 0.00, 0,  'white window bars'),
    _('clock',      '#F4F2EA', '#B9B8B2', '#EFECE2', 0.00, 0,    'white dials'),
    _('dark',       '#5E6266', '#26292C', '#3F4347', 0.00, 0,    'openings without glass, louvres, shade'),
    _('red',        '#D2453C', '#A8382F', '#C93A31', 0.00, 0,    'flags, signs'),
    _('paving',     '#DEDCD6', '#4B4C4C', '#C4C0B7', 0.00, 0,    'terraces, stairs, forecourts'),
    _('snow',       '#F7F9FB', '#8D949A', '#FBFCFD', 0.00, 0,    'snow and ice by mountain-top buildings'),
    _('blue-roof',  '#8FA6BE', '#3E4C5B', '#647F9B', 0.10, 0,    'painted blue'),
    _('black',      '#4A4C4F', '#1F2123', '#2E3033', 0.10, 0,    'black panels and dials'),
]
INDEX = {m.name: i for i, m in enumerate(MATERIALS)}


def rgb(h):
    return tuple(int(h[i:i + 2], 16) for i in (1, 3, 5))
