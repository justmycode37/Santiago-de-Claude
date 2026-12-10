"""One turn of the conversation: what was said in, sentences and cards out.

    emergency words?  -> fixed handover (safety.py), nothing else runs
    read the question -> Apertus or rules (reader.py)
    journey           -> timetable (transit.py), sentences built by code (answers.py)
    departures        -> timetable, sentences built by code
    travel question   -> knowledge cards; Apertus may rephrase them, a number it adds sends the card itself instead
    anything else     -> a friendly pointer to what Cassie can do

The app tells the brain where the caller is, the journey open in Santiago and their saved Home and Work (Session.context);
nothing of it is kept after the conversation.
"""
from __future__ import annotations

import re
from collections.abc import AsyncIterator, Callable
from dataclasses import dataclass, field
from datetime import datetime, timedelta
from typing import Any

from . import answers, knowledge, safety
from .llm import LLM, LLMError
from .reader import LANGS, Intent, guess_lang, read
from .transit import ZURICH, Place, Transit, TransitError

Event = dict[str, Any]  # {"say": str} | {"ui": [cards]} | {"status": str}

_HOME = re.compile(r"^(?:nach hause|hause|heim|zu hause|home|my home|chez moi|maison|à la maison|a casa|casa)$", re.I)
_WORK = re.compile(r"^(?:arbeit|zur arbeit|work|to work|travail|au travail|lavoro|al lavoro|büro|buero|office|"
                   r"bureau|ufficio)$", re.I)
_VEHICLE_CATS = {
    "bus": {"B", "BUS", "NFB"}, "tram": {"T", "TRAM", "NFT"},
    "zug": {"IC", "ICE", "IR", "RE", "R", "S", "EC", "TGV", "RJX", "PE", "SN", "EXT"},
}
_VEHICLE_CATS |= {"train": _VEHICLE_CATS["zug"], "treno": _VEHICLE_CATS["zug"], "s-bahn": {"S", "SN"},
                  "postauto": {"B", "BUS"}, "car postal": {"B", "BUS"}, "autopostale": {"B", "BUS"},
                  "schiff": {"BAT", "BAV"}, "boat": {"BAT", "BAV"}, "bateau": {"BAT", "BAV"},
                  "battello": {"BAT", "BAV"}}


_LINE = re.compile(r"^(tram|bus|s|ic|ir|re)\s*-?\s*(\d+)?$", re.I)
_LINE_CATS = {"tram": _VEHICLE_CATS["tram"], "bus": _VEHICLE_CATS["bus"], "s": {"S", "SN"}, "ic": {"IC"},
              "ir": {"IR"}, "re": {"RE"}}


def _vehicle_filter(vehicle: str | None) -> tuple[set[str] | None, str | None]:
    """The categories and line number asked for: "Tram 9" -> ({T, TRAM, NFT}, "9"); "Bus" -> (bus, None)."""
    v = (vehicle or "").strip().lower()
    if v in _VEHICLE_CATS:
        return _VEHICLE_CATS[v], None
    m = _LINE.match(v)
    return (_LINE_CATS[m.group(1).lower()], m.group(2)) if m else (None, None)


@dataclass
class Context:
    """What Santiago tells Cassie about the caller (all optional)."""
    lat: float | None = None
    lon: float | None = None
    #: the journey open in the app: {"from": {"title", "lat", "lon"}, "to": {...}}
    journey: dict | None = None
    #: saved places: {"home": {"title", "lat", "lon"}, "work": {...}}
    places: dict = field(default_factory=dict)
    #: the app's language (de, fr, it, en), for typed questions that do not tell
    lang: str | None = None


def read_context(raw: Any) -> Context:
    """The app's `context` message, checked: anything malformed is left out."""
    ctx = Context()
    if not isinstance(raw, dict):
        return ctx

    def point(p: Any) -> dict | None:
        if not isinstance(p, dict):
            return None
        lat, lon = p.get("lat"), p.get("lon")
        if not (isinstance(lat, (int, float)) and isinstance(lon, (int, float))):
            return None
        if not (-90 <= lat <= 90 and -180 <= lon <= 180):
            return None
        title = p.get("title")
        return {"title": str(title)[:80] if isinstance(title, str) else "", "lat": float(lat), "lon": float(lon)}

    pos = point(raw.get("position"))
    if pos:
        ctx.lat, ctx.lon = pos["lat"], pos["lon"]
    j = raw.get("journey")
    if isinstance(j, dict):
        frm, to = point(j.get("from")), point(j.get("to"))
        if to:
            ctx.journey = {"from": frm, "to": to}
    places = raw.get("places")
    if isinstance(places, dict):
        for key in ("home", "work"):
            p = point(places.get(key))
            if p:
                ctx.places[key] = p
    lang = raw.get("lang")
    if isinstance(lang, str) and lang[:2] in LANGS:
        ctx.lang = lang[:2]
    return ctx


QUESTION_PROMPT = """You are Cassie, the friendly voice assistant of Santiago, a Swiss public transport app.
Santiago plans journeys by train, bus, tram and boat with live delays, exact platforms and stop edges, shows stations
in 3D, guides with an AR camera, and has a "Less outside" mode for cold or wet days.
Answer the passenger ONLY from the notes below. Speak {language}, in at most three short sentences, as you would say
them aloud: no lists, no markdown, no links, no emojis. Use "du" in German and "tu" in French and Italian.
If the notes do not answer the question, say so in one sentence and suggest the SBB app or sbb.ch.
Never add a price, a time, a phone number or any other number that is not in the notes.

Notes:
{notes}"""


def _numbers(text: str) -> set[str]:
    return set(re.findall(r"\d+", text))


def split_sentences(text: str) -> list[str]:
    text = re.sub(r"\s+", " ", text).strip()
    parts = re.split(r"(?<=[.!?])\s+(?=[A-ZÄÖÜÀÉÈ0-9«\"])", text)
    return [p.strip() for p in parts if p.strip()]


class Session:
    """One caller's conversation. `now` is injectable for tests."""

    def __init__(self, transit: Transit, llm: LLM | None = None, now: Callable[[], datetime] | None = None):
        self.transit, self.llm = transit, llm
        self.now = now or (lambda: datetime.now(ZURICH))
        self.context = Context()
        self.lang = "de"
        #: a journey or departures question waiting for the one thing that was missing
        self.pending: Intent | None = None

    def set_context(self, raw: Any) -> None:
        self.context = read_context(raw)
        if self.context.lang:
            self.lang = self.context.lang

    # -------------------------------------------------------------- the turn

    async def turn(self, text: str, lang: str | None = None) -> AsyncIterator[Event]:
        text = (text or "").strip()[:500]
        if lang in LANGS:
            self.lang = lang
        elif text:
            self.lang = guess_lang(text, default=self.context.lang or self.lang)
        L = self.lang
        if not text:
            yield {"say": answers.FIXED["not_heard"][L]}
            return
        if safety.is_emergency(text):
            self.pending = None
            for s in safety.HANDOVER[L]:
                yield {"say": s}
            yield {"ui": [safety.handover_card(L)]}
            return
        intent = await read(text, self.llm)
        intent = self._fill_pending(intent, text)
        if intent.kind == "journey":
            async for ev in self._journey(intent):
                yield ev
        elif intent.kind == "departures":
            async for ev in self._departures(intent):
                yield ev
        elif intent.kind == "question":
            async for ev in self._question(text):
                yield ev
        else:
            yield {"say": answers.FIXED[intent.kind if intent.kind in answers.FIXED else "off_topic"][L]}

    def _fill_pending(self, intent: Intent, text: str) -> Intent:
        """The answer to "Where to?" or "From where?" is often just a place name, which reads as nothing."""
        pending, self.pending = self.pending, None
        if pending is None or intent.kind in ("journey", "departures", "greeting", "thanks"):
            return intent
        words = text.strip(" ?!.").split()
        if not words or len(words) > 6:
            return intent
        place = re.sub(r"^(?:nach|to|à|a|zum|zur|von|from|de|da|ab)\s+", "", text.strip(" ?!."), flags=re.I)
        if pending.kind == "journey" and not pending.destination:
            pending.destination = place
        elif pending.kind == "journey":
            pending.origin = place
        else:
            pending.stop = place
        return pending

    def _when(self, intent: Intent) -> datetime | None:
        if not intent.time and not intent.day:
            return None
        now = self.now().astimezone(ZURICH)
        day = (now + timedelta(days=intent.day)).date()
        if intent.time:
            h, m = (int(x) for x in intent.time.split(":"))
            at = datetime(day.year, day.month, day.day, h, m, tzinfo=ZURICH)
            past = now - timedelta(minutes=30)  # (a time just gone still means now-ish)
            if intent.day == 0 and at < past:
                # "um 7" at 20:00: not this morning's 07:00, but 19:00 if that is still ahead, else tomorrow's
                if intent.open_hour and h < 12 and at + timedelta(hours=12) >= past:
                    at += timedelta(hours=12)
                else:
                    at += timedelta(days=1)
            return at
        return datetime(day.year, day.month, day.day, now.hour, now.minute, tzinfo=ZURICH)

    def _saved(self, name: str) -> dict | None:
        key = "home" if _HOME.match(name) else "work" if _WORK.match(name) else None
        return self.context.places.get(key) if key else None

    async def _journey(self, intent: Intent) -> AsyncIterator[Event]:
        L, ctx = self.lang, self.context
        if not intent.destination:
            self.pending = intent
            yield {"say": answers.FIXED["ask_destination"][L]}
            return
        # where to: a saved place, else the name as said
        saved_to = self._saved(intent.destination)
        if not saved_to and (_HOME.match(intent.destination) or _WORK.match(intent.destination)):
            intent.destination = None
            self.pending = intent
            yield {"say": answers.FIXED["no_saved"][L]}
            return
        dest_query = f"{saved_to['lat']:.6f},{saved_to['lon']:.6f}" if saved_to else intent.destination
        dest_name = (saved_to or {}).get("title") or intent.destination
        # where from: a place said, else where the caller is, else the start of the journey open in the app
        origin_place: Place | None = None
        if intent.origin:
            saved_from = self._saved(intent.origin)
            origin_query = f"{saved_from['lat']:.6f},{saved_from['lon']:.6f}" if saved_from else intent.origin
        elif ctx.lat is not None and ctx.lon is not None:
            origin_query = f"{ctx.lat:.6f},{ctx.lon:.6f}"
            origin_place = Place("", "", ctx.lat, ctx.lon)
        elif ctx.journey and ctx.journey.get("from"):
            f = ctx.journey["from"]
            origin_query = f"{f['lat']:.6f},{f['lon']:.6f}"
            origin_place = Place("", f.get("title") or "", f["lat"], f["lon"])
        else:
            self.pending = intent
            yield {"say": answers.FIXED["ask_origin"][L]}
            return
        yield {"status": answers.FIXED["searching"][L]}
        try:
            cons = await self.transit.connections(origin_query, dest_query, self._when(intent), intent.arrive_by)
        except TransitError:
            yield {"say": answers.FIXED["no_timetable"][L]}
            return
        if not cons:
            # a name the timetable does not know gets its own sentence: the caller can say it again
            try:
                known = await self.transit.find(dest_query) if not saved_to else True
            except TransitError:
                known = True
            yield {"say": answers.not_found(dest_name, L) if not known else answers.journey_sentences([], dest_name, L)[0]}
            return
        c0 = cons[0]
        spoken_dest = dest_name if saved_to else c0.destination.name or dest_name
        told = cons
        if intent.arrive_by:
            # "be there by 9": the last one that still arrives in time, not the first of the list
            by = self._when(intent)
            ok = [c for c in cons if by is None or c.arr_time <= by] or cons
            told = sorted(ok, key=answers.board_time, reverse=True)
        for s in answers.journey_sentences(told, spoken_dest, L):
            yield {"say": s}
        dest = Place(c0.destination.id, spoken_dest,
                     saved_to["lat"] if saved_to else c0.destination.lat,
                     saved_to["lon"] if saved_to else c0.destination.lon)
        origin = origin_place or c0.origin
        if origin_place and not origin_place.name:
            origin = Place("", c0.legs[0].dep_name if c0.legs else c0.origin.name, origin_place.lat, origin_place.lon)
        yield {"ui": [answers.connections_card(cons, dest, origin, L, here=not intent.origin and ctx.lat is not None)]}

    async def _departures(self, intent: Intent) -> AsyncIterator[Event]:
        L, ctx = self.lang, self.context
        cats, number = _vehicle_filter(intent.vehicle)
        try:
            if intent.stop:
                place = await self.transit.find(intent.stop)
                if not place:
                    yield {"say": answers.not_found(intent.stop, L)}
                    return
                candidates = [place]
            elif ctx.lat is not None and ctx.lon is not None:
                # a tram asked for: the nearest stop may be a bus stop only, so the next few are looked at too
                candidates = await self.transit.nearby(ctx.lat, ctx.lon, 4 if cats else 1)
            else:
                candidates = []
            if not candidates:
                self.pending = intent
                yield {"say": answers.FIXED["ask_stop"][L]}
                return
            yield {"status": answers.FIXED["searching"][L]}
            found, deps = None, []
            for place in candidates:
                at, all_deps = await self.transit.departures(place.id or place.name, self._when(intent),
                                                             limit=30 if cats else 12)
                chosen = [d for d in all_deps if d.category.upper() in cats
                          and (number is None or d.line.split()[-1:] == [number])] if cats else all_deps
                if chosen or not cats:
                    found, deps = at or place, chosen
                    break
        except TransitError:
            yield {"say": answers.FIXED["no_timetable"][L]}
            return
        if found is None:
            yield {"say": answers.no_vehicle(intent.vehicle or "", candidates[0].name if intent.stop else None, L)}
            return
        deps = deps[:6]
        for s in answers.departures_sentences(found, deps, L, self.now()):
            yield {"say": s}
        yield {"ui": [answers.departures_card(found, deps, L)]}

    async def _question(self, text: str) -> AsyncIterator[Event]:
        L = self.lang
        cards = knowledge.match(text)
        if not cards:
            yield {"say": answers.FIXED["dont_know"][L]}
            yield {"say": answers.FIXED["hint"][L]}
            return
        best = cards[0]
        sentences = split_sentences(best.text[L])
        if self.llm is not None:
            notes = "\n".join(f"- {c.text[L]} (source: {c.source})" for c in cards)
            try:
                reply = await self.llm.chat(
                    [{"role": "system", "content": QUESTION_PROMPT.format(language=answers.LANG_NAMES[L], notes=notes)},
                     {"role": "user", "content": text}], max_tokens=220, temperature=0.2)
                allowed = _numbers(notes) | _numbers(text)
                said = split_sentences(re.sub(r"[*_#`]", "", reply))[:3]
                # the number guard: a number the notes do not have means the model made it up
                if said and _numbers(" ".join(said)) <= allowed:
                    sentences = said
            except LLMError:
                pass
        for s in sentences:
            yield {"say": s}
        yield {"ui": [{"type": "info", "id": best.id, "title": best.source, "body": best.text[L], "url": best.url}]}
