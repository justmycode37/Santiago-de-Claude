"""Offline geometry regression tests. Run with the exterior builder's Python environment."""
import unittest
from unittest.mock import patch

import numpy as np
import build_station_exteriors as builder


def rectangle(x, y, width, depth):
    return [[x, y], [x + width, y], [x + width, y + depth], [x, y + depth]]


def build(rings, roof, *, kind='Flugdach', height=None, tracks=(), structures=()):
    station = dict(key='fixture', origin=[0, 0], footprint=rings, doors=[], tracks=tracks, structures=structures)
    xyz = np.array([[x / 111320, y / 110540, 104] for x, y in roof])
    item = dict(id='one', kind=kind, height=height, egid=None, ecef=xyz,
                faces=np.array([[0, 1, 2], [0, 2, 3], [2, 1, 0], [3, 2, 0]]))
    with patch.object(builder, 'leaves', return_value=['tile']), patch.object(builder, 'buildings', return_value=[item]), \
         patch.object(builder, 'geodetic', side_effect=lambda coords: coords.T):
        return builder.exterior(station, lambda _: b'')


class StationExteriors(unittest.TestCase):
    def test_platform_crosses_roof_without_containing_a_corner(self):
        roof = build([[rectangle(2, -3, 5, 18)]], rectangle(0, 0, 10, 10))
        mesh, = roof['meshes']
        self.assertEqual(mesh['kind'], 'canopy')
        self.assertEqual(len(mesh['indices']), 6)
        self.assertEqual(set(mesh['positions'][2::3]), {34})

    def test_roof_in_courtyard_is_excluded(self):
        self.assertIsNone(build([[rectangle(-20, -20, 60, 60), rectangle(-1, -1, 13, 13)]],
                                rectangle(0, 0, 10, 10)))

    def test_small_shelter_overhanging_trackside_kerb(self):
        kerb = [[rectangle(0, 0, 15, 2)]]
        roof = rectangle(1, 1.8, 12, 2)
        self.assertIsNotNone(build(kerb, roof, tracks=[[[0, -3], [15, -3]]]))
        self.assertIsNone(build(kerb, roof, tracks=[[[0, -30], [15, -30]]]))
        # At a mapped full-width platform, the adjacent forecourt has its own shelters.
        self.assertIsNone(build([[rectangle(0, -8, 15, 10)]], roof, tracks=[[[0, -3], [15, -3]]]))

    def test_tagged_platform_roof_attached_to_station_building(self):
        part = [rectangle(0, 0, 3, 10)]
        roof = build([part], rectangle(0, 0, 10, 10), kind='Gebaeude Einzelhaus', height=10, structures=[part])
        self.assertEqual(roof['ground'], 94)
        self.assertEqual(set(roof['meshes'][0]['positions'][2::3]), {100})


if __name__ == '__main__':
    unittest.main()
