"""The materials of all landmarks. The order is the format: only add at the end.

The drawn map is whitish in light and grey-black in dark mode, and so are the landmarks: no hues there, only the steps between wall, roof,
window and opening. The light tones are neutral greys like those of the ordinary buildings beside them (WorldLook: walls #E5E5E5 and #303234, roofs
#FFFFFF and #3C3E40); only windows, doors and openings are a little cooler. What a building is
made of shows in the third tone, for the satellite map. All are sRGB. `gloss` 0–1 is how much sky a face mirrors, on the satellite map only. `course` would be the horizontal joints of
dressed stone, drawn by the shader; it is 0 everywhere: no drawn lines on buildings, surfaces are calm."""
from collections import namedtuple

Material = namedtuple('Material', 'name light dark satellite gloss course what')
_ = Material
MATERIALS = [
    _('plaster',    '#F0F0F0', '#444546', '#DDD9CF', 0.00, 0,    'white or pale plaster'),
    _('bern',       '#EEEEEE', '#424344', '#B3B29D', 0.00, 0,    'Bernese sandstone, greenish grey'),
    _('bern-rustic','#EBEBEB', '#3F4041', '#A9A793', 0.00, 0,    'the same, dressed in courses (plinths, ground floors)'),
    _('molasse',    '#EEEEEE', '#434445', '#B9B09C', 0.00, 0,    'yellowish-grey sandstone (Zürich, Lausanne, Fribourg)'),
    _('molasse-rustic', '#EBEBEB', '#404142', '#ACA38F', 0.00, 0,    'the same in courses'),
    _('limestone',  '#EFEFEF', '#454647', '#CFC6B2', 0.00, 0,    'Jura limestone, warm white'),
    _('limestone-rustic', '#ECECEC', '#424344', '#C1B8A4', 0.00, 0,    'the same in courses'),
    _('red-stone',  '#EBEBEB', '#3F4041', '#AD7264', 0.00, 0,    'red sandstone (Basel)'),
    _('granite',    '#ECECEC', '#404142', '#A8A8A6', 0.00, 0,    'granite and gneiss, grey'),
    _('rubble',     '#EAEAEA', '#3F4041', '#A39B8B', 0.00, 0,    'rough stone walls of castles and viaducts'),
    _('concrete',   '#EDEDED', '#424344', '#BBBAB5', 0.00, 0,    'concrete'),
    _('brick',      '#EAEAEA', '#3E3F40', '#9F6A56', 0.00, 0,    'brick'),
    _('copper',     '#FFFFFF', '#474849', '#7FA997', 0.05, 0,    'copper with green patina'),
    _('copper-brown', '#F1F1F1', '#444546', '#7B675A', 0.08, 0,  'copper still brown'),
    _('tile',       '#FFFFFF', '#454647', '#99695A', 0.00, 0,    'clay tiles, red-brown'),
    _('tile-brown', '#FFFFFF', '#464748', '#7C6458', 0.00, 0,    'old plain tiles, brown'),
    _('slate',      '#FFFFFF', '#454647', '#767B83', 0.05, 0,    'slate'),
    _('zinc',       '#FFFFFF', '#48494A', '#9BA1A6', 0.12, 0,    'zinc, lead and tin roofs'),
    _('gravel',     '#FFFFFF', '#444546', '#B3AFA6', 0.00, 0,    'flat roofs with gravel'),
    _('green-roof', '#FFFFFF', '#474849', '#8B9671', 0.00, 0,    'planted roofs'),
    _('glass',      '#BBBBBE', '#323335', '#5E707D', 0.55, 0,    'windows'),
    _('glass-green', '#BBBBBE', '#323335', '#58807A', 0.55, 0,   'greenish glass of towers (Prime Tower)'),
    _('glass-roof', '#DADADD', '#404143', '#8FA5B0', 0.45, 0,    'glazed roofs and halls'),
    _('steel',      '#D5D5D5', '#38393A', '#7D8388', 0.20, 0,    'steel'),
    _('white-metal', '#F5F5F5', '#454647', '#E2E3E3', 0.10, 0,   'white panels (Roche towers)'),
    _('aluminium',  '#EDEDED', '#424344', '#B4B9BC', 0.25, 0,    'aluminium panels'),
    _('gold',       '#F5F5F5', '#4A4B4C', '#CDA443', 0.35, 0,    'gilding'),
    _('bronze',     '#D7D7D7', '#3A3B3C', '#6B6249', 0.12, 0,    'bronze: statues, doors'),
    _('wood',       '#E7E7E7', '#3E3F40', '#8B7055', 0.00, 0,    'wood'),
    _('wood-dark',  '#E1E1E1', '#3A3B3C', '#665343', 0.00, 0,    'old dark wood'),
    _('window-frame', '#F3F3F3', '#454647', '#DEDAD0', 0.00, 0,  'white window bars'),
    _('clock',      '#FFFFFF', '#5A5B5C', '#EFECE2', 0.00, 0,    'white dials'),
    _('dark',       '#98989B', '#242526', '#3F4347', 0.00, 0,    'openings without glass, louvres, shade'),
    _('red',        '#DFDFDF', '#464748', '#C93A31', 0.00, 0,    'flags, signs'),
    _('paving',     '#F1F1F1', '#3E3F40', '#C4C0B7', 0.00, 0,    'terraces, stairs, forecourts'),
    _('snow',       '#FFFFFF', '#505152', '#FBFCFD', 0.00, 0,    'snow and ice by mountain-top buildings'),
    _('blue-roof',  '#FFFFFF', '#444546', '#647F9B', 0.10, 0,    'painted blue'),
    _('black',      '#A4A4A7', '#292A2C', '#2E3033', 0.10, 0,    'black panels and dials'),
    _('door',       '#C4C4C6', '#323335', '#6B4F3A', 0.05, 0,    'doors and gates of dark wood'),
    _('glass-wall', '#EBEBEB', '#404142', '#58807A', 0.55, 0,    'a façade that is glass all over: a wall in the drawn map, one step darker than plaster; greenish glass on the satellite map (Prime Tower)'),
    # What runs over a bridge, so that it goes on at its ends as the ground's picture has it on the land. On the drawn map the app paints these with the tones all bridges have (`wayTone` in WorldShaders, `LandmarkIndex.ways`);
    # the two here are for the kit's own pictures. 'road' and 'motorway' have a tone of kit.bridge.PAINT.
    _('road',       '#DBDBDB', '#303030', '#8E8D8A', 0.00, 0,    'a road on a bridge'),
    _('motorway',   '#DBDBDB', '#3A3A3A', '#858482', 0.00, 0,    'a motorway on a bridge'),
    _('road-edge',  '#D5D5D5', '#111111', '#A9A8A4', 0.00, 0,    'the fine line along a road'),
    _('ballast',    '#CECECE', '#262626', '#8F877C', 0.00, 0,    'the bed of a railway'),
    _('rail',       '#A9A9A9', '#919191', '#6E6862', 0.00, 0,    'rails'),
    _('motorway-edge', '#C2C2C2', '#111111', '#A9A8A4', 0.00, 0, 'the fine line along a motorway'),
    _('rail-in-road', '#B3B3B3', '#777777', '#77736E', 0.00, 0,  'rails that lie in a road: a tram\'s'),
]
INDEX = {m.name: i for i, m in enumerate(MATERIALS)}


def rgb(h):
    return tuple(int(h[i:i + 2], 16) for i in (1, 3, 5))
