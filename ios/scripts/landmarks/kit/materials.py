"""The materials of all landmarks. The order is the format: only add at the end.

The drawn map is whitish in light and grey-black in dark mode, and so are the landmarks: no hues there, only the steps between wall, roof,
window and opening, near the tones of the ordinary buildings (walls #EFEDE9 and #343536, roofs #FBFAF8 and #414243). What a building is
made of shows in the third tone, for the satellite map. All are sRGB. `gloss` 0–1 is how much sky a face mirrors, on the satellite map only. `course` > 0 are the horizontal joints of dressed stone or boards every so many metres, drawn by the shader (no triangles)."""
from collections import namedtuple

Material = namedtuple('Material', 'name light dark satellite gloss course what')
_ = Material
MATERIALS = [
    _('plaster',    '#F0EFEC', '#3E3F40', '#DDD9CF', 0.00, 0,    'white or pale plaster'),
    _('bern',       '#EBEAE7', '#3A3B3C', '#B3B29D', 0.00, 0,    'Bernese sandstone, greenish grey'),
    _('bern-rustic','#E6E5E2', '#373839', '#A9A793', 0.00, 0.62, 'the same, dressed in courses (plinths, ground floors)'),
    _('molasse',    '#ECEBE8', '#3B3C3D', '#B9B09C', 0.00, 0,    'yellowish-grey sandstone (Zürich, Lausanne, Fribourg)'),
    _('molasse-rustic', '#E7E6E3', '#38393A', '#ACA38F', 0.00, 0.62, 'the same in courses'),
    _('limestone',  '#EEEDEA', '#3D3E3F', '#CFC6B2', 0.00, 0,    'Jura limestone, warm white'),
    _('limestone-rustic', '#E9E8E5', '#3A3B3C', '#C1B8A4', 0.00, 0.62, 'the same in courses'),
    _('red-stone',  '#E6E5E2', '#373839', '#AD7264', 0.00, 0,    'red sandstone (Basel)'),
    _('granite',    '#E8E7E4', '#38393A', '#A8A8A6', 0.00, 0,    'granite and gneiss, grey'),
    _('rubble',     '#E6E5E2', '#373839', '#A39B8B', 0.00, 0.45, 'rough stone walls of castles and viaducts'),
    _('concrete',   '#EAE9E6', '#3A3B3C', '#BBBAB5', 0.00, 0,    'concrete'),
    _('brick',      '#E5E4E1', '#363738', '#9F6A56', 0.00, 0,    'brick'),
    _('copper',     '#F6F5F2', '#474849', '#7FA997', 0.05, 0,    'copper with green patina'),
    _('copper-brown', '#EAE9E6', '#3E3F40', '#7B675A', 0.08, 0,  'copper still brown'),
    _('tile',       '#F5F4F1', '#454647', '#99695A', 0.00, 0,    'clay tiles, red-brown'),
    _('tile-brown', '#F3F2EF', '#434445', '#7C6458', 0.00, 0,    'old plain tiles, brown'),
    _('slate',      '#F1F0ED', '#424344', '#767B83', 0.05, 0,    'slate'),
    _('zinc',       '#F7F6F3', '#48494A', '#9BA1A6', 0.12, 0,    'zinc, lead and tin roofs'),
    _('gravel',     '#F4F3F0', '#444546', '#B3AFA6', 0.00, 0,    'flat roofs with gravel'),
    _('green-roof', '#F1F0ED', '#414243', '#8B9671', 0.00, 0,    'planted roofs'),
    _('glass',      '#BBBBBE', '#232425', '#5E707D', 0.55, 0,    'windows'),
    _('glass-green', '#BBBBBE', '#232425', '#58807A', 0.55, 0,   'greenish glass of towers (Prime Tower)'),
    _('glass-roof', '#DADADD', '#2F3031', '#8FA5B0', 0.45, 0,    'glazed roofs and halls'),
    _('steel',      '#D6D5D2', '#303132', '#7D8388', 0.20, 0,    'steel'),
    _('white-metal', '#F4F3F0', '#424344', '#E2E3E3', 0.10, 0,   'white panels (Roche towers)'),
    _('aluminium',  '#E8E7E4', '#3A3B3C', '#B4B9BC', 0.25, 0,    'aluminium panels'),
    _('gold',       '#F2F1EE', '#4A4B4C', '#CDA443', 0.35, 0,    'gilding'),
    _('bronze',     '#D8D7D4', '#323334', '#6B6249', 0.12, 0,    'bronze: statues, doors'),
    _('wood',       '#E2E1DE', '#363738', '#8B7055', 0.00, 0,    'wood'),
    _('wood-dark',  '#DCDBD8', '#323334', '#665343', 0.00, 0,    'old dark wood'),
    _('window-frame', '#F2F1EE', '#424344', '#DEDAD0', 0.00, 0,  'white window bars'),
    _('clock',      '#FAF9F6', '#5A5B5C', '#EFECE2', 0.00, 0,    'white dials'),
    _('dark',       '#98989B', '#191A1B', '#3F4347', 0.00, 0,    'openings without glass, louvres, shade'),
    _('red',        '#E0DFDC', '#404142', '#C93A31', 0.00, 0,    'flags, signs'),
    _('paving',     '#EEEDEA', '#363738', '#C4C0B7', 0.00, 0,    'terraces, stairs, forecourts'),
    _('snow',       '#FCFBF8', '#505152', '#FBFCFD', 0.00, 0,    'snow and ice by mountain-top buildings'),
    _('blue-roof',  '#F4F3F0', '#444546', '#647F9B', 0.10, 0,    'painted blue'),
    _('black',      '#A4A4A7', '#1C1D1E', '#2E3033', 0.10, 0,    'black panels and dials'),
]
INDEX = {m.name: i for i, m in enumerate(MATERIALS)}


def rgb(h):
    return tuple(int(h[i:i + 2], 16) for i in (1, 3, 5))
