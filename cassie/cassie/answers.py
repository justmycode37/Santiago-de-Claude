"""The sentences Cassie says and the cards she shows, built by code from what the timetable answered.

The model never writes a time, a platform, a line or a number of changes: they are put into these sentences here, in
the caller's language (German, French, Italian, English). Sentences are short: they are spoken, one after the other.
"""
from __future__ import annotations

from datetime import datetime, timedelta

from .transit import Connection, Departure, Place

LANG_NAMES = {"de": "German", "fr": "French", "it": "Italian", "en": "English"}

# Kinds of vehicle as said aloud, from the timetable's categories
_VEHICLE = {
    "de": {"T": "Tram", "TRAM": "Tram", "B": "Bus", "BUS": "Bus", "NFB": "Bus", "NFT": "Tram", "M": "Metro",
           "BAT": "Schiff", "BAV": "Schiff", "FUN": "Standseilbahn", "PB": "Seilbahn", "GB": "Gondelbahn"},
    "fr": {"T": "tram", "TRAM": "tram", "B": "bus", "BUS": "bus", "NFB": "bus", "NFT": "tram", "M": "métro",
           "BAT": "bateau", "BAV": "bateau", "FUN": "funiculaire", "PB": "téléphérique", "GB": "télécabine"},
    "it": {"T": "tram", "TRAM": "tram", "B": "bus", "BUS": "bus", "NFB": "bus", "NFT": "tram", "M": "metro",
           "BAT": "battello", "BAV": "battello", "FUN": "funicolare", "PB": "funivia", "GB": "cabinovia"},
    "en": {"T": "tram", "TRAM": "tram", "B": "bus", "BUS": "bus", "NFB": "bus", "NFT": "tram", "M": "metro",
           "BAT": "boat", "BAV": "boat", "FUN": "funicular", "PB": "cable car", "GB": "gondola"},
}
_ROAD = {"T", "TRAM", "B", "BUS", "NFB", "NFT", "M"}


def spoken_line(line: str, category: str, lang: str) -> str:
    """'T 9' -> 'Tram 9', 'B 12' -> 'Bus 12', 'IC 1' stays."""
    cat = category.upper()
    name = _VEHICLE[lang].get(cat)
    if not name:
        return line
    rest = line[len(category):].strip() if line.upper().startswith(cat) else line
    return f"{name} {rest}".strip()


def _platform(platform: str, category: str, lang: str) -> str:
    if not platform:
        return ""
    road = category.upper() in _ROAD
    word = {"de": "Kante" if road else "Gleis", "fr": "quai" if road else "voie",
            "it": "corsia" if road else "binario", "en": "stand" if road else "platform"}[lang]
    return f", {word} {platform}"


def minutes(n: int, lang: str) -> str:
    one = n == 1
    return {"de": f"{n} Minute" if one else f"{n} Minuten", "fr": f"{n} minute" if one else f"{n} minutes",
            "it": f"{n} minuto" if one else f"{n} minuti", "en": f"{n} minute" if one else f"{n} minutes"}[lang]


def hhmm(t: datetime) -> str:
    return t.strftime("%H:%M")


def _changes(n: int, lang: str) -> str:
    if lang == "de":
        return "ohne Umsteigen" if n == 0 else "mit einem Umstieg" if n == 1 else f"mit {n} Umstiegen"
    if lang == "fr":
        return "sans changement" if n == 0 else "avec un changement" if n == 1 else f"avec {n} changements"
    if lang == "it":
        return "senza cambi" if n == 0 else "con un cambio" if n == 1 else f"con {n} cambi"
    return "with no change" if n == 0 else "with one change" if n == 1 else f"with {n} changes"


def board_time(c: Connection) -> datetime:
    """When the first ride leaves (the walk to it left out); the start for a walk only."""
    return c.legs[0].dep_time if c.legs else c.dep_time


def journey_sentences(cons: list[Connection], destination: str, lang: str) -> list[str]:
    if not cons:
        return [{"de": f"Ich habe keine Verbindung nach {destination} gefunden.",
                 "fr": f"Je n'ai trouvé aucune liaison pour {destination}.",
                 "it": f"Non ho trovato collegamenti per {destination}.",
                 "en": f"I found no connection to {destination}."}[lang]]
    c = cons[0]
    out: list[str] = []
    if not c.legs:
        out.append({"de": f"Nach {destination} gehst du am besten zu Fuss: {c.minutes} Minuten.",
                    "fr": f"Pour {destination}, le mieux est d'y aller à pied : {c.minutes} minutes.",
                    "it": f"Per {destination} conviene andare a piedi: {c.minutes} minuti.",
                    "en": f"To {destination} it's best to walk: {c.minutes} minutes."}[lang])
        return out
    leg = c.legs[0]
    line = spoken_line(leg.line, leg.category, lang)
    plat = _platform(leg.dep_platform, leg.category, lang)
    dep = hhmm(leg.dep_time)
    out.append({"de": f"Nach {destination}: Nimm um {dep} {line} ab {leg.dep_name}{plat}.",
                "fr": f"Pour {destination} : prends {line} à {dep} à {leg.dep_name}{plat}.",
                "it": f"Per {destination}: prendi {line} alle {dep} da {leg.dep_name}{plat}.",
                "en": f"To {destination}: take {line} at {dep} from {leg.dep_name}{plat}."}[lang])
    if (leg.dep_time - c.dep_time).total_seconds() >= 120:  # a walk to the stop first: when to leave
        start = hhmm(c.dep_time)
        out.append({"de": f"Geh dafür um {start} los.", "fr": f"Pour cela, pars à {start}.",
                    "it": f"Per questo, parti alle {start}.", "en": f"Leave at {start} to catch it."}[lang])
    arr, mins, ch = hhmm(c.arr_time), c.minutes, _changes(c.transfers, lang)
    m = minutes(mins, lang)
    out.append({"de": f"Du bist um {arr} dort, nach {m}, {ch}.",
                "fr": f"Tu arrives à {arr}, en {m}, {ch}.",
                "it": f"Arrivi alle {arr}, in {m}, {ch}.",
                "en": f"You arrive at {arr}, after {m}, {ch}."}[lang])
    if c.transfers and len(c.legs) > 1:
        nxt = c.legs[1]
        out.append({"de": f"In {nxt.dep_name} steigst du um auf {spoken_line(nxt.line, nxt.category, lang)}"
                          f"{_platform(nxt.dep_platform, nxt.category, lang)}.",
                    "fr": f"À {nxt.dep_name}, tu changes pour {spoken_line(nxt.line, nxt.category, lang)}"
                          f"{_platform(nxt.dep_platform, nxt.category, lang)}.",
                    "it": f"A {nxt.dep_name} cambi e prendi {spoken_line(nxt.line, nxt.category, lang)}"
                          f"{_platform(nxt.dep_platform, nxt.category, lang)}.",
                    "en": f"At {nxt.dep_name} you change to {spoken_line(nxt.line, nxt.category, lang)}"
                          f"{_platform(nxt.dep_platform, nxt.category, lang)}."}[lang])
    if c.delay_min > 0:
        d = c.delay_min
        out.append({"de": f"Er hat zurzeit {d} Minuten Verspätung.",
                    "fr": f"Il a actuellement {d} minutes de retard.",
                    "it": f"Al momento ha {d} minuti di ritardo.",
                    "en": f"It's currently running {d} minutes late."}[lang])
    later = [board_time(x) for x in cons[1:] if board_time(x) > leg.dep_time]
    if later:
        nxt_t = hhmm(min(later))
        out.append({"de": f"Die nächste Verbindung fährt um {nxt_t}.",
                    "fr": f"La liaison suivante part à {nxt_t}.",
                    "it": f"Il collegamento successivo parte alle {nxt_t}.",
                    "en": f"The next connection leaves at {nxt_t}."}[lang])
    return out


def departures_sentences(place: Place | None, deps: list[Departure], lang: str, now: datetime) -> list[str]:
    stop = place.name if place else {"de": "deiner Haltestelle", "fr": "ton arrêt", "it": "la tua fermata",
                                     "en": "your stop"}[lang]
    if not deps:
        return [{"de": f"Ab {stop} fährt gerade nichts.", "fr": f"Rien ne part de {stop} pour le moment.",
                 "it": f"Al momento non parte niente da {stop}.", "en": f"Nothing is leaving {stop} right now."}[lang]]
    parts = []
    for d in deps[:3]:
        line = spoken_line(d.line, d.category, lang)
        mins = max(0, round((d.time + timedelta(minutes=d.delay_min) - now).total_seconds() / 60))
        when = hhmm(d.time + timedelta(minutes=d.delay_min)) if mins > 20 else {"de": f"in {minutes(mins, lang)}" if mins else "jetzt",
                                               "fr": f"dans {minutes(mins, lang)}" if mins else "maintenant",
                                               "it": f"tra {minutes(mins, lang)}" if mins else "ora",
                                               "en": f"in {minutes(mins, lang)}" if mins else "now"}[lang]
        if mins > 20:
            when = {"de": f"um {when}", "fr": f"à {when}", "it": f"alle {when}", "en": f"at {when}"}[lang]
        parts.append({"de": f"{line} Richtung {d.direction} {when}", "fr": f"{line} direction {d.direction} {when}",
                      "it": f"{line} direzione {d.direction} {when}", "en": f"{line} to {d.direction} {when}"}[lang])
    head = {"de": f"Ab {stop}: ", "fr": f"Depuis {stop} : ", "it": f"Da {stop}: ", "en": f"From {stop}: "}[lang]
    return [head + "; ".join(parts) + "."]


# ------------------------------------------------------------------ cards for the screen

def _pl(p: Place | None) -> dict | None:
    return {"name": p.name, "lat": p.lat, "lon": p.lon} if p else None


def connections_card(cons: list[Connection], destination: Place | None, origin: Place | None, lang: str,
                     here: bool = False) -> dict:
    """`here`: the trip starts where the caller is (the app then plans from their position, not from a name)."""
    title = {"de": "Verbindungen", "fr": "Liaisons", "it": "Collegamenti", "en": "Connections"}[lang]
    frm = _pl(origin)
    if frm is not None:
        frm["here"] = here
    return {"type": "connections", "title": title, "from": frm, "to": _pl(destination),
            "items": [{"dep": hhmm(c.dep_time), "arr": hhmm(c.arr_time), "dep_ts": int(c.dep_time.timestamp()),
                       "minutes": c.minutes, "transfers": c.transfers, "delay": c.delay_min, "platform": c.platform,
                       "lines": c.lines, "categories": [leg.category for leg in c.legs],
                       "board": c.legs[0].dep_name if c.legs else c.origin.name} for c in cons]}


def departures_card(place: Place | None, deps: list[Departure], lang: str) -> dict:
    title = {"de": "Abfahrten", "fr": "Départs", "it": "Partenze", "en": "Departures"}[lang]
    return {"type": "departures", "title": title, "stop": _pl(place),
            "items": [{"time": hhmm(d.time), "ts": int(d.time.timestamp()), "line": d.line, "category": d.category,
                       "to": d.direction, "platform": d.platform, "delay": d.delay_min} for d in deps]}


# ------------------------------------------------------------------ fixed replies

FIXED = {
    "greeting": {"de": "Hoi! Ich bin Cassie. Wohin möchtest du fahren?",
                 "fr": "Salut ! Je suis Cassie. Où veux-tu aller ?",
                 "it": "Ciao! Sono Cassie. Dove vuoi andare?",
                 "en": "Hi! I'm Cassie. Where would you like to go?"},
    "thanks": {"de": "Gern geschehen. Gute Reise!", "fr": "Avec plaisir. Bon voyage !",
               "it": "Prego. Buon viaggio!", "en": "You're welcome. Have a good trip!"},
    "off_topic": {"de": "Da kann ich leider nicht helfen. Ich kenne mich mit Zug, Bus und Tram aus: frag mich zum "
                        "Beispiel, wie du nach Bern kommst.",
                  "fr": "Je ne peux malheureusement pas t'aider là-dessus. Je connais les trains, bus et trams : "
                        "demande-moi par exemple comment aller à Berne.",
                  "it": "Purtroppo qui non posso aiutarti. Conosco treni, bus e tram: chiedimi per esempio come "
                        "arrivare a Berna.",
                  "en": "Sorry, I can't help with that. I know trains, buses and trams: ask me, for example, how to "
                        "get to Bern."},
    "ask_destination": {"de": "Wohin möchtest du fahren?", "fr": "Où veux-tu aller ?", "it": "Dove vuoi andare?",
                        "en": "Where would you like to go?"},
    "ask_origin": {"de": "Von wo fährst du los?", "fr": "D'où pars-tu ?", "it": "Da dove parti?",
                   "en": "Where are you leaving from?"},
    "ask_stop": {"de": "Von welcher Haltestelle?", "fr": "De quel arrêt ?", "it": "Da quale fermata?",
                 "en": "From which stop?"},
    "no_timetable": {"de": "Der Fahrplan antwortet gerade nicht. Versuch es bitte gleich noch einmal.",
                     "fr": "L'horaire ne répond pas pour le moment. Réessaie dans un instant.",
                     "it": "L'orario non risponde al momento. Riprova tra poco.",
                     "en": "The timetable isn't answering right now. Please try again in a moment."},
    "not_heard": {"de": "Das habe ich nicht verstanden. Sag es bitte noch einmal.",
                  "fr": "Je n'ai pas compris. Peux-tu répéter ?",
                  "it": "Non ho capito. Puoi ripetere?",
                  "en": "I didn't catch that. Could you say it again?"},
    "dont_know": {"de": "Das weiss ich leider nicht sicher. In der SBB-App oder auf sbb.ch findest du es.",
                  "fr": "Je ne le sais pas avec certitude. Tu le trouveras dans l'app CFF ou sur sbb.ch.",
                  "it": "Non lo so con certezza. Lo trovi nell'app FFS o su sbb.ch.",
                  "en": "I don't know that for sure. You'll find it in the SBB app or on sbb.ch."},
    "no_saved": {"de": "Diesen Ort hast du in Santiago noch nicht gespeichert. Sag mir die Adresse oder die Haltestelle.",
                 "fr": "Tu n'as pas encore enregistré ce lieu dans Santiago. Dis-moi l'adresse ou l'arrêt.",
                 "it": "Non hai ancora salvato questo luogo in Santiago. Dimmi l'indirizzo o la fermata.",
                 "en": "You haven't saved that place in Santiago yet. Tell me the address or the stop."},
    "hint": {"de": "Frag mich nach einer Verbindung oder den nächsten Abfahrten.",
             "fr": "Demande-moi une liaison ou les prochains départs.",
             "it": "Chiedimi un collegamento o le prossime partenze.",
             "en": "Ask me for a connection or the next departures."},
    "searching": {"de": "Ich schaue nach.", "fr": "Je regarde.", "it": "Controllo.", "en": "Let me check."},
}


def no_vehicle(vehicle: str, stop: str | None, lang: str) -> str:
    v = vehicle.strip() or {"de": "Fahrzeug", "fr": "véhicule", "it": "mezzo", "en": "vehicle"}[lang]
    if stop:
        return {"de": f"Ab {stop} fährt gerade kein {v}.", "fr": f"Aucun {v} ne part de {stop} pour le moment.",
                "it": f"Al momento nessun {v} parte da {stop}.", "en": f"No {v} is leaving {stop} right now."}[lang]
    return {"de": f"In deiner Nähe fährt gerade kein {v}.", "fr": f"Aucun {v} ne part près de toi pour le moment.",
            "it": f"Al momento nessun {v} parte vicino a te.", "en": f"No {v} is leaving near you right now."}[lang]


def not_found(name: str, lang: str) -> str:
    return {"de": f"Ich finde keinen Ort, der {name} heisst. Kannst du ihn anders sagen?",
            "fr": f"Je ne trouve aucun lieu appelé {name}. Peux-tu le dire autrement ?",
            "it": f"Non trovo nessun luogo chiamato {name}. Puoi dirlo in un altro modo?",
            "en": f"I can't find a place called {name}. Could you say it another way?"}[lang]
