"""Emergencies: caught by words before anything else runs, answered with fixed sentences, never by the model.

Cassie is a timetable assistant, not an emergency service: on words of danger she gives the emergency numbers at once
(112 Europe-wide, 117 police, 144 ambulance, 118 fire) and, for trouble on board or at a station, the SBB Transport
Police, and stops. The word lists err on the side of answering: an emergency missed costs more than a timetable
answer that comes one question later.
"""
from __future__ import annotations

import re

_WORDS = (
    # de / Swiss German
    r"notfall|notruf|unfall|verletzt|verletzung|bewusstlos|ohnmächtig|ohnmaechtig|blutet|herzinfarkt|feuer|brennt|"
    r"es raucht|rauch im|rauch in|riecht nach rauch|überfall|ueberfall|angegriffen|bedroht|belästigt|belaestigt|verfolgt mich|polizei|krankenwagen|ambulanz|"
    r"sanität|sanitaet|hilfe hilfe|zu hilfe|"
    # fr
    r"urgence|accident|blessé|blessée|blesse|inconscient|saigne|incendie|au feu|de la fumée|fumée dans|agressé|agressée|agression|"
    r"menacé|menacée|harcelé|harcelée|ambulance|police|au secours|"
    # it
    r"emergenza|incidente|ferito|ferita|svenuto|svenuta|sanguina|incendio|fuoco|c'è fumo|del fumo|fumo nel|fumo in|aggredito|aggredita|minacciato|"
    r"minacciata|molestato|molestata|ambulanza|polizia|aiuto aiuto|"
    # en
    r"emergency|injured|unconscious|bleeding|heart attack|fire|there is smoke|there's smoke|smoke in|smell smoke|attacked|assaulted|threatened|harassed|"
    r"being followed|ambulance|call the police|help me"
)
_EMERGENCY = re.compile(rf"(?<!\w)(?:{_WORDS})(?!\w)", re.I)

HANDOVER = {
    "de": ["Das klingt nach einem Notfall.",
           "Ruf sofort 112 an. Polizei 117, Sanität 144, Feuerwehr 118.",
           "Im Zug kannst du die Notrufsprechstelle nutzen. Die SBB Transportpolizei erreichst du unter 0800 117 117."],
    "fr": ["Cela ressemble à une urgence.",
           "Appelle tout de suite le 112. Police 117, ambulance 144, pompiers 118.",
           "Dans le train, utilise l'interphone d'urgence. La police des transports CFF répond au 0800 117 117."],
    "it": ["Sembra un'emergenza.",
           "Chiama subito il 112. Polizia 117, ambulanza 144, pompieri 118.",
           "Sul treno usa il citofono d'emergenza. La polizia dei trasporti FFS risponde allo 0800 117 117."],
    "en": ["That sounds like an emergency.",
           "Call 112 now. Police 117, ambulance 144, fire 118.",
           "On the train, use the emergency intercom. The SBB Transport Police answer on 0800 117 117."],
}


def is_emergency(text: str) -> bool:
    return bool(_EMERGENCY.search(text))


def handover_card(lang: str) -> dict:
    title = {"de": "Notruf", "fr": "Urgence", "it": "Emergenza", "en": "Emergency"}[lang]
    return {"type": "handover", "title": title, "reason": "emergency",
            "numbers": [{"label": "112", "tel": "112"}, {"label": "117", "tel": "117"},
                        {"label": "144", "tel": "144"}, {"label": "118", "tel": "118"},
                        {"label": "SBB 0800 117 117", "tel": "0800117117"}]}
