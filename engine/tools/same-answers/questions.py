"""The questions: made up from a seed, of every type that the apps ask, all over the country and its edges. What builds on
an answer (the next page, a trip, held rides) builds on the old engine's, and goes to both."""

import datetime as dt, random, re, struct, sys, zoneinfo
from pathlib import Path

HERE = Path(__file__).resolve()
sys.path.insert(0, str(HERE.parents[1]))
from kante_client import pb  # noqa: E402

ZURICH = zoneinfo.ZoneInfo('Europe/Zurich')
TOWNS = re.findall(r"^  '(.+)',$", (HERE.parents[2] / 'client/cases.mjs').read_text(encoding='utf-8'), re.M)
PLACES = {
    'city': TOWNS[:10]
    + ['Zürich, Paradeplatz', 'Bern, Bärenplatz', 'Basel, Marktplatz', 'Zürich Oerlikon', 'Lausanne-Flon'],
    'town': TOWNS[10:],
    'country': [
        *('Guarda, cumün', 'Trub, Dorf', 'Eggiwil, Dorf', 'Les Ponts-de-Martel', 'Wassen UR, Post', 'Schangnau, Post'),
        *('Rüeggisberg, Post', 'Le Brassus', 'Saignelégier', 'Sumiswald', 'Willisau', 'Einsiedeln', 'Elm, Station'),
        *(
            'Soglio, Villaggio',
            'Fusio, Paese',
            'Bosco/Gurin',
            'Moudon',
            'Romont FR',
            'Vals, Post',
            'Santa Maria Val Müstair',
        ),
    ],
    'mountain': [
        *('Jungfraujoch', 'Gornergrat', 'Rigi Kulm', 'Pilatus Kulm', 'Mürren', 'Kleine Scheidegg', 'Schynige Platte'),
        *('Furka', 'Oberalppass', 'Zermatt', 'Saas-Fee', 'Arosa', 'Rochers-de-Naye', 'Grimsel Passhöhe'),
        *('Ospizio Bernina', 'Grand-St-Bernard', 'Klausen Passhöhe', 'Brienzer Rothorn', 'Monte Generoso Vetta'),
    ],
    'boat': [
        *('Luzern Bahnhofquai', 'Vitznau (See)', 'Weggis (See)', 'Brienz (See)', 'Thun (See)', 'Spiez (See)'),
        *('Romanshorn (See)', 'Rapperswil (See)', 'Zürich Bürkliplatz (See)', 'Lausanne-Ouchy (lac)', 'Rütli (See)'),
        *('Beckenried (See)', 'Ascona (lago)', 'Erlach (See)', 'Neuchâtel (lac)', 'Evian-les-Bains (lac)', 'Meersburg'),
    ],
    'cableway': [
        *('Bettmeralp', 'Riederalp', 'Schilthorn', 'Gimmelwald', 'Stoos', 'Braunwald', 'Titlis', 'Säntis', 'Schwägalp'),
        *(
            'Männlichen',
            'Grindelwald First',
            'Belalp',
            'Weissenstein',
            'Melchsee-Frutt',
            'Cardada',
            'Engelberg Trübsee',
        ),
    ],
    'border': [
        *('Basel Bad Bf', 'Konstanz', 'Domodossola', 'Tirano', 'Chiasso', 'Vallorbe', 'Buchs SG', 'St. Margrethen'),
        *('Annemasse', 'Vaduz, Post', 'Feldkirch', 'Como S. Giovanni', 'Waldshut', 'Delle', 'Martina, cunfin'),
        *('Milano Centrale', 'Singen (Hohentwiel)', 'Mulhouse Ville'),
    ],
}
KINDS = {'city': 25, 'town': 20, 'country': 18, 'mountain': 11, 'boat': 9, 'cableway': 9, 'border': 8}
PLACES_ASKED = 5  # of each kind, for each part of the run
STATION = pb.PLACE_KIND_STATION
# The question's type: how often. (What builds on an answer comes with it.)
TYPES = {
    'plan': 20, 'near': 6, 'arrive by': 7, 'via': 8, 'modes': 6, 'speed': 6, 'step-free': 7, 'few stairs': 6, 'options': 8,
    'less outside': 6, 'same place': 3, 'walk': 9, 'reach': 6, 'departures': 8, 'reverse': 7, 'search': 9, 'vehicles': 6,
    'due': 5, 'identify': 4, 'match': 4, 'invalid': 14, 'fresh, kept': 3,
}  # fmt: skip
CACHED = {
    'Plan': 'CachedPlan', 'PlanWalk': 'CachedWalk', 'Vehicles': 'CachedVehicles', 'Refresh': 'CachedRefresh', 'Due': 'CachedDue',
    'Match': 'CachedMatch', 'GetTrip': 'CachedGetTrip', 'Departures': 'CachedDepartures', 'Identify': 'CachedIdentify',
    'Reverse': 'CachedReverse',
}  # fmt: skip
ANSWERS = {m.name: getattr(pb, m.output_type.name) for m in pb.DESCRIPTOR.services_by_name['Engine'].methods}
ASKS = {m.name: getattr(pb, m.input_type.name) for m in pb.DESCRIPTOR.services_by_name['Engine'].methods}


def unix(day, hours):
    return int(dt.datetime.combine(day, dt.time(), ZURICH).timestamp()) + int(hours * 3600)


class Questions:
    """`both(type, method, request, mode)` asks the two and gives what the old one said, read (or None)."""

    def __init__(self, seed, about, both, look, is_client, is_live):
        self.r, self.both, self.look, self.is_client, self.is_live = random.Random(seed), both, look, is_client, is_live
        self.day, self.first, self.last = (dt.date.fromisoformat(about[k]) for k in ('day', 'from', 'to'))
        self.places, self.trips, self.quays, self.held, self.lines = {}, [], [], [], []
        for kind, names in PLACES.items():
            found = [self.station(q) for q in self.r.sample(names, min(PLACES_ASKED, len(names)))]
            self.places[kind] = [p for p in found if p] or list(self.places['city'])

    def station(self, name):
        said = self.look('Search', pb.SearchRequest(q=name, limit=8))
        return next((p for p in said.results if p.kind == STATION), None) if said else None

    # ---- what they are made of

    def chance(self, p):
        return self.r.random() < p

    def some(self):
        return self.r.choice(self.places[self.r.choices(list(KINDS), KINDS.values())[0]])

    def beside(self, pos, metres):
        a, b = (self.r.uniform(-1, 1) * metres for _ in 'ab')
        return pb.Coord(lat_e7=pos.lat_e7 + int(a * 90), lon_e7=pos.lon_e7 + int(b * 132))

    def place(self, station=None, metres=1500):
        s = station or self.some()
        if self.chance(0.4):
            return pb.PlaceRef(id=s.id)
        if self.quays and self.chance(0.05):
            return pb.PlaceRef(quay=self.r.choice(self.quays))
        ref = pb.PlaceRef(pos=self.beside(s.pos, metres), exact=self.chance(0.15))
        if self.chance(0.4):
            ref.name = self.r.choice(['Home', 'Work', 'A place'])
        if self.chance(0.1):
            ref.heading = self.r.uniform(0, 360)
        return ref

    def time(self):
        r, days = self.r, lambda n: dt.timedelta(days=n)
        if self.is_live and self.chance(0.75):
            return unix(self.day, r.uniform(8.5, 23.5))
        kind = r.choices(['day', 'night', 'edge', 'clocks', 'far'], [58, 17, 9, 5, 11])[0]
        if kind == 'day':
            return unix(self.day + days(r.randrange(14)), r.uniform(5, 22))
        if kind == 'night':
            return unix(self.day + days(r.randrange(14)), r.uniform(22.5, 28.5))
        if kind == 'edge':
            return unix(r.choice([self.first, self.last]) + days(r.randint(-2, 2)), r.uniform(0, 27))
        if kind == 'clocks':  # the nights in which they are changed
            year = self.day.year + (self.day.month > 10)
            sunday = max(d for i in range(7) if (d := dt.date(year, r.choice([3, 10]), 31) - days(i)).weekday() == 6)
            return unix(sunday, r.uniform(-1, 5))
        return unix(self.first + days(r.randrange((self.last - self.first).days)), r.uniform(4, 25))

    def options(self, kind):
        r, o = self.r, pb.PlanOptions()
        if kind == 'step-free':
            o.stairs, o.escalators, o.wheelchair = pb.STAIRS_NEVER, False, self.chance(0.4)
        elif kind == 'few stairs':
            o.stairs, o.escalators = pb.STAIRS_AVOID, self.chance(0.6)
        elif kind == 'speed':
            o.walk_speed = r.choice([0.5, 0.8, 1.0, 1.306, 1.6, 2.2])
        elif kind == 'modes':
            o.modes.extend(r.sample(range(1, 12), r.choice([1, 2, 4, 7])))
            if self.chance(0.6):
                o.modes.append(pb.MODE_RAIL)
        elif kind == 'options' or self.chance(0.25):
            o.walk_speed, o.stairs, o.escalators = r.choice([0.8, 1.306, 1.6]), r.choice([1, 1, 2, 3]), self.chance(0.9)
            o.hills, o.flatter_changes = r.choice([1, 2, 2, 3]), self.chance(0.7)
            o.transfer_margin_s, o.max_walk_min = r.choice([0, 0, 120, 300]), r.choice([5, 10, 15, 20, 30, 45])
            if self.chance(0.25):
                o.max_transfers = r.choice([0, 1, 2])
        return o

    # ---- asked

    def run(self, n):
        for i in range(n):
            kind = self.r.choices(list(TYPES), TYPES.values())[0]
            if self.is_live and i % 5 == 4 and self.held:
                self.refresh()
            yield i
            {
                'near': self.near, 'same place': self.same, 'walk': self.walk, 'reach': self.reach, 'departures': self.departures,
                'reverse': self.reverse, 'search': self.search, 'vehicles': self.vehicles, 'due': self.due,
                'identify': self.identify, 'match': self.match, 'invalid': self.invalid, 'fresh, kept': self.fresh,
            }.get(kind, lambda: self.plan(kind))()  # fmt: skip

    def kept(self, kind, method, q):
        """The same by what is kept alone, as the apps ask about one's own places."""
        if self.is_client and method in CACHED:
            self.both(f'{kind} (kept)', CACHED[method], q, 'kept')

    def fresh(self):
        """And where nothing was fetched for it before."""
        if not self.is_client:
            return self.plan('plan')
        q = pb.PlanRequest(to=self.place(), time=self.time())
        getattr(q, 'from').CopyFrom(self.place())
        self.both('nothing kept', 'CachedPlan', q, 'kept')
        self.both('plan', 'Plan', q)

    def near(self):
        s = self.some()
        self.plan('plan nearby', self.place(s, 3000), self.place(s, 3000))

    def same(self):
        a = self.place()
        b = pb.PlaceRef()
        b.CopyFrom(a)
        if a.HasField('pos') and self.chance(0.5):
            b.pos.CopyFrom(self.beside(a.pos, 8))
        if self.chance(0.6):
            self.plan('same place', a, b)
        else:
            q = pb.WalkRequest(to=b, time=self.time())
            getattr(q, 'from').CopyFrom(a)
            self.both('same place', 'PlanWalk', q)

    def plan(self, kind, a=None, b=None):
        r, q = self.r, pb.PlanRequest(to=b or self.place(), time=self.time(), options=self.options(kind))
        getattr(q, 'from').CopyFrom(a or self.place())
        q.arrive_by = kind == 'arrive by' or kind not in ('plan', 'same place') and self.chance(0.2)
        if kind == 'via':
            for _ in range(r.choice([1, 1, 1, 2, 3])):
                v = q.via.add(stay_s=r.choice([0, 0, 600, 1800, 3600, 7200]))
                if self.chance(0.6):
                    v.station = self.some().id
                else:
                    v.place.CopyFrom(self.place())
        if kind == 'less outside':
            q.choose.less_outside = True
        elif self.chance(0.5):
            q.choose.SetInParent()
        if self.is_client and self.chance(0.1):
            self.both('prepare', 'Prepare', q, 'prepare')
        said = self.both(kind, 'Plan', q)
        if self.chance(0.4):
            self.kept(kind, 'Plan', q)
        if not said or not said.journeys:
            return
        if self.chance(0.35):
            self.pages(q, said)
        js = list(said.journeys)
        self.held = [*self.held[-20:], *js[:2]]
        rides = [leg.ride for j in js for leg in j.legs if leg.HasField('ride')]
        self.trips = [*self.trips[-60:], *rides[:6]]
        self.quays = [
            *self.quays[-60:],
            *(x.quay.id for s in rides[:4] for x in (getattr(s, 'from'), s.to) if x.quay.id),
        ]
        if rides and self.chance(0.35):
            self.trip(r.choice(rides))
        if rides and self.chance(0.2):
            self.on_board(q, rides[0])
        if self.chance(0.25):
            self.wanted(q, r.choice(js))
        if self.chance(0.3):
            self.refresh()

    def pages(self, q, said):
        for field in self.r.choice([('later',), ('earlier',), ('later', 'later'), ('earlier', 'later')]):
            if not said or not said.HasField(field):
                return
            more = pb.PlanRequest()
            more.CopyFrom(q)
            more.page = getattr(said, field)
            if q.HasField('choose') and said.HasField('choice'):
                more.choose.shown.CopyFrom(said.choice)
            said = self.both(f'{field} page', 'Plan', more)
            if self.chance(0.3):
                self.kept(f'{field} page', 'Plan', more)

    def trip(self, ride):
        start = getattr(ride, 'from')
        q = pb.TripRequest(id=ride.trip_id, date=ride.service_date, t=start.dep + self.r.randint(-900, 3600))
        said = self.both('trip', 'GetTrip', q)
        self.kept('trip', 'GetTrip', q)
        if self.chance(0.4):  # by what its ride is called
            q = pb.TripRequest(id=wanted_ride(ride), t=start.dep)
            self.both('trip by its ride', 'GetTrip', q)
        if said and self.chance(0.5):
            self.vehicles(self.r.choice(said.calls).quay.pos, start.dep)

    def on_board(self, q, ride):
        on = pb.PlanRequest(to=q.to, time=getattr(ride, 'from').dep + 60, options=q.options)
        on.onboard.trip_id, on.onboard.service_date = ride.trip_id, ride.service_date
        if self.chance(0.5):
            on.onboard.next_seq = getattr(ride, 'from').seq + 1
            on.choose.after_seq = getattr(ride, 'from').seq
        self.both('on board', 'Plan', on)
        self.kept('on board', 'Plan', on)

    def wanted(self, q, journey):
        rides = [leg.ride for leg in journey.legs if leg.HasField('ride')]
        want = pb.PlanRequest()
        want.CopyFrom(q)
        want.choose.wanted.rides = ' '.join(map(wanted_ride, rides))
        self.both('a trip again', 'Plan', want)
        if self.is_client:  # the same where no connection is: with another place, whose map was never fetched
            if self.chance(0.5):
                getattr(want, 'from').CopyFrom(self.place())
            self.both('no connection', 'Plan', want, 'away')

    def refresh(self):
        js = self.r.sample(self.held, min(len(self.held), self.r.choice([1, 1, 2, 4])))
        q = pb.RefreshRequest(journeys=[held(j) for j in js])
        if self.chance(0.8):
            q.t = js[0].dep + self.r.randint(-3600, 3600)
        method = 'Refresh'
        said = self.both('refresh', method, q)
        self.kept('refresh', method, q)
        if self.is_client and self.chance(0.1):
            self.both('refresh (locked)', 'CachedRefresh', q, 'locked')
        if self.is_client and said and said.trips:
            one = q.journeys[0].SerializeToString()
            self.both('said by the phone', 'Said', struct.pack('>I', len(one)) + one + said.SerializeToString())

    def walk(self):
        s = self.some()
        kind = self.r.choice(['walk', 'walk', 'step-free', 'few stairs', 'options'])
        q = pb.WalkRequest(to=self.place(s, 2500), time=self.time(), options=self.options(kind))
        getattr(q, 'from').CopyFrom(self.place(s, 2500))
        if self.chance(0.1):
            q.limit_s = self.r.choice([60.0, 900.0, 3600.0])
        self.both('walk', 'PlanWalk', q)
        self.kept('walk', 'PlanWalk', q)

    def reach(self):
        q = pb.ReachRequest(options=self.options(self.r.choice(['', 'step-free', 'few stairs', 'options', 'speed'])))
        getattr(q, 'from').CopyFrom(self.place())
        self.both('reach', 'Reach', q)

    def departures(self):
        q = pb.DeparturesRequest(time=self.time(), limit=self.r.choice([5, 10, 40, 100]))
        if self.quays and self.chance(0.3):
            q.quay = self.r.choice(self.quays)
        else:
            q.station = self.some().id
        if self.chance(0.4):
            q.top_up = self.r.choice([1, 3, 6])
        said = self.both('departures', 'Departures', q)
        self.kept('departures', 'Departures', q)
        if said and said.departures:
            d = self.r.choice(said.departures)
            self.lines = [*self.lines[-60:], (q.station, d)]
            self.both('trip', 'GetTrip', pb.TripRequest(id=d.trip_id, date=d.service_date, t=d.dep))

    def reverse(self):
        s = self.some()
        far = self.r.choice([60, 2500, 2500, 15000])
        q = pb.ReverseRequest(station=s.id) if self.chance(0.1) else pb.ReverseRequest(pos=self.beside(s.pos, far))
        self.both('reverse', 'Reverse', q)
        self.kept('reverse', 'Reverse', q)

    def search(self):
        r, name = self.r, self.r.choice(self.r.choice(list(PLACES.values())))
        letters = list(name)
        if len(letters) > 5 and self.chance(0.25):  # a slip
            i = r.randrange(1, len(letters) - 1)
            letters[i : i + 2] = r.choice([letters[i : i + 2][::-1], letters[i], [*letters[i : i + 2], 'e']])
        elif self.chance(0.6):
            letters = letters[: r.randint(1, len(letters))]
        elif self.chance(0.3):
            letters = r.choice(
                ['Bahnhofstrasse 1', 'Hauptstrasse 12 Thun', 'Rue de la Gare 3', 'Via Stazione', 'Museum', '3011']
            )
        q = pb.SearchRequest(q=''.join(letters), limit=r.choice([1, 5, 10, 20]))
        s = self.some()
        if self.chance(0.7):
            q.near.CopyFrom(s.pos)
        if self.chance(0.15):
            q.within.CopyFrom(box(s.pos, 40000))
        if self.chance(0.12):
            q.tags.append(r.choice(['amenity=restaurant', 'shop=supermarket', 'amenity=pharmacy']))
            q.radius_m = 2000
        self.both('search', 'Search', q)

    def vehicles(self, pos=None, t=None):
        size = self.r.choice([500, 2000, 6000, 20000])
        q = pb.VehiclesRequest(bbox=box(pos or self.some().pos, size), t=t or self.time())
        said = self.both('vehicles', 'Vehicles', q)
        self.kept('vehicles', 'Vehicles', q)
        seen = [v for v in said.vehicles if v.HasField('point')] if said else []
        if seen and self.chance(0.6):
            self.identify(self.r.choice(seen), q.t)

    def identify(self, v=None, t=None):
        if v:
            q = pb.IdentifyRequest(pos=self.beside(v.point, 40), t=t, line=v.line.name, headsign=v.headsign)
            if v.HasField('heading'):
                q.bearing = v.heading
        else:
            q = pb.IdentifyRequest(
                pos=self.beside(self.some().pos, 100), t=self.time(), line=self.r.choice(['1', '10', 'S1'])
            )
            if self.quays and self.chance(0.3):
                q.quay = self.r.choice(self.quays)
        self.both('identify', 'Identify', q)
        self.kept('identify', 'Identify', q)

    def due(self):
        q = pb.DueRequest(t=self.time())
        where = self.r.choice(['station', 'quay', 'near'])
        if where == 'quay' and self.quays:
            q.quay = self.r.choice(self.quays)
        elif where == 'near':
            q.near.CopyFrom(self.beside(self.some().pos, 80))
            q.radius = self.r.choice([50.0, 150.0, 400.0])
        else:
            q.station = self.some().id
        if self.chance(0.4):
            q.before, q.after, q.limit = 300, self.r.choice([1800, 7200]), 60
        if self.chance(0.3):
            q.to = self.some().id
        self.both('due', 'Due', q)
        self.kept('due', 'Due', q)

    def match(self):
        if self.trips and self.chance(0.7):
            ride = self.r.choice(self.trips)
            a, b = getattr(ride, 'from'), ride.to
            q = pb.MatchRequest(**{'from': a.quay.station_id}, dep=a.dep, line=ride.line.name)
            if self.chance(0.6):
                q.to, q.arr = b.quay.station_id, b.arr
            if self.chance(0.4) and ride.number:
                q.number = ride.number
        else:
            q = pb.MatchRequest(**{'from': self.some().id}, dep=self.time(), line=self.r.choice(['1', 'IC1', 'S3', '']))
        self.both('match', 'Match', q)
        self.kept('match', 'Match', q)

    def invalid(self):
        """What no app should ask: refused, by both in the same words."""
        r, s, t, nan = self.r, self.some(), self.time(), float('nan')
        here, there = pb.PlaceRef(id=s.id), pb.PlaceRef(id=self.some().id)
        out = pb.PlaceRef(
            pos=pb.Coord(lat_e7=r.choice([0, 900000000, -2147483648, 520000000]), lon_e7=r.choice([0, 74000000]))
        )

        def plan(a=here, b=there, **more):
            return pb.PlanRequest(**{'from': a}, to=b, **{'time': t, **more})

        def with_options(**o):
            return plan(options=pb.PlanOptions(**o))

        odd = r.choice([nan, float('inf'), -1.0, 0.0, 1e9])
        method, q = r.choice([
            ('Plan', pb.PlanRequest()), ('Plan', plan(out)), ('Plan', plan(b=out)), ('Plan', plan(pb.PlaceRef(id='st:nowhere'))),
            ('Plan', plan(pb.PlaceRef(id=r.choice(['', 'x', 'ad:1', 'st:', 'poi:0'])))), ('Plan', plan(pb.PlaceRef(quay='nowhere'))),
            ('Plan', plan(time=r.choice([0, 1, 2**32 - 1]))), ('Plan', plan(page=r.choice(['', 'x', 'l:', 'e:-1', 'l:99999999999', f'l:{t}']))),
            ('Plan', plan(via=[pb.Via(station='st:nowhere')])), ('Plan', plan(via=[pb.Via(station=s.id)] * 9)),
            ('Plan', plan(via=[pb.Via(station=s.id, stay_s=2**32 - 1)])), ('Plan', plan(via=[pb.Via()])),
            ('Plan', with_options(walk_speed=odd)), ('Plan', with_options(max_walk_min=odd)), ('Plan', with_options(modes=[99])),
            ('Plan', with_options(transfer_margin_s=r.choice([-1000, 2**31 - 1]))), ('Plan', with_options(max_transfers=99)),
            ('Plan', plan(choose=pb.Choose(wanted=pb.Wanted(rides=r.choice(['x', 'a|b|c|d', '||| |||', ' ']))))),
            ('Plan', pb.PlanRequest(onboard=pb.OnboardRef(trip_id='nowhere', service_date='2027-02-30'), to=there, time=t)),
            ('PlanWalk', pb.WalkRequest()), ('PlanWalk', pb.WalkRequest(**{'from': here}, to=out)),
            ('PlanWalk', pb.WalkRequest(**{'from': here}, to=here, limit_s=odd)), ('Reach', pb.ReachRequest()),
            ('Reach', pb.ReachRequest(**{'from': out})), ('Reach', pb.ReachRequest(**{'from': here}, options=pb.PlanOptions(max_walk_min=odd))),
            ('Departures', pb.DeparturesRequest()), ('Departures', pb.DeparturesRequest(station='nowhere', time=t)),
            ('Departures', pb.DeparturesRequest(quay='nowhere', time=t)), ('Departures', pb.DeparturesRequest(station=s.id, time=0)),
            ('Departures', pb.DeparturesRequest(station=s.id, time=t, limit=r.choice([0, 2**32 - 1]), top_up=2**32 - 1)),
            ('GetTrip', pb.TripRequest()), ('GetTrip', pb.TripRequest(id='nowhere', date='2027-01-01', t=t)),
            ('GetTrip', pb.TripRequest(id='st:x|1|st:y|z', t=t)), ('GetTrip', pb.TripRequest(id='x', date='yesterday')),
            ('Reverse', pb.ReverseRequest()), ('Reverse', pb.ReverseRequest(pos=out.pos)), ('Reverse', pb.ReverseRequest(station='st:nowhere')),
            ('Search', pb.SearchRequest()), ('Search', pb.SearchRequest(q=r.choice([' ', '\0', '%', 'ß' * 300, '🚂', 'a' * 5000]))),
            ('Search', pb.SearchRequest(q='Bern', limit=0)), ('Search', pb.SearchRequest(q='Bern', near=out.pos)),
            ('Vehicles', pb.VehiclesRequest()), ('Vehicles', pb.VehiclesRequest(bbox=box(s.pos, -2000), t=t)),
            ('Vehicles', pb.VehiclesRequest(bbox=box(s.pos, 900000), t=t)), ('Vehicles', pb.VehiclesRequest(bbox=box(s.pos, 900), t=1)),
            ('Due', pb.DueRequest()), ('Due', pb.DueRequest(station='nowhere')), ('Due', pb.DueRequest(near=s.pos, radius=odd, t=t)),
            ('Due', pb.DueRequest(station=s.id, t=t, before=-5, after=2**31 - 1, limit=0)), ('Match', pb.MatchRequest()),
            ('Match', pb.MatchRequest(**{'from': s.id}, dep=0)), ('Identify', pb.IdentifyRequest()),
            ('Identify', pb.IdentifyRequest(pos=s.pos, t=t, line='1' * 99)), ('Identify', pb.IdentifyRequest(pos=s.pos, t=t, bearing=nan, radius=odd)),
            ('Refresh', pb.RefreshRequest(t=0)), ('Refresh', pb.RefreshRequest(t=t, journeys=[pb.HeldJourney()] * r.choice([1, 5000]))),
            ('Refresh', pb.RefreshRequest(t=t, journeys=[pb.HeldJourney(legs=[pb.HeldLeg(ride=pb.HeldRide(trip_id='x', service_date='y'))])])),
            (r.choice(['Plan', 'Departures', 'Search', 'Refresh']), r.randbytes(r.randint(1, 40))), ('Unheard', b''),
        ])  # fmt: skip
        self.both('invalid', method, q)
        self.kept('invalid', method, q)


def box(pos, metres):
    a, b = metres * 45, metres * 66
    clip = lambda x: max(-(2**31), min(2**31 - 1, x))
    at = lambda s: pb.Coord(lat_e7=clip(pos.lat_e7 + s * a), lon_e7=clip(pos.lon_e7 + s * b))
    return pb.BBox(south_west=at(-1), north_east=at(1))


def wanted_ride(ride):
    a, b = getattr(ride, 'from'), ride.to
    dep = a.aimed_dep if a.HasField('aimed_dep') else a.dep
    name = (ride.line.name or ride.line.category).replace(' ', '')
    return f'{a.quay.station_id}|{dep}|{b.quay.station_id}|{name}'


def held(j):
    """A journey as an app that shows it asks about it again."""
    out = pb.HeldJourney(said=j.said)
    for leg in j.legs:
        if leg.HasField('ride'):
            r = leg.ride
            a, b = getattr(r, 'from'), r.to
            out.legs.add().ride.CopyFrom(
                pb.HeldRide(
                    trip_id=r.trip_id, service_date=r.service_date, from_seq=a.seq, to_seq=b.seq, dep=a.dep, arr=b.arr,
                    stay_on_board=r.stay_on_board, onboard=r.onboard, cancelled=r.cancelled,
                )
            )  # fmt: skip
        else:
            w = leg.walk
            out.legs.add().walk.CopyFrom(
                pb.HeldWalk(
                    kind=w.kind, dep=w.dep, duration_s=w.duration_s, distance_m=w.distance_m, door=w.HasField('door')
                )
            )
    return out
