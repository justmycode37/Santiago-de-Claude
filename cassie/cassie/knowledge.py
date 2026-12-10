"""What Cassie knows about travelling in Switzerland and about the Santiago app, as short cards.

Each card is a few sentences in German, French, Italian and English, with where it comes from. A question is matched to
cards by words; with Apertus configured the matched cards are its only source (the model rephrases them for the
question), without it the best card is read out as it is. Cards are kept to things that change rarely; prices are
left out on purpose (they change, and the SBB app has the exact fare).
"""
from __future__ import annotations

import re
from dataclasses import dataclass


@dataclass(frozen=True)
class Card:
    id: str
    words: tuple[str, ...]
    text: dict[str, str]
    source: str
    url: str = ""


CARDS: tuple[Card, ...] = (
    Card("tickets", ("billett", "ticket", "fahrkarte", "kaufen", "buy", "billet", "acheter", "biglietto", "comprare",
                     "easyride", "lösen", "preis", "kostet", "cost", "price", "prix", "prezzo", "fare", "tarif"),
         {"de": "Billette kaufst du in der SBB-App, am Billettautomaten oder am Schalter. In Santiago hat jede Reise "
                "einen Link zum passenden SBB-Billett, dort siehst du auch den genauen Preis.",
          "fr": "Tu achètes les billets dans l'app CFF, au distributeur ou au guichet. Dans Santiago, chaque voyage a "
                "un lien vers le bon billet CFF, avec le prix exact.",
          "it": "I biglietti si comprano nell'app FFS, al distributore o allo sportello. In Santiago ogni viaggio ha "
                "un link al biglietto FFS giusto, con il prezzo esatto.",
          "en": "You buy tickets in the SBB app, at a ticket machine or at the counter. In Santiago every journey has "
                "a link to the right SBB ticket, where you also see the exact price."},
         "SBB, tickets", "https://www.sbb.ch"),
    Card("halbtax", ("halbtax", "half-fare", "half fare", "demi-tarif", "metà-prezzo", "metà prezzo", "halber preis",
                     "rabatt", "discount", "réduction", "sconto"),
         {"de": "Mit dem Halbtax-Abo fährst du ein Jahr lang zum halben Preis, auf den meisten Zügen, Bussen, Trams "
                "und Schiffen der Schweiz.",
          "fr": "Avec l'abonnement demi-tarif, tu voyages pendant un an à moitié prix sur la plupart des trains, bus, "
                "trams et bateaux de Suisse.",
          "it": "Con l'abbonamento metà-prezzo viaggi per un anno a metà prezzo sulla maggior parte di treni, bus, "
                "tram e battelli in Svizzera.",
          "en": "With the Half Fare travelcard you travel at half price for a year on most trains, buses, trams and "
                "boats in Switzerland."},
         "SBB, Half Fare travelcard", "https://www.sbb.ch"),
    Card("ga", ("ga", "generalabonnement", "general abonnement", "travelcard", "abonnement général", "abonnamento "
                "generale", "unlimited", "unbegrenzt", "illimité", "illimitato", "jahresabo"),
         {"de": "Mit dem GA, dem Generalabonnement, fährst du unbegrenzt auf fast dem ganzen öffentlichen Verkehr der "
                "Schweiz, ohne für jede Fahrt ein Billett zu lösen.",
          "fr": "Avec l'AG, l'abonnement général, tu voyages sans limite sur presque tous les transports publics "
                "suisses, sans acheter de billet pour chaque trajet.",
          "it": "Con l'AG, l'abbonamento generale, viaggi senza limiti su quasi tutti i trasporti pubblici svizzeri, "
                "senza comprare un biglietto per ogni viaggio.",
          "en": "With the GA travelcard you travel as much as you like on almost all public transport in Switzerland, "
                "without buying a ticket for each trip."},
         "SBB, GA travelcard", "https://www.sbb.ch"),
    Card("visitors", ("tourist", "tourism", "visitor", "swiss travel pass", "travel pass", "besucher", "touriste",
                      "turista", "holiday", "ferien", "vacances", "vacanze"),
         {"de": "Für Gäste, die nicht in der Schweiz wohnen, gibt es den Swiss Travel Pass: freie Fahrt auf Zug, Bus "
                "und Schiff für 3, 4, 6, 8 oder 15 Tage.",
          "fr": "Pour les visiteurs qui ne vivent pas en Suisse, il y a le Swiss Travel Pass : libre parcours en train, "
                "bus et bateau pendant 3, 4, 6, 8 ou 15 jours.",
          "it": "Per chi non vive in Svizzera c'è lo Swiss Travel Pass: viaggi liberi su treni, bus e battelli per "
                "3, 4, 6, 8 o 15 giorni.",
          "en": "For visitors who don't live in Switzerland there is the Swiss Travel Pass: unlimited travel by train, "
                "bus and boat for 3, 4, 6, 8 or 15 days."},
         "Swiss Travel System", "https://www.swisstravelsystem.com"),
    Card("children", ("kind", "kinder", "child", "children", "kids", "enfant", "enfants", "bambino", "bambini",
                      "junior", "baby", "familie", "family", "famille", "famiglia"),
         {"de": "Kinder unter 6 Jahren fahren in Begleitung gratis, von 6 Jahren bis zum 16. Geburtstag zum halben Preis. Mit der "
                "Junior-Karte oder der Kinder-Mitfahrkarte reisen sie mit einem Elternteil oder einer Begleitperson "
                "das ganze Jahr gratis mit.",
          "fr": "Les enfants de moins de 6 ans accompagnés voyagent gratuitement, de 6 ans jusqu'à leurs 16 ans à moitié prix. Avec "
                "la carte Junior ou la carte Enfant accompagné, ils voyagent gratuitement avec un parent ou un "
                "accompagnant toute l'année.",
          "it": "I bambini sotto i 6 anni accompagnati viaggiano gratis, dai 6 anni fino al 16° compleanno a metà prezzo. Con la carta "
                "Junior o la carta Accompagnamento bambini viaggiano gratis con un genitore o un accompagnatore "
                "tutto l'anno.",
          "en": "Children under 6 travel free with an adult, from 6 until their 16th birthday at half price. With the Junior or the "
                "Children's Co-Travel card they travel free all year with a parent or companion."},
         "SBB, children", "https://www.sbb.ch"),
    Card("bike", ("velo", "fahrrad", "bike", "bicycle", "vélo", "bici", "bicicletta", "e-bike", "trottinett",
                  "scooter"),
         {"de": "Für ein Velo im Zug brauchst du ein Velobillett oder eine Velo-Tageskarte. In vielen Fernverkehrszügen "
                "ist in der warmen Jahreszeit zusätzlich ein Veloplatz zu reservieren.",
          "fr": "Pour un vélo dans le train, il te faut un billet vélo ou une carte journalière vélo. Dans beaucoup de "
                "trains grandes lignes, il faut aussi réserver une place vélo pendant la belle saison.",
          "it": "Per una bici sul treno serve un biglietto bici o una carta giornaliera bici. Su molti treni a lunga "
                "percorrenza, nella bella stagione, bisogna anche riservare un posto bici.",
          "en": "A bike on the train needs a bike ticket or a bike day pass. On many long-distance trains you also "
                "have to reserve a bike space in the warmer months."},
         "SBB, bikes", "https://www.sbb.ch"),
    Card("dog", ("hund", "hunde", "dog", "dogs", "chien", "cane", "haustier", "pet", "animal", "katze", "cat"),
         {"de": "Kleine Hunde und Haustiere in einem Korb oder einer Tasche fahren gratis. Grössere Hunde brauchen ein "
                "Billett zum halben Preis, eine Hunde-Tageskarte oder ein Hunde-GA.",
          "fr": "Les petits chiens et animaux dans un panier ou un sac voyagent gratuitement. Les plus grands chiens "
                "ont besoin d'un billet à moitié prix ou d'une carte journalière pour chien ou d'un AG pour chien.",
          "it": "Cani piccoli e animali in una cesta o borsa viaggiano gratis. I cani più grandi hanno bisogno di un "
                "biglietto a metà prezzo, di una carta giornaliera per cani o di un AG per cani.",
          "en": "Small dogs and pets in a basket or bag travel free. Bigger dogs need a half-price ticket, a dog day "
                "pass or a dog GA travelcard."},
         "SBB, animals", "https://www.sbb.ch"),
    Card("access", ("rollstuhl", "wheelchair", "fauteuil", "sedia a rotelle", "rollator", "kinderwagen", "pram",
                    "poussette", "passeggino", "stufenlos", "step-free", "barrierefrei", "accessible", "accessibilité",
                    "accessibilità", "lift", "aufzug", "elevator", "ascenseur", "ascensore", "treppe", "stairs",
                    "handicap", "behinderung", "disability", "blind", "sehbehindert"),
         {"de": "In Santiago kannst du unter Einstellungen stufenlose Wege wählen, dann meidet die Route Treppen. Für "
                "Hilfe beim Ein- und Aussteigen ist das SBB Contact Center Handicap unter 0800 007 102 da.",
          "fr": "Dans Santiago, tu peux choisir des trajets sans marches dans les réglages, l'itinéraire évite alors "
                "les escaliers. Pour de l'aide à monter ou descendre, le Contact Center Handicap CFF répond au "
                "0800 007 102.",
          "it": "In Santiago puoi scegliere percorsi senza gradini nelle impostazioni, così il percorso evita le "
                "scale. Per aiuto a salire o scendere, il Contact Center Handicap FFS risponde allo 0800 007 102.",
          "en": "In Santiago you can choose step-free routes in Settings, so the route avoids stairs. For help getting "
                "on and off, the SBB Contact Center Handicap answers on 0800 007 102."},
         "SBB, travellers with a disability", "https://www.sbb.ch"),
    Card("lost", ("verloren", "vergessen", "lost", "forgot", "left", "perdu", "oublié", "perso", "dimenticato",
                  "fundbüro", "fundbuero", "lost property", "objets trouvés", "oggetti smarriti"),
         {"de": "Etwas im Zug oder am Bahnhof verloren? Melde es beim SBB Fundservice auf sbb.ch, dort wird es mit "
                "den gefundenen Sachen abgeglichen.",
          "fr": "Tu as perdu quelque chose dans le train ou à la gare ? Déclare-le au service des objets trouvés des "
                "CFF sur sbb.ch, il sera comparé aux objets trouvés.",
          "it": "Hai perso qualcosa sul treno o in stazione? Segnalalo al servizio oggetti smarriti delle FFS su "
                "sbb.ch, verrà confrontato con gli oggetti trovati.",
          "en": "Lost something on a train or at a station? Report it to SBB lost property on sbb.ch, where it is "
                "matched with what has been found."},
         "SBB, lost property", "https://www.sbb.ch"),
    Card("delay", ("verspätung", "verspaetung", "verspätet", "delay", "delayed", "late", "retard", "ritardo",
                   "entschädigung", "compensation", "refund", "rückerstattung", "remboursement", "rimborso",
                   "ausfall", "cancelled", "annulé", "soppresso", "anschluss verpasst", "missed"),
         {"de": "Santiago zeigt Verspätungen und Gleisänderungen live in deiner Reise. Kommst du mit Zug oder Bus "
                "mindestens eine Stunde zu spät an, kannst du einen Teil des Billettpreises zurückverlangen.",
          "fr": "Santiago affiche les retards et changements de voie en direct dans ton voyage. Si tu arrives au "
                "moins une heure en retard, tu peux demander le remboursement d'une partie du prix du billet.",
          "it": "Santiago mostra ritardi e cambi di binario in tempo reale nel tuo viaggio. Se arrivi con almeno "
                "un'ora di ritardo, puoi chiedere il rimborso di una parte del prezzo del biglietto.",
          "en": "Santiago shows delays and platform changes live in your journey. If you arrive at least an hour "
                "late, you can claim back part of the ticket price."},
         "Swiss passenger rights (SBB)", "https://www.sbb.ch"),
    Card("platform", ("sektor", "sector", "secteur", "settore", "wagen", "coach", "voiture", "carrozza", "erste "
                      "klasse", "first class", "première", "prima classe", "wo steige ich ein", "where do i board",
                      "voll", "full", "plein", "pieno", "auslastung"),
         {"de": "Die Buchstaben am Perron sind Sektoren: dort hält dein Wagen. Die 3D-Stationen von Santiago zeigen "
                "den Zug am Gleis, den Wagen mit dem kürzesten Weg, die Klassen und wie voll er sein wird.",
          "fr": "Les lettres sur le quai sont des secteurs : c'est là que s'arrête ta voiture. Les gares 3D de "
                "Santiago montrent le train à quai, la voiture au chemin le plus court, les classes et l'affluence.",
          "it": "Le lettere sul marciapiede sono settori: lì si ferma la tua carrozza. Le stazioni 3D di Santiago "
                "mostrano il treno al binario, la carrozza col percorso più breve, le classi e quanto sarà pieno.",
          "en": "The letters on the platform are sectors: that is where your coach stops. Santiago's 3D stations show "
                "the train at the platform, the coach with the shortest walk, the classes and how full it will be."},
         "Santiago, 3D stations", ""),
    Card("night", ("nacht", "night", "nuit", "notte", "spät", "late at night", "tard", "tardi", "nachtbus",
                   "night bus", "moonliner", "nightbird"),
         {"de": "In vielen Städten fahren am Freitag- und Samstagabend Nachtbusse und Nacht-S-Bahnen. Frag mich nach "
                "einer Verbindung mit Uhrzeit, dann suche ich sie dir.",
          "fr": "Dans beaucoup de villes, des bus et trains de nuit circulent le vendredi et le samedi soir. "
                "Demande-moi une liaison avec l'heure et je la cherche pour toi.",
          "it": "In molte città il venerdì e il sabato sera circolano bus e treni notturni. Chiedimi un collegamento "
                "con l'orario e lo cerco per te.",
          "en": "Many cities run night buses and night trains on Friday and Saturday nights. Ask me for a "
                "connection with a time and I'll look it up."},
         "Swiss timetable", ""),
    Card("santiago", ("santiago", "app", "kannst du", "can you", "peux-tu", "puoi", "was kann", "what can",
                      "funktion", "feature", "hilfe", "help", "aide", "aiuto", "3d", "ar", "kamera", "camera",
                      "draussen", "outside", "dehors", "fuori", "kälte", "cold", "regen", "rain"),
         {"de": "Ich bin Cassie, die Stimme von Santiago. Frag mich nach einer Verbindung, etwa: Wie komme ich nach "
                "Bern? Oder nach den nächsten Abfahrten. Santiago selbst plant Reisen mit live Verspätungen, zeigt "
                "Bahnhöfe in 3D, führt dich mit der AR-Kamera und findet mit Weniger draussen den Weg mit am wenigsten "
                "Warten im Freien.",
          "fr": "Je suis Cassie, la voix de Santiago. Demande-moi une liaison, par exemple : comment aller à Berne ? "
                "Ou les prochains départs. Santiago planifie tes voyages avec les retards en direct, montre les gares "
                "en 3D, te guide avec la caméra AR et trouve avec Moins dehors le trajet avec le moins d'attente "
                "dehors.",
          "it": "Sono Cassie, la voce di Santiago. Chiedimi un collegamento, per esempio: come arrivo a Berna? O le "
                "prossime partenze. Santiago pianifica i viaggi con i ritardi in tempo reale, mostra le stazioni in "
                "3D, ti guida con la fotocamera AR e con Meno fuori trova il percorso con meno attesa all'aperto.",
          "en": "I'm Cassie, Santiago's voice. Ask me for a connection, like: how do I get to Bern? Or for the next "
                "departures. Santiago itself plans trips with live delays, shows stations in 3D, guides you with the "
                "AR camera and, with Less outside, finds the trip with the least waiting outdoors."},
         "Santiago", ""),
)


def _norm(s: str) -> str:
    return re.sub(r"\s+", " ", s.lower())


def match(question: str, limit: int = 2) -> list[Card]:
    """The cards whose words are in the question, the best first (longer words count more: they are rarer)."""
    q = f" {_norm(question)} "
    scored = []
    for card in CARDS:
        score = sum(len(w) for w in card.words if re.search(rf"(?<![\w-]){re.escape(w)}(?![\w-])", q))
        if score:
            scored.append((score, card))
    scored.sort(key=lambda sc: -sc[0])
    return [c for _, c in scored[:limit]]


def card(card_id: str) -> Card:
    return next(c for c in CARDS if c.id == card_id)
