import asyncio
from datetime import datetime

from cassie.brain import Session, read_context, split_sentences
from cassie.knowledge import match
from cassie.safety import is_emergency
from cassie.transit import ZURICH, Connection, Departure, Leg, Place, TransitError

NOW = datetime(2026, 12, 14, 8, 0, tzinfo=ZURICH)


def t(h, m):
    return datetime(2026, 12, 14, h, m, tzinfo=ZURICH)


class FakeTransit:
    def __init__(self, fail=False, known=True):
        self.calls, self.fail, self.known = [], fail, known

    async def find(self, q):
        self.calls.append(("find", q))
        return Place("8507000", "Bern", 46.94, 7.43) if self.known else None

    async def nearest(self, lat, lon):
        self.calls.append(("nearest", lat, lon))
        return Place("8507110", "Bern, Zytglogge", 46.947, 7.447, 20)

    async def nearby(self, lat, lon, limit=4):
        self.calls.append(("nearby", lat, lon, limit))
        return [Place("1", "Bern, Bus only", 46.9, 7.4, 10), Place("8507110", "Bern, Zytglogge", 46.947, 7.447, 20)][:limit]

    async def connections(self, o, d, when, arrive_by, limit=3):
        self.calls.append(("connections", o, d, when, arrive_by))
        if self.fail:
            raise TransitError("down")
        if not self.known:
            return []
        legs = [Leg("IC 1", "IC", "Zürich HB", "Bern", t(8, 18), "7", "Olten", t(8, 45), "8"),
                Leg("T 4", "T", "Hardplatz", "Olten", t(8, 50), "", "Zürich HB", t(9, 28), "")]
        c = Connection(Place("8507000", "Bern", 46.94, 7.43), Place("8503000", "Zürich HB", 47.37, 8.54),
                       t(8, 18), t(9, 28), 3, "7", 1, legs)
        c2 = Connection(c.origin, c.destination, t(8, 32), t(9, 28), 0, "6", 0, [])
        return [c, c2]

    async def departures(self, station, when, limit=6):
        self.calls.append(("departures", station, when))
        if station == "1":
            return Place("1", "Bern, Bus only"), [Departure("B 19", "B", "Elfenau", t(8, 2), "", 0)]
        return Place("8507110", "Bern, Zytglogge"), [
            Departure("T 9", "T", "Wankdorf", t(8, 3), "B", 0),
            Departure("B 12", "B", "Zentrum Paul Klee", t(8, 5), "C", 1),
            Departure("S 7", "S", "Worb Dorf", t(8, 40), "", 0)]


def run(session, text, lang=None):
    async def go():
        return [ev async for ev in session.turn(text, lang)]
    return asyncio.run(go())


def says(events):
    return [e["say"] for e in events if "say" in e]


def test_journey_from_where_the_caller_is():
    tr = FakeTransit()
    s = Session(tr, now=lambda: NOW)
    s.set_context({"position": {"lat": 46.948, "lon": 7.447}, "lang": "de"})
    ev = run(s, "Wie komme ich nach Zürich HB?")
    assert tr.calls[0][:3] == ("connections", "46.948000,7.447000", "Zürich HB")
    spoken = " ".join(says(ev))
    assert "Nimm um 08:18 IC 1 ab Bern, Gleis 7" in spoken
    assert "um 09:28 dort, nach 70 Minuten, mit einem Umstieg" in spoken
    assert "In Olten steigst du um auf Tram 4" in spoken
    assert "3 Minuten Verspätung" in spoken and "08:32" in spoken
    card = next(e["ui"][0] for e in ev if "ui" in e)
    assert card["type"] == "connections" and card["to"]["name"] == "Zürich HB" and card["from"]["lat"] == 46.948
    assert card["from"]["here"] is True
    assert card["items"][0]["lines"] == ["IC 1", "T 4"]


def test_journey_in_french_at_a_time_tomorrow():
    tr = FakeTransit()
    s = Session(tr, now=lambda: NOW)
    ev = run(s, "De Berne à Zurich demain à 7h30")
    _, o, d, when, arrive = tr.calls[0]
    assert (o, d, when, arrive) == ("Berne", "Zurich", datetime(2026, 12, 15, 7, 30, tzinfo=ZURICH), False)
    assert says(ev)[0].startswith("Pour Zürich HB : prends IC 1 à 08:18")


def test_missing_origin_is_asked_and_the_next_answer_fills_it():
    tr = FakeTransit()
    s = Session(tr, now=lambda: NOW)
    assert says(run(s, "Wie komme ich nach Zürich?")) == ["Von wo fährst du los?"]
    run(s, "Bern")
    assert tr.calls[-1][:3] == ("connections", "Bern", "Zürich")


def test_home_comes_from_the_saved_places():
    tr = FakeTransit()
    s = Session(tr, now=lambda: NOW)
    s.set_context({"position": {"lat": 47.0, "lon": 7.0},
                   "places": {"home": {"title": "Home", "lat": 46.95, "lon": 7.45}}})
    ev = run(s, "How do I get home?")
    assert tr.calls[0][2] == "46.950000,7.450000"
    assert says(ev)[0].startswith("To Home: take IC 1")


def test_unknown_place_and_timetable_down():
    s = Session(FakeTransit(known=False), now=lambda: NOW)
    s.set_context({"position": {"lat": 47.0, "lon": 7.0}})
    assert "Ich finde keinen Ort, der Atlantis heisst" in says(run(s, "Wie komme ich nach Atlantis?"))[0]
    s = Session(FakeTransit(fail=True), now=lambda: NOW)
    s.set_context({"position": {"lat": 47.0, "lon": 7.0}})
    assert "Fahrplan antwortet gerade nicht" in says(run(s, "Wie komme ich nach Bern?"))[0]


def test_departures_nearby_filtered_by_vehicle():
    tr = FakeTransit()
    s = Session(tr, now=lambda: NOW)
    s.set_context({"position": {"lat": 46.948, "lon": 7.447}})
    ev = run(s, "Wann fährt das nächste Tram?")
    assert tr.calls[0] == ("nearby", 46.948, 7.447, 4)
    # the nearest stop has buses only: the next one with a tram answers
    assert says(ev) == ["Ab Bern, Zytglogge: Tram 9 Richtung Wankdorf in 3 Minuten."]
    card = next(e["ui"][0] for e in ev if "ui" in e)
    assert [i["line"] for i in card["items"]] == ["T 9"]
    ev = run(s, "Wann fährt das nächste Schiff?")
    assert says(ev) == ["In deiner Nähe fährt gerade kein Schiff."]
    ev = run(s, "Abfahrten")
    assert says(ev)[0].startswith("Ab Bern, Bus only: Bus 19 Richtung Elfenau in 2 Minuten")


def test_emergency_is_handed_over_before_anything_else():
    tr = FakeTransit()
    s = Session(tr, now=lambda: NOW)
    ev = run(s, "Hilfe, jemand ist bewusstlos im Zug nach Bern")
    assert not tr.calls
    assert "112" in says(ev)[1] and "0800 117 117" in says(ev)[2]
    assert next(e["ui"][0] for e in ev if "ui" in e)["reason"] == "emergency"
    assert is_emergency("There is a fire at the station") and not is_emergency("Wie komme ich nach Feuerthalen?")


class FakeLLM:
    name = "fake"

    def __init__(self, replies):
        self.replies = list(replies)

    async def chat(self, messages, **kw):
        return self.replies.pop(0)


def test_question_answered_from_cards_with_the_number_guard():
    s = Session(FakeTransit(), FakeLLM(['{"kind":"question"}', "Mit dem Halbtax fährst du ein Jahr zum halben Preis."]),
                now=lambda: NOW)
    ev = run(s, "Was bringt mir ein Halbtax?")
    assert says(ev) == ["Mit dem Halbtax fährst du ein Jahr zum halben Preis."]
    assert next(e["ui"][0] for e in ev if "ui" in e)["id"] == "halbtax"
    # a price the notes do not have: the card is read instead
    s = Session(FakeTransit(), FakeLLM(['{"kind":"question"}', "Das Halbtax kostet 190 Franken."]), now=lambda: NOW)
    assert "190" not in " ".join(says(run(s, "Was kostet ein Halbtax?")))


def test_off_topic_and_greeting():
    s = Session(FakeTransit(), now=lambda: NOW)
    assert "nicht helfen" in says(run(s, "Wie wird das Wetter morgen?"))[0]
    assert says(run(s, "Hello!")) == ["Hi! I'm Cassie. Where would you like to go?"]


def test_context_is_checked():
    c = read_context({"position": {"lat": 999, "lon": 7}, "places": {"home": {"lat": "x"}}, "lang": "fr-CH"})
    assert c.lat is None and not c.places and c.lang == "fr"
    assert read_context("junk").lat is None


def test_knowledge_and_sentences():
    assert match("Can I take my dog on the train?")[0].id == "dog"
    assert match("Kann ich mit dem Rollstuhl reisen?")[0].id == "access"
    assert split_sentences("Eins. Zwei! Drei?") == ["Eins.", "Zwei!", "Drei?"]


def test_home_not_saved_asks_for_the_address():
    tr = FakeTransit()
    s = Session(tr, now=lambda: NOW)
    s.set_context({"position": {"lat": 47.0, "lon": 7.0}})
    assert "noch nicht gespeichert" in says(run(s, "Wie komme ich nach Hause?"))[0]
    run(s, "Kramgasse 10 Bern")
    assert tr.calls[-1][:3] == ("connections", "47.000000,7.000000", "Kramgasse 10 Bern")


def test_a_passed_time_is_the_next_one():
    from datetime import datetime
    from cassie.brain import ZURICH, Session
    from cassie.reader import Intent
    s = Session(transit=None, now=lambda: datetime(2026, 12, 10, 18, 0, tzinfo=ZURICH))  # type: ignore[arg-type]
    evening = s._when(Intent("journey", destination="Bern", time="07:00", open_hour=True))
    assert (evening.day, evening.hour) == (10, 19)
    tomorrow = s._when(Intent("journey", destination="Bern", time="07:00"))
    assert (tomorrow.day, tomorrow.hour) == (11, 7)
    soon = s._when(Intent("journey", destination="Bern", time="17:45"))
    assert (soon.day, soon.hour) == (10, 17)


def test_smoking_is_no_emergency():
    from cassie.safety import is_emergency
    assert not is_emergency("Can I smoke on the train?")
    assert not is_emergency("È vietato il fumo?")
    assert is_emergency("There is smoke in the carriage")
    assert is_emergency("Es raucht im Zug")


def test_escaped_quote_in_json():
    from cassie.llm import first_json_object
    assert first_json_object('{"destination": "Bern \\"Wankdorf\\"", "kind": "journey"}') == \
        {"destination": 'Bern "Wankdorf"', "kind": "journey"}


def test_arrive_by_tells_the_last_one_in_time():
    tr = FakeTransit()
    s = Session(tr, now=lambda: NOW)
    s.set_context({"position": {"lat": 46.948, "lon": 7.447}, "lang": "de"})
    ev = run(s, "Ich muss um 9:30 in Zürich sein")
    assert tr.calls[0][4] is True
    spoken = " ".join(says(ev))
    assert "zu Fuss" in spoken or "08:32" in spoken.split(".")[0]  # the later of the two that arrive by 09:30
    assert "nächste Verbindung" not in spoken
