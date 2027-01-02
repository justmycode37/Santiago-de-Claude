package app.omniroute.santiago.i18n

/**
 * Offline German (Swiss spelling), French and Italian text for stops, departures, trains, journeys, live trip
 * following, stations (floors, platforms, step-by-step walks) and sign matching. Format and rules: see
 * [NativeStringsCore].
 */
internal object NativeStringsTransit {
    /** Search, stops, vehicles, departures, journeys and trip following. */
    const val TRIPS: String =
        """
# Search and places
3D stations when tilted || 3D-Bahnhöfe bei geneigter Karte || Gares en 3D lors de l’inclinaison || Stazioni 3D con la mappa inclinata
From above || Von oben || Vue d’en haut || Dall’alto
Platforms {1} || Gleise {1} || Voies {1} || Binari {1}
Level {1}, {2} || Ebene {1}, {2} || Niveau {1}, {2} || Livello {1}, {2}
Search for a station || Bahnhof suchen || Rechercher une gare || Cerca una stazione
No station of that name || Kein Bahnhof mit diesem Namen || Aucune gare de ce nom || Nessuna stazione con questo nome
Open 3D view: {1} || 3D-Ansicht öffnen: {1} || Ouvrir la vue en 3D : {1} || Apri la vista in 3D: {1}
Choose on map || Auf der Karte wählen || Choisir sur la carte || Scegli sulla mappa
Travel alone || Allein reisen || Voyager seul || Viaggia da solo
Explore || Entdecken || Explorer || Esplora
Favorites || Favoriten || Favoris || Preferiti
Results || Ergebnisse || Résultats || Risultati
Starred || Favoriten || Favoris || Preferiti
No results found || Keine Ergebnisse gefunden || Aucun résultat || Nessun risultato
Offline. Showing stops saved on this device. || Offline. Auf diesem Gerät gespeicherte Haltestellen werden angezeigt. || Hors ligne. Affichage des arrêts enregistrés sur cet appareil. || Offline. Vengono mostrate le fermate salvate su questo dispositivo.
Show less || Weniger anzeigen || Afficher moins || Mostra meno
Show more || Mehr anzeigen || Afficher plus || Mostra altro
See || Anzeigen || Voir || Vedi
Show || Anzeigen || Afficher || Mostra
Swiss grid {1} / {2} || Landeskoordinaten {1} / {2} || Coordonnées nationales {1} / {2} || Coordinate nazionali {1} / {2}
home || Zuhause || domicile || casa
Search stops || Haltestellen suchen || Rechercher des arrêts || Cerca fermate
Line, direction or next stop || Linie, Richtung oder nächste Haltestelle || Ligne, direction ou prochain arrêt || Linea, direzione o prossima fermata
Nearby departures || Abfahrten in der Nähe || Départs à proximité || Partenze nelle vicinanze
Showing departures near the map centre. || Abfahrten in der Nähe der Kartenmitte. || Départs à proximité du centre de la carte. || Partenze vicino al centro della mappa.
No stop within {1} km of you. || Keine Haltestelle im Umkreis von {1} km. || Aucun arrêt à moins de {1} km de vous. || Nessuna fermata entro {1} km da qui.
No stop within {1} km of the map’s centre. || Keine Haltestelle im Umkreis von {1} km um die Kartenmitte. || Aucun arrêt à moins de {1} km du centre de la carte. || Nessuna fermata entro {1} km dal centro della mappa.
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
Remind me when to leave || Ans Losgehen erinnern || Me rappeler quand partir || Ricordami quando partire
Reminder set: cancel it || Erinnerung gesetzt: abschalten || Rappel activé : l’annuler || Promemoria attivo: annullalo
Bike reservation required || Veloreservation erforderlich || Réservation vélo obligatoire || Prenotazione bici obbligatoria
No bikes || Keine Velos || Vélos non admis || Biciclette non ammesse
Occupancy || Auslastung || Occupation || Occupazione
Runs about every {1}; times are approximate || Verkehrt etwa alle {1}; die Zeiten sind ungefähr || Circule environ toutes les {1} ; les horaires sont approximatifs || Circola circa ogni {1}; gli orari sono approssimativi
Change at the same platform || Am selben Gleis umsteigen || Correspondance sur la même voie || Cambio allo stesso binario
Change to || Umsteigen: || Correspondance vers || Cambio:
tight || knapp || juste || stretto
there {1} || dort {1} || arrivée {1} || arrivo {1}
then || dann || puis || poi
also || auch || aussi || anche
Previous month || Vorheriger Monat || Mois précédent || Mese precedente
Next month || Nächster Monat || Mois suivant || Mese successivo
Date || Datum || Date || Data
Hour || Stunde || Heure || Ora
Minute || Minute || Minute || Minuto
Increase hour || Eine Stunde später || Avancer d’une heure || Aggiungi un’ora
Decrease hour || Eine Stunde früher || Reculer d’une heure || Togli un’ora
Increase minute || Eine Minute später || Avancer d’une minute || Aggiungi un minuto
Decrease minute || Eine Minute früher || Reculer d’une minute || Togli un minuto
Clocks move forward at this time. Resolved as {1}. || Die Uhr wird zu dieser Zeit vorgestellt. Es gilt {1}. || L’heure change à ce moment-là. Heure retenue : {1}. || A quest’ora si passa all’ora legale. Orario impostato: {1}.
minute || Minute || minute || minuto
minutes || Minuten || minutes || minuti
late || Verspätung || de retard || di ritardo
early || früher || d’avance || di anticipo
and {1} more || und {1} weitere || et {1} de plus || e altri {1}
Stop following the trip || Reise nicht mehr mitverfolgen || Ne plus suivre le trajet || Smetti di seguire il viaggio
Already on || Bereits in || Déjà à bord de || Già a bordo di
since {1} || seit {1} || depuis {1} || da {1}
Then stops at || Hält danach in || S’arrête ensuite à || Poi ferma a
at || in || à || a
north || Norden || nord || nord
north-east || Nordosten || nord-est || nord-est
east || Osten || est || est
south-east || Südosten || sud-est || sud-est
south || Süden || sud || sud
south-west || Südwesten || sud-ouest || sud-ovest
west || Westen || ouest || ovest
north-west || Nordwesten || nord-ouest || nord-ovest
{1} step down || {1} Stufe hinunter || {1} marche à descendre || {1} gradino in discesa
{1} step up || {1} Stufe hinauf || {1} marche à monter || {1} gradino in salita
{1} steps down || {1} Stufen hinunter || {1} marches à descendre || {1} gradini in discesa
{1} steps up || {1} Stufen hinauf || {1} marches à monter || {1} gradini in salita
Next available connection || Nächste verfügbare Verbindung || Prochaine correspondance disponible || Prossimo collegamento disponibile
# Departure board and train
Refresh || Aktualisieren || Actualiser || Aggiorna
not || nicht || pas || non
high || hoch || élevée || alta
low || tief || faible || bassa
moderate || mittel || moyenne || media
Add to home screen || Zum Startbildschirm hinzufügen || Ajouter à l’écran d’accueil || Aggiungi alla schermata Home
Later departures || Spätere Abfahrten || Départs suivants || Partenze successive
Later departures could not be loaded. || Spätere Abfahrten konnten nicht geladen werden. || Les départs suivants n’ont pas pu être chargés. || Impossibile caricare le partenze successive.
No step-free departures in the next hours. || Keine stufenlosen Abfahrten in den nächsten Stunden. || Aucun départ sans marches dans les prochaines heures. || Nessuna partenza senza gradini nelle prossime ore.
Bike || Velo || Vélo || Bici
Family || Familie || Famille || Famiglia
No matching class coach available || Kein passender Wagen dieser Klasse vorhanden || Aucune voiture de cette classe disponible || Nessuna carrozza di questa classe disponibile
No wheelchair coach in this class || In dieser Klasse gibt es keinen Rollstuhlwagen || Pas de voiture accessible en fauteuil roulant dans cette classe || Nessuna carrozza per sedie a rotelle in questa classe
This train splits on the way || Dieser Zug wird unterwegs geteilt || Ce train se sépare en route || Questo treno si divide lungo il percorso
At || In || À || A
Loading trip… || Fahrt wird geladen… || Chargement du trajet… || Caricamento del viaggio…
Runs about every || Verkehrt etwa alle || Circule environ toutes les || Circola circa ogni
Skipped || Ausgelassen || Non desservi || Saltata
# Following a trip
A ride on this journey is cancelled. || Eine Fahrt dieser Verbindung fällt aus. || Un trajet de cette correspondance est supprimé. || Una corsa di questo viaggio è soppressa.
By the live timetable || Nach dem Live-Fahrplan || D’après l’horaire en direct || In base all’orario in tempo reale
Using planned times || Nach Fahrplan || D’après les horaires prévus || In base all’orario previsto
Details || Details || Détails || Dettagli
Following by GPS || Begleitung per GPS || Suivi par GPS || Seguito tramite GPS
Live || Echtzeit || En direct || In tempo reale
Looks like you are on || Du bist wohl in || Vous semblez être dans || Sembra che tu sia su
Looks like you are on a later {1} || Du bist wohl in einem späteren Fahrzeug: {1} || Vous semblez être dans un véhicule suivant : {1} || Sembra che tu sia su un mezzo successivo: {1}
Looks like you are on an earlier {1} || Du bist wohl in einem früheren Fahrzeug: {1} || Vous semblez être dans un véhicule précédent : {1} || Sembra che tu sia su un mezzo precedente: {1}
Looks like you are on another {1} || Du bist wohl in einem anderen Fahrzeug: {1} || Vous semblez être dans un autre véhicule : {1} || Sembra che tu sia su un altro mezzo: {1}
Looks like you are on another vehicle. || Du bist wohl in einem anderen Fahrzeug. || Vous semblez être dans un autre véhicule. || Sembra che tu sia su un altro veicolo.
Still on {1}? || Noch in diesem Fahrzeug: {1}? || Toujours à bord : {1} ? || Ancora a bordo: {1}?
Finding where you are… || Ihr Standort wird gesucht… || Recherche de votre position… || Ricerca della posizione…
Next stop || Nächster Halt || Prochain arrêt || Prossima fermata
Not enough time to change at {1} || Zu wenig Zeit zum Umsteigen in {1} || Pas assez de temps pour changer à {1} || Tempo insufficiente per cambiare a {1}
{1} leaves {2} || {1} fährt um {2} || {1} part à {2} || {1} parte alle {2}
{1} no longer stops at {2} || {1} hält nicht mehr in {2} || {1} ne s’arrête plus à {2} || {1} non ferma più a {2}
Board the section for {1}. Train splits at {2}. || Nehmen Sie den Zugteil nach {1}. Zugteilung in {2}. || Montez dans la partie du train pour {1}. Le train se sépare à {2}. || Salire sulla sezione del treno per {1}. Il treno si divide a {2}.
Stay in the section for {1}. Train splits at {2}. || Bleiben Sie im Zugteil nach {1}. Zugteilung in {2}. || Restez dans la partie du train pour {1}. Le train se sépare à {2}. || Restare nella sezione del treno per {1}. Il treno si divide a {2}.
Stay {1} || Aufenthalt {1} || Arrêt {1} || Sosta {1}
Via || Via || Via || Via
Via stop || Via-Halt || Arrêt via || Fermata via
Via stops || Via-Halte || Arrêts via || Fermate via
Via here || Via hier || Via ici || Via qui
Add a via stop || Via-Halt hinzufügen || Ajouter un arrêt via || Aggiungi una fermata via
Remove the via stop || Via-Halt entfernen || Retirer l’arrêt via || Rimuovi la fermata via
Move the via stop up || Via-Halt nach oben verschieben || Déplacer l’arrêt via vers le haut || Sposta in alto la fermata via
Move the via stop down || Via-Halt nach unten verschieben || Déplacer l’arrêt via vers le bas || Sposta in basso la fermata via
Minimum stay at the via stop || Mindestaufenthalt am Via-Halt || Temps d’arrêt minimal à l’arrêt via || Sosta minima alla fermata via
Yes || Ja || Oui || Sì
No stay || Kein Aufenthalt || Sans temps d’arrêt || Nessuna sosta
Tap the map to set the via stop || Auf die Karte tippen, um den Via-Halt festzulegen || Touchez la carte pour définir l’arrêt via || Toccare la mappa per impostare la fermata via
Couldn’t update the route. Try again. || Die Route konnte nicht aktualisiert werden. Erneut versuchen. || L’itinéraire n’a pas pu être actualisé. Réessayez. || Impossibile aggiornare il percorso. Riprovare.
{1} no longer gets you there in time: route not changed || {1} erreicht das Ziel nicht mehr rechtzeitig: Route nicht geändert || {1} ne permet plus d’arriver à temps : itinéraire inchangé || {1} non permette più di arrivare in tempo: percorso invariato
Have you been to {1}? || Waren Sie schon in {1}? || Êtes-vous déjà passé par {1} ? || Hai già fatto tappa a {1}?
A via stop is too close to the start or destination. Remove it, or choose one further away. || Ein Via-Halt liegt zu nah am Start oder am Ziel. Entfernen Sie ihn oder wählen Sie einen weiter entfernten. || Un arrêt via est trop proche du départ ou de la destination. Retirez-le ou choisissez-en un plus éloigné. || Una fermata via è troppo vicina alla partenza o alla destinazione. Rimuovila o scegline una più lontana.
Two via stops in a row are within walking distance of each other. Keep one of them, with a stay long enough for both. || Zwei Via-Halte hintereinander liegen in Gehdistanz zueinander. Behalten Sie einen davon, mit einem Aufenthalt, der für beide reicht. || Deux arrêts via consécutifs sont à distance de marche l’un de l’autre. Gardez-en un seul, avec un temps d’arrêt suffisant pour les deux. || Due fermate via consecutive sono raggiungibili a piedi l’una dall’altra. Tienine una sola, con una sosta sufficiente per entrambe.
Not enough time to change. || Zu wenig Zeit zum Umsteigen. || Pas assez de temps pour changer. || Tempo insufficiente per il cambio.
Platform changed || Abfahrtsort geändert || Changement de voie, quai ou embarcadère || Cambio di binario, corsia o imbarcadero
Recenter || Zentrieren || Recentrer || Ricentra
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
In the station || Im Bahnhof || Dans la gare || In stazione
In {1} m || In {1} m || Dans {1} m || Tra {1} m
Next step || Nächster Schritt || Étape suivante || Passo successivo
Other way || Anderer Weg || Autre trajet || Altro percorso
Start from || Start bei || Départ depuis || Parti da
Starts || Beginnt || Commence || Inizia
Step {1} || Schritt {1} || Étape {1} || Passo {1}
Step {1} of {2} || Schritt {1} von {2} || Étape {1} sur {2} || Passo {1} di {2}
Straight on || Geradeaus || Tout droit || Dritto
Taller floors || Höhere Ebenen || Étages plus hauts || Piani più alti
Tap a platform to start or end the walk there. || Ein Gleis antippen, um den Fussweg dort zu starten oder zu beenden. || Touchez une voie pour y commencer ou y terminer le trajet à pied. || Tocca un binario per iniziare o terminare lì il percorso a piedi.
The floors above are lifted away. || Die Ebenen darüber sind abgehoben. || Les étages au-dessus sont retirés. || I piani superiori sono stati tolti.
The whole way · {1} steps || Der ganze Weg · {1} Schritte || Tout le trajet · {1} étapes || Tutto il percorso · {1} passi
Walk back {1} m || {1} m zurück gehen || Revenir de {1} m || Torna indietro di {1} m
Walk on {1} m || {1} m weitergehen || Continuer sur {1} m || Prosegui per {1} m
Where you are || Ihr Standort || Votre position || La tua posizione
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
Sign to platform || Wegweiser zu Gleis || Panneau vers la voie || Cartello per il binario
near the way there || nahe am Weg dorthin || près du chemin pour y aller || vicino alla strada per arrivarci
platform || Gleis || voie || binario
"""

    /**
     * Newer trip, formation and indoor-position strings, plus French gaps in `shared/i18n/fr.json` (German and Italian
     * match the web files).
     */
    const val RECENT: String =
        """
# Formation, 3D platform, indoor position
Schematic walls || Schematische Wände || Murs schématiques || Pareti schematiche
Show details || Details anzeigen || Afficher les détails || Mostra dettagli
Hide details || Details ausblenden || Masquer les détails || Nascondi dettagli
Platform in 3D || Gleis in 3D || Voie en 3D || Binario in 3D
Indoor position || Position im Gebäude || Position à l’intérieur || Posizione all’interno
Floor unsure || Ebene unsicher || Étage incertain || Piano incerto
Read a sign || Tafel lesen || Lire un panneau || Leggi un cartello
This sign was already counted. || Diese Tafel wurde bereits gezählt. || Ce panneau a déjà été comptabilisé. || Questo cartello è già stato conteggiato.
or || oder || ou || o
, then || , dann || , puis || , poi
arrive || Ankunft || arrivée || arrivo
# Fares
2nd class · {1} with Half Fare || 2. Klasse · {1} mit Halbtax || 2e classe · {1} avec demi-tarif || 2a classe · {1} con metà-prezzo
GA || GA || AG || AG
Friends Day Pass for Youth (CHF {1} per group, shared equally) || Freunde-Tageskarte für Jugendliche (CHF {1} pro Gruppe, gleichmässig aufgeteilt) || Carte journalière Amis pour jeunes (CHF {1} par groupe, partagé à parts égales) || Carta giornaliera Amici per giovani (CHF {1} per gruppo, divisi in parti uguali)
# French gaps (web files have de and it)
Not on its way yet: due to start at || Noch nicht unterwegs: Abfahrt planmässig um || Pas encore en route : départ prévu à || Non ancora in viaggio: partenza prevista alle
leaves from this side of the road || fährt auf dieser Strassenseite ab || part de ce côté de la route || parte da questo lato della strada
· has left || · ist abgefahren || · est parti || · è partito
GA Travelcard || GA || AG || AG
On platform || Auf Gleis || Sur la voie || Sul binario
places || Orte || lieux || luoghi
There is time for a flatter way: || Es ist Zeit für einen flacheren Weg: || Il y a le temps d’un chemin plus plat : || C’è tempo per un percorso più piano:
{1} escalators || {1} Rolltreppen || {1} escalators || {1} scale mobili
escalator || Rolltreppe || escalator || scala mobile
down to level {1} || hinunter auf Ebene {1} || descendre au niveau {1} || scendere al livello {1}
up to level {1} || hinauf auf Ebene {1} || monter au niveau {1} || salire al livello {1}
down to street level || hinunter auf Strassenniveau || descendre au niveau de la rue || scendere al livello stradale
up to street level || hinauf auf Strassenniveau || monter au niveau de la rue || salire al livello stradale
on foot || zu Fuss || à pied || a piedi
lifts || Lifte || ascenseurs || ascensori
from || ab || de || da
Arrive || Ankunft || Arrivée || Arrivo
Then || Dann || Ensuite || Poi
Satellite || Satellit || Satellite || Satellite
# Timetable range (journey planner), shared plans, fare history
The timetable covers trips from {1} to {2}. || Der Fahrplan gilt für Fahrten von {1} bis {2}. || L’horaire couvre les trajets du {1} au {2}. || L’orario copre i viaggi dal {1} al {2}.
The timetable ends on {1}. || Der Fahrplan endet am {1}. || L’horaire se termine le {1}. || L’orario termina il {1}.
The timetable starts on {1}. || Der Fahrplan beginnt am {1}. || L’horaire commence le {1}. || L’orario inizia il {1}.
No later journeys. The timetable ends on {1}. || Keine späteren Verbindungen. Der Fahrplan endet am {1}. || Aucun trajet plus tard. L’horaire se termine le {1}. || Nessun viaggio successivo. L’orario termina il {1}.
No earlier journeys. The timetable starts on {1}. || Keine früheren Verbindungen. Der Fahrplan beginnt am {1}. || Aucun trajet plus tôt. L’horaire commence le {1}. || Nessun viaggio precedente. L’orario inizia il {1}.
Leave now || Jetzt || Maintenant || Adesso
Location and trip notifications are off. Guidance uses the timetable. || Standort und Reisemeldungen sind ausgeschaltet. Die Navigation folgt dem Fahrplan. || La localisation et les notifications de trajet sont désactivées. Le guidage suit l’horaire. || La posizione e le notifiche di viaggio sono disattivate. La navigazione segue l’orario.
Location is off. Guidance uses the timetable. || Der Standort ist ausgeschaltet. Die Navigation folgt dem Fahrplan. || La localisation est désactivée. Le guidage suit l’horaire. || La posizione è disattivata. La navigazione segue l’orario.
Android is blocking trip notifications. || Android blockiert die Reisemeldungen. || Android bloque les notifications de trajet. || Android blocca le notifiche di viaggio.
Stop guidance || Navigation beenden || Arrêter le guidage || Termina la navigazione
Save rides you confirm on this device for fare suggestions. || Bestätigte Fahrten für Tarifvorschläge auf diesem Gerät speichern. || Enregistrez sur cet appareil les trajets que vous confirmez pour obtenir des suggestions de tarifs. || Salva su questo dispositivo le corse confermate per i suggerimenti tariffari.
Could not save this trip on this device || Diese Reise konnte auf diesem Gerät nicht gespeichert werden || Impossible d’enregistrer ce trajet sur cet appareil || Impossibile salvare questo viaggio su questo dispositivo
Enter a price in CHF, such as {1}. || Preis in CHF eingeben, zum Beispiel {1}. || Saisissez un prix en CHF, par exemple {1}. || Inserisci un prezzo in CHF, ad esempio {1}.
Walk to the destination || Zum Ziel gehen || Marcher jusqu’à la destination || Cammina fino alla destinazione
# Spoken live ride changes (accessibility/LiveAnnouncementText.WORDS: filled with the ride name, platform and times afterwards)
{1} is cancelled. || {1} fällt aus. || {1} : course supprimée. || {1}: corsa soppressa.
{1} now leaves from platform {2}. || {1} fährt neu ab Gleis {2}. || {1} part désormais de la voie {2}. || {1} parte ora dal binario {2}.
{1} now leaves from stand {2}. || {1} fährt neu ab Kante {2}. || {1} part désormais du quai {2}. || {1} parte ora dalla corsia {2}.
{1} now leaves from pier {2}. || {1} fährt neu ab Steg {2}. || {1} part désormais de l’embarcadère {2}. || {1} parte ora dall’imbarcadero {2}.
{1} is {2} min late, leaves at {3}. || {1} hat {2} min Verspätung und fährt um {3} ab. || {1} a {2} min de retard et part à {3}. || {1} ha {2} min di ritardo e parte alle {3}.
{1} leaves {2} min early, at {3}. || {1} fährt {2} min früher ab, um {3}. || {1} part {2} min plus tôt, à {3}. || {1} parte {2} min prima, alle {3}.
{1} is on time again, leaves at {2}. || {1} ist wieder pünktlich und fährt um {2} ab. || {1} est de nouveau à l’heure et part à {2}. || {1} è di nuovo in orario e parte alle {2}.
# Station entrances (journey alerts)
Entrance is not wheelchair accessible || Der Eingang ist nicht rollstuhlgängig || L’entrée n’est pas accessible en fauteuil roulant || L’ingresso non è accessibile in sedia a rotelle
Wheelchair access is limited at this entrance || Der Rollstuhlzugang ist an diesem Eingang eingeschränkt || L’accès en fauteuil roulant est limité à cette entrée || L’accesso in sedia a rotelle è limitato a questo ingresso
# Search outage (search/SearchScreen)
Search is unavailable. Showing only stops and map places saved on this device. || Die Suche ist nicht verfügbar. Es werden nur auf diesem Gerät gespeicherte Haltestellen und Kartenorte angezeigt. || La recherche est indisponible. Seuls les arrêts et lieux de la carte enregistrés sur cet appareil sont affichés. || La ricerca non è disponibile. Vengono mostrate solo le fermate e i luoghi della mappa salvati su questo dispositivo.
Search is unavailable. Showing only places of this kind saved on this device. || Die Suche ist nicht verfügbar. Es werden nur auf diesem Gerät gespeicherte Orte dieser Art angezeigt. || La recherche est indisponible. Seuls les lieux de ce type enregistrés sur cet appareil sont affichés. || La ricerca non è disponibile. Vengono mostrati solo i luoghi di questo tipo salvati su questo dispositivo.
Live updates are unavailable. Showing scheduled times. || Keine Echtzeitdaten verfügbar. Es gelten die Fahrplanzeiten. || Les données en temps réel sont indisponibles. Les horaires prévus sont affichés. || I dati in tempo reale non sono disponibili. Vengono mostrati gli orari previsti.
"""

    /** Vehicle explorer, coach position on the platform, departure reminders and walk alerts. */
    const val VEHICLES: String =
        """
# Vehicle explorer
Trip details || Fahrtdetails || Détails du trajet || Dettagli della corsa
Show line || Linie anzeigen || Afficher la ligne || Mostra la linea
Follow vehicle || Fahrzeug mitverfolgen || Suivre le véhicule || Segui il veicolo
Not on its way yet || Noch nicht unterwegs || Pas encore en route || Non ancora in viaggio
Last stop observed || Letzter Halt erfasst || Dernier arrêt observé || Ultima fermata rilevata
Congestion || Stau || Trafic dense || Traffico intenso
First stop || Erster Halt || Premier arrêt || Prima fermata
Last stop || Letzter Halt || Dernier arrêt || Ultima fermata
Departure || Abfahrt || Départ || Partenza
No matching lines nearby || Keine passenden Linien in der Nähe || Aucune ligne correspondante à proximité || Nessuna linea corrispondente nelle vicinanze
Trip could not be loaded. || Die Fahrt konnte nicht geladen werden. || Le trajet n’a pas pu être chargé. || Impossibile caricare la corsa.
Start following this journey? || Dieser Verbindung folgen? || Suivre ce trajet ? || Seguire questo viaggio?
Directions and alerts for your current journey will stop. || Die Wegführung und die Hinweise für deine aktuelle Reise enden. || Le guidage et les alertes de votre trajet actuel s’arrêteront. || Le indicazioni e gli avvisi per il viaggio attuale termineranno.
# Your coach on the platform
Your coaches: {1} || Deine Wagen: {1} || Vos voitures : {1} || Le tue carrozze: {1}
Show in 3D || In 3D zeigen || Afficher en 3D || Mostra in 3D
Tap a coach to see it in 3D. || Tippe auf einen Wagen, um ihn in 3D zu sehen. || Touchez une voiture pour la voir en 3D. || Tocca una carrozza per vederla in 3D.
Wait by the sector {1} sign. Exact door locations are unknown. || Warte beim Schild für Sektor {1}. Die genaue Türposition ist unbekannt. || Attendez près du panneau du secteur {1}. La position exacte des portes est inconnue. || Aspetta al cartello del settore {1}. La posizione esatta delle porte è sconosciuta.
Wait by your sector sign. Exact door locations are unknown. || Warte beim Schild deines Sektors. Die genaue Türposition ist unbekannt. || Attendez près du panneau de votre secteur. La position exacte des portes est inconnue. || Aspetta al cartello del tuo settore. La posizione esatta delle porte è sconosciuta.
Board in this sector. Exact door locations are unknown. || Steige in diesem Sektor ein. Die genaue Türposition ist unbekannt. || Montez dans ce secteur. La position exacte des portes est inconnue. || Sali in questo settore. La posizione esatta delle porte è sconosciuta.
Show the train || Zug anzeigen || Afficher le train || Mostra il treno
Your train · platform {1} || Dein Zug · Gleis {1} || Votre train · voie {1} || Il tuo treno · binario {1}
Your coach: {1} || Dein Wagen: {1} || Votre voiture : {1} || La tua carrozza: {1}
Sector {1} || Sektor {1} || Secteur {1} || Settore {1}
Board in sector {1} || In Sektor {1} einsteigen || Montez dans le secteur {1} || Sali nel settore {1}
Walk to sector {1} || Zu Sektor {1} gehen || Aller au secteur {1} || Andare al settore {1}
Recommended || Empfohlen || Recommandé || Consigliato
Bikes || Velos || Vélos || Bici
Wheelchair space || Rollstuhlplatz || Place pour fauteuil roulant || Posto per sedia a rotelle
I am here || Ich bin hier || Je suis ici || Sono qui
Tap where you are to place yourself. || Tippe auf deinen Standort, um dich zu platzieren. || Touchez l’endroit où vous êtes pour vous placer. || Tocca dove ti trovi per posizionarti.
Placed by the sectors; coach lengths are typical. || Nach den Sektoren platziert; die Wagenlängen sind typische Werte. || Placé d’après les secteurs ; les longueurs des voitures sont typiques. || Posizionato in base ai settori; le lunghezze delle carrozze sono tipiche.
Drawn along the sectors: the track is not in the model here. || Entlang der Sektoren gezeichnet: Das Gleis ist hier nicht im Modell. || Dessiné le long des secteurs : la voie ne figure pas dans le modèle ici. || Disegnato lungo i settori: qui il binario non è nel modello.
The coach order is known, not where the train stops on the platform. || Die Zugformation ist bekannt, nicht aber, wo der Zug am Perron hält. || La composition du train est connue, mais pas l’endroit où il s’arrête sur le quai. || La composizione del treno è nota, ma non dove si ferma lungo la banchina.
Where the train stops on the platform is not known. || Wo der Zug am Perron hält, ist nicht bekannt. || On ne sait pas où le train s’arrête sur le quai. || Non si sa dove il treno si ferma lungo la banchina.
The station's model has no sectors for this platform: where the train stands is approximate. || Das Bahnhofmodell hat für dieses Gleis keine Sektoren: Wo der Zug steht, ist nur ungefähr. || Le modèle de la gare n’a pas de secteurs pour cette voie : l’emplacement du train est approximatif. || Il modello della stazione non ha settori per questo binario: la posizione del treno è approssimativa.
This platform is not in the station's model: the train is not drawn. || Dieses Gleis ist nicht im Bahnhofmodell: Der Zug wird nicht gezeichnet. || Cette voie ne figure pas dans le modèle de la gare : le train n’est pas dessiné. || Questo binario non è nel modello della stazione: il treno non viene disegnato.
# Notifications (departure reminder, trip actions): kept here, same as the web dictionary, so a notification built
# on a cold start, before the web dictionary has loaded, is not half English
Departure reminders || Abfahrtserinnerungen || Rappels de départ || Promemoria di partenza
Time to leave || Zeit zum Losgehen || Il est temps de partir || È ora di partire
Your ride leaves soon || Ihre Fahrt beginnt bald || Votre trajet commence bientôt || La corsa parte tra poco
Walk to {1} || Fussweg zu {1} || Aller vers {1} || A piedi fino a {1}
Leave now for {1} at {2} from {3} || Jetzt aufbrechen: {1} um {2} ab {3} || Partez maintenant : {1} à {2} depuis {3} || Parti ora: {1} alle {2} da {3}
{1} at {2} from {3} || {1} um {2} ab {3} || {1} à {2} depuis {3} || {1} alle {2} da {3}
Update times || Zeiten aktualisieren || Actualiser les horaires || Aggiorna orari
Update route || Route aktualisieren || Actualiser l’itinéraire || Aggiorna percorso
No || Nein || Non || No
Reminder cancelled because boarding is no longer possible. || Erinnerung gelöscht, weil der Einstieg nicht mehr möglich ist. || Rappel annulé car vous ne pouvez plus monter à cet arrêt. || Promemoria annullato perché non è più possibile salire a questa fermata.
This connection is no longer available || Diese Verbindung ist nicht mehr verfügbar || Ce trajet n’est plus disponible || Questo viaggio non è più disponibile
# Changes between rides (journey alerts from transfers/: shown whole with tr(alert.text))
Then stops at {1} || Hält danach in {1} || S’arrête ensuite à {1} || Si ferma poi a {1}
Walk to the station entrance || Fussweg zum Bahnhofeingang || Marcher jusqu’à l’entrée de la gare || A piedi fino all’ingresso della stazione
Tight change || Knapper Umstieg || Correspondance serrée || Cambio stretto
Not enough time for this change || Nicht genug Zeit für diesen Umstieg || Pas assez de temps pour cette correspondance || Tempo insufficiente per questo cambio
Shorter than the official change time here || Kürzer als die offizielle Umsteigezeit hier || Plus court que le temps de correspondance officiel ici || Più breve del tempo di cambio ufficiale qui
Platform changed. Check the station signs for the new walking route. || Halteort geändert. Beachten Sie die Wegweiser für den neuen Fussweg. || Voie ou quai modifié. Suivez la signalétique pour le nouveau trajet à pied. || Binario o corsia cambiati. Segui la segnaletica per il nuovo percorso a piedi.
# "Station route: " + a fixed station notice (the only whole alerts that never carry station data)
Station route: A closure affects this station walk. || Weg im Bahnhof: Eine Sperrung betrifft diesen Fussweg im Bahnhof. || Itinéraire en gare : une fermeture concerne ce trajet dans la gare. || Percorso in stazione: una chiusura riguarda questo percorso nella stazione.
Station route: No wheelchair route confirmed in the station model. Check the suggested walk. || Weg im Bahnhof: Im Bahnhofmodell ist kein rollstuhlgängiger Weg bestätigt. Prüfe den vorgeschlagenen Fussweg. || Itinéraire en gare : aucun itinéraire accessible en fauteuil roulant n’est confirmé dans le modèle de la gare. Vérifiez le trajet proposé. || Percorso in stazione: nessun percorso per sedia a rotelle è confermato nel modello della stazione. Controlla il percorso suggerito.
Station route: No step-free route confirmed in the station model. Check the suggested walk. || Weg im Bahnhof: Im Bahnhofmodell ist kein stufenloser Weg bestätigt. Prüfe den vorgeschlagenen Fussweg. || Itinéraire en gare : aucun itinéraire sans marches n’est confirmé dans le modèle de la gare. Vérifiez le trajet proposé. || Percorso in stazione: nessun percorso senza gradini è confermato nel modello della stazione. Controlla il percorso suggerito.
Station route: The station model has no route without escalators. Check the suggested walk. || Weg im Bahnhof: Das Bahnhofmodell hat keinen Weg ohne Rolltreppen. Prüfe den vorgeschlagenen Fussweg. || Itinéraire en gare : le modèle de la gare n’a pas d’itinéraire sans escalators. Vérifiez le trajet proposé. || Percorso in stazione: il modello della stazione non ha percorsi senza scale mobili. Controlla il percorso suggerito.
Station route: The exact platform sector is not mapped. Allow extra time on the platform. || Weg im Bahnhof: Der genaue Gleissektor ist nicht erfasst. Rechne mit etwas mehr Zeit am Perron. || Itinéraire en gare : le secteur exact du quai n’est pas cartographié. Prévoyez plus de temps sur le quai. || Percorso in stazione: il settore esatto del binario non è mappato. Prevedi più tempo sulla banchina.
# Walk and boarding alerts
Part of this walk is closed || Ein Teil dieses Fusswegs ist gesperrt || Une partie de ce trajet à pied est fermée || Una parte di questo percorso a piedi è chiusa
Step-free access could not be confirmed || Stufenloser Zugang konnte nicht bestätigt werden || L’accès sans marches n’a pas pu être confirmé || Non è stato possibile confermare l’accesso senza gradini
Step-free boarding not confirmed || Stufenloser Einstieg nicht bestätigt || Embarquement sans marches non confirmé || Salita senza gradini non confermata
"""
}
