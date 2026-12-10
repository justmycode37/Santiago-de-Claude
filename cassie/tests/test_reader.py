import asyncio

import pytest

from cassie.llm import LLMError, first_json_object
from cassie.reader import guess_lang, read, read_rules, read_time


@pytest.mark.parametrize("q,kind,origin,dest", [
    ("Wie komme ich nach Zürich HB?", "journey", None, "Zürich HB"),
    ("Von Bern nach Basel um 8 Uhr bitte", "journey", "Bern", "Basel"),
    ("Ich muss morgen um 9:30 in Luzern sein", "journey", None, "Luzern"),
    ("De Genève à Lausanne demain à 7h30", "journey", "Genève", "Lausanne"),
    ("Come arrivo a Lugano da Bellinzona?", "journey", "Bellinzona", "Lugano"),
    ("How do I get to Zurich airport from here?", "journey", None, "Zurich airport"),
    ("Was kostet ein Halbtax?", "question", None, None),
    ("Wie wird das Wetter?", "off_topic", None, None),
    ("Hallo Cassie!", "greeting", None, None),
    ("Merci vielmal", "thanks", None, None),
])
def test_rules_read_journeys_and_questions(q, kind, origin, dest):
    i = read_rules(q)
    assert (i.kind, i.origin, i.destination) == (kind, origin, dest)


def test_rules_read_departures_with_and_without_a_stop():
    i = read_rules("Wann fährt der nächste Bus ab Bern, Zytglogge?")
    assert (i.kind, i.stop) == ("departures", "Bern, Zytglogge")
    assert read_rules("Next departures").stop is None


def test_times():
    assert read_time("um 8 Uhr") == ("08:00", 0, False)
    assert read_time("demain à 7h30") == ("07:30", 1, False)
    assert read_time("I need to be in Bern by 6 pm") == ("18:00", 0, True)
    assert read_time("um 25 Uhr")[0] is None


def test_guess_lang():
    assert guess_lang("Wie komme ich nach Bern?") == "de"
    assert guess_lang("Comment aller à Lausanne?") == "fr"
    assert guess_lang("Come arrivo a Lugano?") == "it"
    assert guess_lang("How do I get to Bern?") == "en"
    assert guess_lang("Bern", default="fr") == "fr"


def test_first_json_object():
    assert first_json_object('Sure! ```json\n{"kind": "journey", "x": "a}b"}\n```') == {"kind": "journey", "x": "a}b"}
    assert first_json_object("no json") is None


class FakeLLM:
    name = "fake"

    def __init__(self, reply=None, fail=False):
        self.reply, self.fail, self.calls = reply, fail, []

    async def chat(self, messages, **kw):
        self.calls.append((messages, kw))
        if self.fail:
            raise LLMError("down")
        return self.reply


def test_model_reading_is_used_when_valid():
    llm = FakeLLM('{"kind":"journey","origin":"hier","destination":"Thun","time":"7:05","day":1,"arrive_by":false}')
    i = asyncio.run(read("Ich will morgen um 7.05 nach Thun", llm))
    assert (i.kind, i.origin, i.destination, i.time, i.day) == ("journey", None, "Thun", "07:05", 1)
    assert llm.calls[0][1]["fast"] is True


def test_rules_take_over_when_the_model_fails_or_rambles():
    assert asyncio.run(read("Von Bern nach Biel", FakeLLM(fail=True))).destination == "Biel"
    assert asyncio.run(read("Von Bern nach Biel", FakeLLM("I think you want Biel"))).destination == "Biel"
    i = asyncio.run(read("Von Bern nach Biel", FakeLLM('{"kind":"teleport"}')))
    assert i.kind == "journey"


def test_a_time_the_model_invented_is_dropped():
    i = asyncio.run(read("Wie komme ich nach Thun?", FakeLLM('{"kind":"journey","destination":"Thun","time":"08:00"}')))
    assert i.time is None


def test_infinitive_to_is_not_the_destination():
    assert read_rules("I want to go to Basel").destination == "Basel"
    assert read_rules("I need to get to Bern").destination == "Bern"
    assert read_rules("I'd like to travel to Lucerne").destination == "Lucerne"
    i = read_rules("I want to go to Basel from Bern")
    assert (i.origin, i.destination) == ("Bern", "Basel")


def test_be_in_place_starts_at_a_word():
    assert read_rules("Ich will auch in Bern sein").destination == "Bern"
    assert read_rules("Ich muss in 2 Stunden in Bern sein").destination == "Bern"
    assert read_rules("ich will heute in bern sein").destination == "bern"


def test_arrive_after_a_verb():
    assert read_rules("Come arrivo a Berna?").destination == "Berna"
    assert read_rules("Je vais à Neuchâtel").destination == "Neuchâtel"
    assert read_rules("Wie komme ich an den Flughafen?").destination == "Flughafen"


def test_evening_words_and_open_hours():
    assert read_time("nach Bern um 7 Uhr abends")[0] == "19:00"
    assert read_time("to Bern at 7 tonight")[0] == "19:00"
    assert read_time("à 8h ce soir")[0] == "20:00"
    assert read_rules("nach Bern um 7").open_hour is True
    assert read_rules("nach Bern um 19:00").open_hour is False
    assert read_rules("nach Bern um 7 Uhr morgens").open_hour is False


def test_neon_review_cases():
    assert read_rules("Wie komme ich zur Kramgasse 10 Bern?").destination == "Kramgasse 10 Bern"
    assert read_rules("How to buy a ticket?").kind == "question"
    assert read_rules("Faut-il un billet pour un chien ?").kind == "question"
    i = read_rules("Von Bern nach Hause")
    assert (i.origin, i.destination) == ("Bern", "home")
    assert read_rules("I'm at home, how do I get to Bern?").destination == "Bern"
    assert read_rules("abfahrten ab wankdorf").stop == "wankdorf"
    assert read_time("Next train to Bern 6:30 pm")[0] == "18:30"
