"""Reading a question: what the caller wants (a journey, departures, a question about travelling) and the places and
time in it. Apertus reads it when it is configured (one short call, JSON out); rules read it otherwise, and whenever
the model fails or answers something that is not the JSON asked for. Nothing here looks anything up.
"""
from __future__ import annotations

import re
import unicodedata
from dataclasses import dataclass, field
from typing import Literal

from .llm import LLM, LLMError, first_json_object

Kind = Literal["journey", "departures", "question", "greeting", "thanks", "off_topic"]
KINDS: tuple[Kind, ...] = ("journey", "departures", "question", "greeting", "thanks", "off_topic")
LANGS = ("de", "fr", "it", "en")


@dataclass
class Intent:
    kind: Kind
    #: where from; None: where the caller is (their position), or not said
    origin: str | None = None
    destination: str | None = None
    #: the stop whose departures are asked for; None: the nearest
    stop: str | None = None
    #: "HH:MM", or None for now
    time: str | None = None
    #: 0 today, 1 tomorrow, 2 the day after
    day: int = 0
    arrive_by: bool = False
    #: the hour said could be in the morning or the evening ("um 7"): the next one that has not passed is meant
    open_hour: bool = False
    #: the line or kind of vehicle asked about ("Bus", "S 3"), when one is named
    vehicle: str | None = None
    notes: list[str] = field(default_factory=list)


# ------------------------------------------------------------------ language

_WORDS = {
    "de": {"ich", "nach", "von", "wie", "wann", "der", "die", "das", "nächste", "naechste", "zug", "fährt", "faehrt",
           "bitte", "komme", "abfahrt", "abfahrten", "gleis", "billett", "uhr", "morgen", "heute", "wo", "isch",
           "chume", "wänn", "goht", "fahrt", "mit", "und", "zum", "zur"},
    "fr": {"je", "de", "pour", "à", "comment", "quand", "le", "la", "prochain", "train", "aller", "voie", "billet",
           "demain", "aujourd'hui", "où", "est", "vers", "départ", "départs", "heures", "merci", "bonjour"},
    "it": {"io", "da", "per", "come", "quando", "il", "la", "prossimo", "treno", "andare", "binario", "biglietto",
           "domani", "oggi", "dove", "partenza", "partenze", "grazie", "buongiorno", "arrivare", "vado"},
    "en": {"i", "from", "to", "how", "when", "the", "next", "train", "get", "go", "platform", "ticket", "tomorrow",
           "today", "where", "departures", "please", "thanks", "hello", "bus", "tram", "do", "can", "my"},
}


def guess_lang(text: str, default: str = "de") -> str:
    """The language of a typed question, from its common words. `default` when nothing tells."""
    words = re.findall(r"[a-zàâäçéèêëîïôöùûüß']+", text.lower())
    scores = {lang: sum(w in vocab for w in words) for lang, vocab in _WORDS.items()}
    best = max(scores, key=lambda k: scores[k])
    return best if scores[best] > 0 and list(scores.values()).count(scores[best]) == 1 else default


# ------------------------------------------------------------------ rules

def _fold(s: str) -> str:
    return unicodedata.normalize("NFC", s).strip()


_FILLER = re.compile(
    r"\b(bitte|please|s'il (?:te|vous) pla[iî]t|per favore|jetzt|now|maintenant|adesso|heute|today|aujourd'hui|oggi|"
    r"morgen|tomorrow|demain|domani|übermorgen|ubermorgen|gleich|right now|fahren|gehen|go|aller|andare|kommen|"
    r"komme|chume|reisen|travel|voyager|viaggiare|mit dem (?:zug|bus|tram)|by (?:train|bus|tram)|en (?:train|bus|tram)|"
    r"in (?:treno|bus|tram)|am schnellsten|fastest|le plus vite)\b", re.I)
_TIME_TAIL = re.compile(
    r"(?:\b(?:um|at|à|a|alle|ab|for|pour|per|to arrive|ankunft|bis|by|avant|entro)\s+\d{1,2}(?:[:.h]\d{2})?\b"
    r"|\b\d{1,2}[:.h]\d{2}\b|\b\d{1,2}\s*(?:uhr|h|o'clock|am|pm|heures|ore)\b).*$", re.I)


def _clean_place(s: str | None) -> str | None:
    if not s:
        return None
    s = _TIME_TAIL.sub("", s) if re.search(r"\d", s) else s
    s = _FILLER.sub(" ", s)
    s = re.sub(r"^(?:dem|der|den|die|das|le|la|les|l'|il|lo|the)\s+", "", s.strip(), flags=re.I)
    s = re.sub(r"[?!.;:]+", " ", s)
    s = re.sub(r"\s+", " ", s).strip(" -,")
    return s or None


_HERE = re.compile(r"^(?:hier|here|ici|qui|da|do|mir|my (?:position|location)|meinem standort|ma position|"
                   r"la mia posizione)$", re.I)


def _place_or_here(s: str | None) -> str | None:
    s = _clean_place(s)
    return None if s is None or _HERE.match(s) else s


_EVENING = re.compile(r"\b(abends?|am abig|znacht|nachmittags?|tonight|evening|afternoon|soir|après-midi|apres-midi|"
                      r"stasera|sera|pomeriggio)\b")
_MORNING = re.compile(r"\b(morgens|am morgen|vormittags?|früh|frueh|morning|matin|mattina|nachts|in der nacht)\b")


def read_time(text: str) -> tuple[str | None, int, bool]:
    """(HH:MM or None, day offset, arrive by) said in a question."""
    time, day, arrive, _ = read_time_open(text)
    return time, day, arrive


def read_time_open(text: str) -> tuple[str | None, int, bool, bool]:
    """read_time, and whether the hour could be in the morning or the evening ("um 7": no am/pm, no 19:00)."""
    t = text.lower()
    day = 2 if re.search(r"übermorgen|ubermorgen|après-demain|apres-demain|dopodomani|day after tomorrow", t) else \
        1 if re.search(r"\b(morgen|tomorrow|demain|domani|moorn|morn)\b", t) else 0
    arrive = bool(re.search(r"\b(ankommen|ankunft|sein|si|be there|be in|be at|arrive (?:by|at|before)|by \d|"
                            r"arriver (?:avant|à \d|a \d)|être à|etre a|au plus tard|essere a|entro|al più tardi|"
                            r"spätestens|spaetestens|bis um|at the latest)\b", t))
    m = re.search(r"\b(?:um|at|à|a|alle|ab|vor|bis|by|avant|entro|for|pour|per)\s+(\d{1,2})(?:[:.h](\d{2}))?"
                  r"\s*(uhr|h|heures?|ore|o'clock|am|pm)?\b", t) or \
        re.search(r"\b(\d{1,2})[:.h](\d{2})\s*(am|pm)?\b", t) or re.search(r"\b(\d{1,2})\s*(uhr|heures?|ore|o'clock|am|pm)\b", t)
    if not m:
        return None, day, arrive, False
    hour = int(m.group(1))
    minute = int(m.group(2)) if m.lastindex and m.lastindex >= 2 and m.group(2) and m.group(2).isdigit() else 0
    suffix = (m.group(m.lastindex) or "") if m.lastindex else ""
    if suffix == "pm" and hour < 12:
        hour += 12
    if suffix == "am" and hour == 12:
        hour = 0
    evening = suffix != "am" and bool(_EVENING.search(t))
    if evening and 1 <= hour < 12:
        hour += 12
    if not (0 <= hour <= 23 and 0 <= minute <= 59):
        return None, day, arrive, False
    open_hour = 1 <= hour <= 12 and suffix not in ("am", "pm") and not evening and not _MORNING.search(t)
    return f"{hour:02d}:{minute:02d}", day, arrive, open_hour


# "to" before a verb starts an infinitive ("I want to go to Basel"), not the way to a place
_TO = (r"to(?!\s+(?:go|get|travel|come|ride|head|reach|be|take|catch|make|know|find|see|visit|leave|arrive|drive|"
       r"buy|book|reserve|pay|use|bring|change|cancel|validate|show|do|have|ask|check|board|carry|take|stamp)\b)")
_POUR = r"pour(?!\s+(?:un|une|le|la|les|des|mon|ma|mes|moi|toi|lui|combien|quoi)\b)"
_ZU = r"zu(?!\s+(?:den|dem|der|einem|einer|meinem|meiner|diesem|dieser)\b)"
_JOURNEY = [
    # (must) be in Y (by ...)
    re.compile(r"\b(?:sein|be|être|etre|essere)\s+(?:in|at|à|a|au)\s+(?P<d>.+)$", re.I),
    # (a place: a word of letters after "in " or "z'", not running over another "in ": "in 2 Stunden in Bern sein")
    re.compile(r"(?:\b(?:in|à|a|au)\s+|\bz')(?P<d>[^\W\d_](?:(?!\b(?:in|à|au)\s)[\w .,'-])*?)\s+"
               r"(?:sein|si|être|etre|essere)\b", re.I),
    # from X to Y
    re.compile(rf"\b(?:von|vo|ab|from|de|depuis|da|dalla|dal)\s+(?P<o>.+?)\s+(?:nach|uf|{_TO}|à|a|au|aux|jusqu'à|fino a|"
               r"zum|zur|zu|in die|in den|ins|bis)\s+(?P<d>.+)$", re.I),
    # to Y from X
    re.compile(rf"\b(?:nach|uf|{_TO}|à|a|zum|zur|{_ZU})\s+(?P<d>.+?)\s+(?:von|vo|ab|from|de|depuis|da|dalla)\s+(?P<o>.+)$",
               re.I),
    # (how do I get) to Y
    re.compile(rf"\b(?:nach|uf|{_TO}|zum|zur|{_ZU}|in die|ins|jusqu'à|pour aller à|pour aller au|{_POUR}|aller à|aller au|"
               r"vers|per andare a|per andare al|andare a|verso)\s+(?P<d>.+)$", re.I),
    # (come) arrivo a Y, je vais à Y, wie komme ich an den Y
    re.compile(r"\b(?:arrivo|arrivare|arriva|vado|vai|va|vais|vas|arriver|arrive|komme|kommen|komm|chume|gehe|fahre)"
               r"\s+(?:ich\s+|i\s+)?(?:a|à|al|alla|allo|all'|au|aux|an den|an die|ans|auf den|auf die)\s+(?P<d>.+)$", re.I),
]
_SAVED = re.compile(
    r"(?P<h>\b(?:nach hause|heim|hei|get home|go home|going home|(?<!at )home\b(?!\s+\w)|rentrer|chez moi|à la maison|"
    r"a casa|tornare a casa))|(?P<w>\b(?:zur arbeit|is büro|ins büro|to work|to the office|au travail|au bureau|"
    r"al lavoro|in ufficio))", re.I)
_DEPARTURES = re.compile(
    r"\b(abfahrt|abfahrten|abfahrtszeiten|fährt|faehrt|goht|departures?|leaves?|départs?|part|partenz[ae]|parte|"
    r"nächste[rn]?|naechste[rn]?|next|prochain|prochaine|prossim[oa]|stationboard)\b", re.I)
_STOP = re.compile(r"\b(?:ab|von|vo|at|from|de|à|da|alla|dalla|in|bei|vor)\s+(?:der haltestelle\s+|the stop\s+|"
                   r"l'arrêt\s+|la fermata\s+)?(?P<s>[^\W\d_][\w .,'-]+?)\s*[?.!]*$", re.I)
_VEHICLE = re.compile(r"\b(zug|train|treno|bus|tram|s-bahn|postauto|car postal|autopostale|schiff|boat|bateau|"
                      r"battello|ic|ir|re|s ?\d+|bus ?\d+|tram ?\d+)\b", re.I)
_GREETING = re.compile(r"^\s*(hallo|hoi|grüezi|gruezi|salü|salut|hello|hi|hey|bonjour|buongiorno|ciao|"
                       r"guten (?:tag|morgen|abend))\b[\s!.,]*(santi|cassie)?[\s!.,]*$", re.I)
_THANKS = re.compile(r"^\s*(danke|merci|thank you|thanks|grazie|vielen dank|merci vielmal)\b", re.I)
_TRANSIT_WORDS = re.compile(
    r"\b(zug|züge|bahn|bus|tram|billett|ticket|fahrkarte|halbtax|ga|abo|gleis|perron|bahnhof|haltestelle|velo|hund|"
    r"verspätung|verspaetung|anschluss|umsteigen|fahrplan|sbb|cff|ffs|bls|postauto|train|billet|voie|quai|gare|arrêt|"
    r"retard|correspondance|abonnement|demi-tarif|treno|biglietto|binario|stazione|fermata|ritardo|coincidenza|"
    r"platform|station|stop|delay|connection|half[- ]fare|travelcard|travel pass|luggage|gepäck|bagages|bagagli|"
    r"bike|vélo|bici|dog|chien|cane|lost|verloren|perdu|perso|wheelchair|rollstuhl|fauteuil|sedia a rotelle|"
    r"santiago|3d|ar|app|night|nacht|nuit|notte|child|kinder|enfant|bambini|refund|rückerstattung|remboursement|"
    r"rimborso|compensation|entschädigung)\b", re.I)


def read_rules(text: str) -> Intent:
    t = _fold(text)
    time, day, arrive, open_hour = read_time_open(t)
    vehicle_m = _VEHICLE.search(t)
    vehicle = vehicle_m.group(1) if vehicle_m else None
    if _GREETING.match(t):
        return Intent("greeting")
    if _THANKS.match(t):
        return Intent("thanks")
    asks_departures = bool(_DEPARTURES.search(t))
    saved = _SAVED.search(t)
    if saved and not re.search(r"\b(?:von|from|de|da)\s+(?:zu hause|home|chez moi|casa)\b", t, re.I):
        said_from = re.search(r"\b(?:von|vo|ab|from|depuis|dalla|dal|de|da)\s+(?P<o>.+?)\s*"
                              r"(?:\b(?:nach|to|à|a|au|zur|zum|ins|is|al|in|chez)\s*)?$", t[:saved.start()], re.I)
        return Intent("journey", origin=_place_or_here(said_from.group("o")) if said_from else None,
                      destination="home" if saved.group("h") else "work", time=time, day=day,
                      arrive_by=arrive, open_hour=open_hour, vehicle=vehicle)
    for i, pat in enumerate(_JOURNEY):
        m = pat.search(t)
        if not m:
            continue
        dest = _clean_place(m.group("d"))
        origin = _place_or_here(m.group("o")) if "o" in m.groupdict() and m.group("o") else None
        if dest and not _HERE.match(dest):
            return Intent("journey", origin=origin, destination=dest, time=time, day=day, arrive_by=arrive,
                          open_hour=open_hour, vehicle=vehicle)
    if asks_departures:
        m = _STOP.search(t)
        stop = _place_or_here(m.group("s")) if m else None
        return Intent("departures", stop=stop, time=time, day=day, open_hour=open_hour, vehicle=vehicle)
    if _TRANSIT_WORDS.search(t):
        return Intent("question")
    return Intent("off_topic")


# ------------------------------------------------------------------ Apertus

READ_PROMPT = """You read what a passenger said to Santi, the voice assistant of Santiago, a Swiss public transport app.
The words come from speech recognition: Swiss German is written as Standard German and may contain mistakes.
Reply with ONE JSON object and nothing else:
{"kind": "journey" | "departures" | "question" | "greeting" | "thanks" | "off_topic",
 "origin": place or null, "destination": place or null, "stop": place or null,
 "time": "HH:MM" or null, "day": 0 | 1 | 2, "arrive_by": true | false, "vehicle": string or null}
Rules:
- journey: the passenger wants to travel somewhere. origin is null when they leave from where they are ("hier", "here").
- departures: what leaves from a stop soon. stop is null for the stop nearest to them.
- question: anything else about travelling by public transport in Switzerland or about the Santiago app
  (tickets, fares, travelcards, luggage, bikes, dogs, accessibility, delays, lost property, the app's features).
- off_topic: anything not about public transport or the app.
- Places exactly as said, corrected only for obvious recognition errors of Swiss place names ("Zürich HB", "Bern Bahnhof").
- day: 0 today, 1 tomorrow, 2 the day after tomorrow. arrive_by: true when they must ARRIVE by the time.
- Never invent a place or a time that was not said."""


def _valid(obj: dict) -> Intent | None:
    kind = obj.get("kind")
    if kind not in KINDS:
        return None

    def s(key: str) -> str | None:
        v = obj.get(key)
        return v.strip()[:80] if isinstance(v, str) and v.strip() and v.strip().lower() not in ("null", "none") else None

    time = s("time")
    if time and not re.fullmatch(r"([01]?\d|2[0-3]):[0-5]\d", time):
        time = None
    elif time:
        h, m = time.split(":")
        time = f"{int(h):02d}:{m}"
    day = obj.get("day")
    day = day if isinstance(day, int) and 0 <= day <= 2 else 0
    origin = s("origin")
    if origin and _HERE.match(origin):
        origin = None
    stop = s("stop")
    if stop and _HERE.match(stop):
        stop = None
    return Intent(kind, origin=origin, destination=s("destination"), stop=stop, time=time, day=day,
                  arrive_by=obj.get("arrive_by") is True, vehicle=s("vehicle"))


async def read(text: str, llm: LLM | None) -> Intent:
    """The model's reading when it gives a usable one, else the rules'. A journey without a destination is not one."""
    ruled = read_rules(text)
    if llm is None:
        return ruled
    try:
        reply = await llm.chat([{"role": "system", "content": READ_PROMPT}, {"role": "user", "content": text}],
                               fast=True, max_tokens=160, temperature=0.0)
    except LLMError:
        ruled.notes.append("reader: model failed, rules used")
        return ruled
    obj = first_json_object(reply)
    intent = _valid(obj) if obj else None
    if intent is None:
        ruled.notes.append("reader: no usable JSON, rules used")
        return ruled
    if intent.kind == "journey" and not intent.destination:
        intent.destination = ruled.destination
        if not intent.destination:
            intent.notes.append("reader: journey without destination")
    # a time the model made up is not kept: it has to be in the words (digits or a time word)
    if intent.time and not re.search(r"\d|uhr|heure|ore|o'clock|halb|viertel|midi|mezzogiorno|noon", text, re.I):
        intent.time = None
    intent.open_hour = ruled.open_hour and intent.time == ruled.time
    return intent
