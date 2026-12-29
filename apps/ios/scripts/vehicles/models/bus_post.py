"""PostAuto: yellow below, a red line that follows the windows' lower edge, black glass, and white from the roof's edge up; from the Alps to the Mittelland the same."""

from kit import vehicle
from ._bus import Look, bus

YELLOW, RED, WHITE = '#ffcc00', '#e2231a', '#f4f4f1'


def look(**k):
    return Look(**{**dict(base=YELLOW, edge=RED, edge_wide=0.08, cap=WHITE, roof=WHITE, mirrors='#e9eae8'), **k})


@vehicle('bus-post', px=44)
def post(v):
    l = look()
    bus(v, 'solo2', l)
    bus(v, 'artic', l)
    bus(v, 'midi', l)


@vehicle('bus-post-e', px=44)
def electric(v):
    l = look(power='electric')
    bus(v, 'solo2', l)
    bus(v, 'artic', l)
    bus(v, 'long', look())


@vehicle('bus-post-hills', px=40)
def hills(v):
    l = look()
    bus(v, 'mini', l)
    bus(v, 'coach', l)
    bus(v, 'decker', l)
