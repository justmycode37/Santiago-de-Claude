"""python3 -m unittest discover -s apps/ios/scripts -p 'test_make_*.py' — without a network."""

import importlib.util, json, pathlib, tempfile, unittest

spec = importlib.util.spec_from_file_location("overview", pathlib.Path(__file__).with_name("make-land-overview.py"))
overview = importlib.util.module_from_spec(spec)
spec.loader.exec_module(overview)


class Service:
    """swisstopo's service, with every tile of a level but `none`."""

    def __init__(self, day="20270101", none=(), refuses=None):
        self.day, self.none, self.refuses, self.asked = day, set(none), refuses, []

    def __call__(self, url):
        path = url.removeprefix(overview.ROOT + "/")
        self.asked.append(path)
        if path == "layer.json":
            return json.dumps({"tiles": [self.day + "/{z}/{x}/{y}.terrain?v={version}"], "version": "1.5.0"}).encode()
        if self.refuses is not None and len(self.asked) > self.refuses:
            return None
        if path == f"{self.day}/layer.json":
            return b"{}"
        tile = path.removeprefix(self.day + "/").removesuffix(".terrain?v=1.5.0")
        return None if not path.startswith(self.day) or tile in self.none else b"tile " + tile.encode()


class OverviewTest(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)
        self.out, self.cache = pathlib.Path(self.folder.name) / "out.bin", pathlib.Path(self.folder.name) / "cache"
        self.out.write_bytes(b"old")
        xs, ys = overview.bounds(6)
        self.all = [f"6/{x}/{y}" for x in xs for y in ys]

    def make(self, service, known):
        overview.make(6, self.cache, self.out, service, 0, {6: known})

    def test_reads_the_day_from_the_service(self):
        s = Service()
        self.make(s, len(self.all))
        self.assertEqual(self.out.read_bytes()[:4], b"SNLO")
        self.assertIn(f"20270101/{self.all[0]}.terrain?v=1.5.0", s.asked)

    def test_a_tile_that_is_not_there_is_left_out_and_not_kept(self):
        self.make(Service(none=self.all[:1]), len(self.all) - 1)
        self.assertEqual(int.from_bytes(self.out.read_bytes()[4:8], "little"), len(self.all) - 1)
        self.assertEqual(len(list(self.cache.iterdir())), len(self.all) - 1)
        self.make(Service(), len(self.all))
        self.assertEqual(int.from_bytes(self.out.read_bytes()[4:8], "little"), len(self.all))

    def test_a_service_that_refuses_leaves_the_old_file(self):
        with self.assertRaises(SystemExit):
            self.make(Service(refuses=2), 1)
        self.assertEqual(self.out.read_bytes(), b"old")
        self.assertTrue(all(f.stat().st_size for f in self.cache.iterdir()))

    def test_fewer_tiles_than_known_leave_the_old_file(self):
        with self.assertRaises(SystemExit):
            self.make(Service(none=self.all[:1]), len(self.all))
        self.assertEqual(self.out.read_bytes(), b"old")

    def test_an_empty_file_of_an_older_cache_is_asked_again(self):
        self.cache.mkdir()
        (self.cache / ("20270101-1.5.0-" + self.all[0].replace("/", "-"))).write_bytes(b"")
        self.make(Service(), len(self.all))


if __name__ == "__main__":
    unittest.main()
