package app.omniroute.santiago.i18n

/**
 * Offline German (Swiss spelling), French and Italian text for stops, departures, trains, journeys, live trip
 * following, stations (floors, platforms, step-by-step walks) and sign matching.
 * Format and rules: see [NativeStringsCore].
 */
internal object NativeStringsTransit {
    /** Search, stops, vehicles, departures, journeys and trip following. */
    const val TRIPS: String = """
# Search and places
Choose on map || Auf der Karte wählen || Choisir sur la carte || Scegli sulla mappa
Explore || Entdecken || Explorer || Esplora
Favorites || Favoriten || Favoris || Preferiti
No results found || Keine Ergebnisse gefunden || Aucun résultat || Nessun risultato
Offline. Showing stops saved on this device. || Offline. Auf diesem Gerät gespeicherte Haltestellen werden angezeigt. || Hors ligne. Affichage des arrêts enregistrés sur cet appareil. || Offline. Vengono mostrate le fermate salvate su questo dispositivo.
Show less || Weniger anzeigen || Afficher moins || Mostra meno
Show more || Mehr anzeigen || Afficher plus || Mostra altro
home || Zuhause || domicile || casa
Search stops || Haltestellen suchen || Rechercher des arrêts || Cerca fermate
Line, direction or next stop || Linie, Richtung oder nächste Haltestelle || Ligne, direction ou prochain arrêt || Linea, direzione o prossima fermata
Nearby departures || Abfahrten in der Nähe || Départs à proximité || Partenze nelle vicinanze
Nearby stops || Haltestellen in der Nähe || Arrêts à proximité || Fermate nelle vicinanze
Finding stops… || Haltestellen werden gesucht… || Recherche des arrêts… || Ricerca delle fermate…
No stops found || Keine Haltestellen gefunden || Aucun arrêt trouvé || Nessuna fermata trovata
Finding vehicles… || Fahrzeuge werden gesucht… || Recherche des véhicules… || Ricerca dei veicoli…
Could not load live vehicles. || Live-Fahrzeuge konnten nicht geladen werden. || Les véhicules en direct n’ont pas pu être chargés. || Impossibile caricare i veicoli in tempo reale.
No vehicles found nearby. Move the map or use your location. || Keine Fahrzeuge in der Nähe gefunden. Karte verschieben oder den Standort nutzen. || Aucun véhicule trouvé à proximité. Déplacez la carte ou utilisez votre position. || Nessun veicolo trovato nelle vicinanze. Sposta la mappa o usa la tua posizione.
Vehicles near the map centre || Fahrzeuge nahe der Kartenmitte || Véhicules près du centre de la carte || Veicoli vicino al centro della mappa
Save place || Ort speichern || Enregistrer le lieu || Salva luogo
Share || Teilen || Partager || Condividi
Unknown || Unbekannt || Inconnu || Sconosciuto
Accessible || Barrierefrei || Accessible || Accessibile
Limited access || Eingeschränkt zugänglich || Accès limité || Accesso limitato
Not accessible || Nicht barrierefrei || Non accessible || Non accessibile
Wheelchair || Rollstuhl || Fauteuil roulant || Sedia a rotelle
limited || eingeschränkt || limité || limitato
no || nein || non || no
yes || ja || oui || sì
# Journeys
Remind me when to leave || Erinnere mich an die Abfahrt || Me rappeler quand partir || Ricordami quando partire
Reminder set: cancel it || Erinnerung gesetzt: abbrechen || Rappel programmé : l’annuler || Promemoria impostato: annullalo
Bike reservation required || Veloreservation erforderlich || Réservation vélo obligatoire || Prenotazione bici obbligatoria
No bikes || Keine Velos || Vélos non admis || Biciclette non ammesse
Occupancy || Auslastung || Occupation || Occupazione
Runs about every {1}; times are approximate || Verkehrt etwa alle {1}; die Zeiten sind ungefähr || Circule environ toutes les {1} ; les horaires sont approximatifs || Circola circa ogni {1}; gli orari sono approssimativi
Change at the same platform || Am gleichen Gleis umsteigen || Changement sur la même voie || Cambio sullo stesso binario
{1} step down || {1} Stufe abwärts || {1} marche en descendant || {1} gradino in discesa
{1} step up || {1} Stufe aufwärts || {1} marche en montant || {1} gradino in salita
{1} steps down || {1} Stufen abwärts || {1} marches en descendant || {1} gradini in discesa
{1} steps up || {1} Stufen aufwärts || {1} marches en montant || {1} gradini in salita
# Departure board and train
Refresh || Aktualisieren || Actualiser || Aggiorna
not || nicht || pas || non
high || hoch || élevée || alta
low || tief || faible || bassa
moderate || mittel || moyenne || media
Add to home screen || Zum Startbildschirm hinzufügen || Ajouter à l’écran d’accueil || Aggiungi alla schermata Home
Later departures || Spätere Abfahrten || Départs suivants || Partenze successive
Bike || Velo || Vélo || Bici
Family || Familie || Famille || Famiglia
No matching class coach available || Kein passender Wagen dieser Klasse vorhanden || Aucune voiture de cette classe disponible || Nessuna carrozza di questa classe disponibile
No wheelchair coach in this class || In dieser Klasse gibt es keinen Rollstuhlwagen || Pas de voiture accessible en fauteuil roulant dans cette classe || Nessuna carrozza per sedie a rotelle in questa classe
This train splits on the way || Dieser Zug wird unterwegs geteilt || Ce train se sépare en route || Questo treno si divide lungo il percorso
At || Bei || À || A
Loading trip… || Fahrt wird geladen… || Chargement du trajet… || Caricamento del viaggio…
Runs about every || Verkehrt etwa alle || Circule environ toutes les || Circola circa ogni
Skipped || Ausgelassen || Non desservi || Saltata
# Following a trip
A ride on this journey is cancelled. || Eine Fahrt dieser Verbindung fällt aus. || Un trajet de cette correspondance est supprimé. || Una corsa di questo viaggio è soppressa.
By the live timetable || Nach dem Live-Fahrplan || D’après l’horaire en direct || In base all’orario in tempo reale
Details || Details || Détails || Dettagli
Following by GPS || Begleitung per GPS || Suivi par GPS || Seguito tramite GPS
Live || Live || En direct || In tempo reale
Looks like you are on || Du bist wohl in || Vous semblez être dans || Sembra che tu sia su
Looks like you are on another vehicle. || Du bist wohl in einem anderen Fahrzeug. || Vous semblez être dans un autre véhicule. || Sembra che tu sia su un altro veicolo.
Next stop || Nächster Halt || Prochain arrêt || Prossima fermata
Not enough time to change. || Zu wenig Zeit zum Umsteigen. || Pas assez de temps pour changer. || Tempo insufficiente per il cambio.
Platform changed || Gleis geändert || Voie modifiée || Binario modificato
Recenter || Zentrieren || Recentrer || Centra
Reroute || Neu routen || Recalculer || Ricalcola
Rerouting… || Route wird neu berechnet… || Recalcul en cours… || Ricalcolo in corso…
You are off the route. || Du bist abseits der Route. || Vous êtes hors de l’itinéraire. || Sei fuori percorso.
Your ride has left without you. || Deine Fahrt ist ohne dich abgefahren. || Votre trajet est parti sans vous. || La tua corsa è partita senza di te.
was || war || était || era
Keeps your position for the stop alert while the screen is off || Behält deinen Standort für die Haltestellenmeldung bei ausgeschaltetem Bildschirm || Garde votre position pour l’alerte d’arrêt lorsque l’écran est éteint || Mantiene la tua posizione per l’avviso di fermata a schermo spento
Trip in the background || Reise im Hintergrund || Trajet en arrière-plan || Viaggio in background
# Stations
All floors || Alle Ebenen || Tous les étages || Tutti i piani
Buildings || Gebäude || Bâtiments || Edifici
Choose || Wählen || Choisir || Scegli
Choose the other end of your walk. || Das andere Ende deines Fusswegs wählen. || Choisissez l’autre extrémité de votre trajet à pied. || Scegli l’altra estremità del tuo percorso a piedi.
Drag to look round. || Ziehen, um dich umzusehen. || Faites glisser pour regarder autour de vous. || Trascina per guardarti intorno.
Find your way: choose where you start and where you go, or tap a platform. || Weg finden: Start und Ziel wählen oder ein Gleis antippen. || Trouvez votre chemin : choisissez le départ et la destination, ou touchez une voie. || Trova la strada: scegli partenza e destinazione oppure tocca un binario.
Finding your way… || Weg wird gesucht… || Recherche de l’itinéraire… || Ricerca del percorso…
First person: heights from the model; walls and rooms are schematic. || Ego-Perspektive: Höhen aus dem Modell; Wände und Räume sind schematisch. || Première personne : hauteurs issues du modèle ; murs et pièces schématiques. || Prima persona: altezze dal modello; pareti e locali sono schematici.
In the station || Im Bahnhof || En gare || In stazione
In {1} m || In {1} m || Dans {1} m || Tra {1} m
Next step || Nächster Schritt || Étape suivante || Passo successivo
Open the station in the web app || Den Bahnhof in der Web-App öffnen || Ouvrir la gare dans l’application web || Apri la stazione nell’app web
Show it in the web app || In der Web-App anzeigen || L’afficher dans l’application web || Mostralo nell’app web
Other way || Anderer Weg || Autre chemin || Altro percorso
Start from || Start bei || Départ depuis || Parti da
Starts || Beginnt || Commence || Inizia
Step {1} || Schritt {1} || Étape {1} || Passo {1}
Step {1} of {2} || Schritt {1} von {2} || Étape {1} sur {2} || Passo {1} di {2}
Straight on || Geradeaus || Tout droit || Dritto
Taller floors || Höhere Ebenen || Étages plus hauts || Piani più alti
Tap a platform to start or end the walk there. || Ein Gleis antippen, um den Fussweg dort zu starten oder zu beenden. || Touchez une voie pour y commencer ou y terminer le trajet à pied. || Tocca un binario per iniziare o terminare lì il percorso a piedi.
The floors above are lifted away. || Die oberen Ebenen sind weggehoben. || Les étages supérieurs sont retirés. || I piani superiori sono sollevati.
The whole way · {1} steps || Der ganze Weg · {1} Schritte || Tout le trajet · {1} étapes || Tutto il percorso · {1} passi
Walk back {1} m || {1} m zurück gehen || Revenir de {1} m || Torna indietro di {1} m
Walk on {1} m || {1} m weitergehen || Continuer sur {1} m || Prosegui per {1} m
Where you are || Hier bist du || Vous êtes ici || Sei qui
Whole way || Ganzer Weg || Tout le trajet || Tutto il percorso
Zoom in || Vergrössern || Zoom avant || Ingrandisci
Zoom out || Verkleinern || Zoom arrière || Riduci
the fastest || die schnellste || la plus rapide || la più veloce
# Signs in stations
Departure board || Abfahrtstafel || Tableau des départs || Tabellone delle partenze
Nothing on this sign matches this station. || Nichts auf dieser Tafel passt zu diesem Bahnhof. || Rien sur ce panneau ne correspond à cette gare. || Nulla su questo cartello corrisponde a questa stazione.
On one of the platforms || An einem der Gleise || Sur l’une des voies || Su uno dei binari
Shop or service || Geschäft oder Dienstleistung || Commerce ou service || Negozio o servizio
Sign to platforms || Wegweiser zu den Gleisen || Panneau vers les voies || Indicazione per i binari
Sign to platform || Wegweiser zum Gleis || Panneau vers la voie || Indicazione per il binario
near the way there || nahe am Weg dorthin || près du chemin pour y aller || vicino alla strada per arrivarci
platform || Gleis || voie || binario
"""

    /** Newer trip, formation and indoor-position strings, plus French gaps in `src/i18n/fr.json` (German and Italian match the web files). */
    const val RECENT: String = """
# Formation, 3D platform, indoor position
Coach order not published yet || Wagenreihung noch nicht veröffentlicht || Composition des voitures pas encore publiée || Composizione del treno non ancora pubblicata
Coach order published from || Wagenreihung veröffentlicht ab || Composition des voitures publiée dès || Composizione del treno pubblicata dalle
Platform in 3D || Gleis in 3D || Voie en 3D || Binario in 3D
Indoor position || Position im Gebäude || Position à l’intérieur || Posizione all’interno
Floor unsure || Ebene unsicher || Étage incertain || Piano incerto
Read a sign || Tafel lesen || Lire un panneau || Leggi un cartello
This sign was already counted. || Diese Tafel wurde bereits gezählt. || Ce panneau a déjà été comptabilisé. || Questo cartello è già stato conteggiato.
or || oder || ou || o
, then || , dann || , puis || , poi
arrive || Ankunft || arrivée || arrivo
# Fares
Friends Day Pass for Youth (CHF {1} per group, shared equally) || Freunde-Tageskarte für Jugendliche (CHF {1} pro Gruppe, zu gleichen Teilen geteilt) || Carte journalière amis pour jeunes (CHF {1} par groupe, partagés à parts égales) || Carta giornaliera amici per giovani (CHF {1} per gruppo, divisi in parti uguali)
# French gaps (web files have de and it)
Not on its way yet: due to start at || Noch nicht unterwegs: Abfahrt planmässig um || Pas encore en route : départ prévu à || Non ancora in viaggio: partenza prevista alle
leaves from this side of the road || fährt auf dieser Strassenseite ab || part de ce côté de la route || parte da questo lato della strada
· has left || · ist abgefahren || · est parti || · è partito
GA Travelcard || GA || AG || AG
On platform || Auf Gleis || Sur la voie || Sul binario
places || Orte || lieux || luoghi
There is time for a flatter way: || Es ist Zeit für einen flacheren Weg: || Il y a le temps d’un chemin plus plat : || C’è tempo per un percorso più piano:
{1} escalators || {1} Rolltreppen || {1} escalators || {1} scale mobili
on foot || zu Fuss || à pied || a piedi
lifts || Lifte || ascenseurs || ascensori
from || ab || dès || da
Arrive || Ankunft || Arrivée || Arrivo
Then || Dann || Ensuite || Poi
Satellite || Satellit || Satellite || Satellite
"""
}
