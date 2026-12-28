package app.omniroute.santiago.i18n

/**
 * Offline German (Swiss spelling), French and Italian text for the common native screens: settings, onboarding, map
 * chrome, travel options, saved places and journeys, planner messages and system actions.
 *
 * One entry per line: `English || Deutsch || Français || Italiano`. English is the exact static key passed to `tr(...)`
 * (numbers appear as `{1}`, `{2}` and must survive in every language). Terminology follows the files under
 * `shared/i18n/`: Gleis/voie/binario, Verbindung/trajet/viaggio, Velo, Fussweg, Billett, Kante/quai/corsia. Parsed by
 * [NativeOfflineDictionary]; never contains user, stop, line or place names.
 */
internal object NativeStringsCore {
    /** Settings, onboarding, travel options, library. */
    const val SETTINGS: String =
        """
Train stations as outlines, outside and in, and your walk at its floors. Off: the tilted map shows the route as the flat map does. || Bahnhöfe als Umrisse, aussen und innen, und Ihr Fussweg auf den jeweiligen Ebenen. Aus: Die geneigte Karte zeigt die Route wie die flache Karte. || Gares sous forme de contours, à l’extérieur et à l’intérieur, et votre parcours à ses étages. Désactivé : la carte inclinée montre l’itinéraire comme la carte plate. || Stazioni ferroviarie come contorni, fuori e dentro, e il tragitto ai loro piani. Disattivato: la mappa inclinata mostra il percorso come la mappa piana.
This walk includes stairs or escalators || Dieser Fussweg enthält Treppen oder Rolltreppen || Ce trajet à pied comporte des escaliers ou des escalators || Questo percorso a piedi include scale o scale mobili
Walking directions unavailable || Keine Wegbeschreibung verfügbar || Itinéraire à pied indisponible || Indicazioni a piedi non disponibili
# Onboarding
Get started || Los geht’s || Commencer || Inizia
Plan a journey, check departures and find your way through Swiss stations. || Verbindung planen, Abfahrten prüfen und den Weg durch Schweizer Bahnhöfe finden. || Planifiez un trajet, consultez les départs et trouvez votre chemin dans les gares suisses. || Pianifica un viaggio, controlla le partenze e trova la strada nelle stazioni svizzere.
You can type a starting point or allow location when you need it. || Du kannst einen Startpunkt eingeben oder den Standort bei Bedarf erlauben. || Vous pouvez saisir un point de départ ou autoriser la localisation en cas de besoin. || Puoi digitare un punto di partenza o consentire la posizione quando serve.
Your saved places and journeys will stay on this device. || Deine gespeicherten Orte und Verbindungen bleiben auf diesem Gerät. || Vos lieux et trajets enregistrés restent sur cet appareil. || I luoghi e i viaggi salvati restano su questo dispositivo.
# Settings
Privacy || Datenschutz || Confidentialité || Privacy
Navigation || Navigation || Navigation || Navigazione
Options || Optionen || Options || Opzioni
Menu || Menü || Menu || Menu
Enable all || Alle aktivieren || Tout activer || Attiva tutto
Reset all settings? || Alle Einstellungen zurücksetzen? || Réinitialiser tous les réglages ? || Reimpostare tutte le impostazioni?
Clear search history? || Suchverlauf löschen? || Effacer l’historique de recherche ? || Cancellare la cronologia di ricerca?
Search history || Suchverlauf || Historique de recherche || Cronologia di ricerca
Save recent places and journeys on this device. || Zuletzt verwendete Orte und Verbindungen auf diesem Gerät speichern. || Enregistrer les lieux et trajets récents sur cet appareil. || Salva i luoghi e i viaggi recenti su questo dispositivo.
Keep station pairs on this device for the fare optimizer. || Bahnhofpaare für den Preisoptimierer auf diesem Gerät speichern. || Garder les paires de gares sur cet appareil pour l’optimiseur de tarifs. || Conserva le coppie di stazioni su questo dispositivo per l’ottimizzatore tariffario.
Compare fares based on the trips you choose to save. || Preise anhand der Reisen vergleichen, die du speicherst. || Comparer les tarifs d’après les trajets que vous choisissez d’enregistrer. || Confronta le tariffe in base ai viaggi che scegli di salvare.
Clear all confirmed trips saved on this device? || Alle bestätigten Reisen auf diesem Gerät löschen? || Effacer tous les trajets confirmés enregistrés sur cet appareil ? || Cancellare tutti i viaggi confermati salvati su questo dispositivo?
{1} saved trip || {1} gespeicherte Reise || {1} trajet enregistré || {1} viaggio salvato
{1} saved trips || {1} gespeicherte Reisen || {1} trajets enregistrés || {1} viaggi salvati
saved trip || gespeicherte Reise || trajet enregistré || viaggio salvato
saved trips || gespeicherte Reisen || trajets enregistrés || viaggi salvati
3D stations, camera, hiking and more || 3D-Bahnhöfe, Kamera, Wandern und mehr || Gares en 3D, caméra, randonnée et plus || Stazioni 3D, fotocamera, escursionismo e altro
3D buildings || 3D-Gebäude || Bâtiments en 3D || Edifici 3D
Buildings in 3D || Gebäude in 3D || Bâtiments en 3D || Edifici in 3D
3D stations on the map || 3D-Bahnhöfe auf der Karte || Gares en 3D sur la carte || Stazioni 3D sulla mappa
Compact controls || Kompakte Bedienelemente || Commandes compactes || Controlli compatti
Keep more of the map visible. || Mehr von der Karte sichtbar lassen. || Garder une plus grande partie de la carte visible. || Mantieni visibile una parte maggiore della mappa.
Rotate with two fingers || Mit zwei Fingern drehen || Pivoter avec deux doigts || Ruota con due dita
First person || Ego-Perspektive || Vue à la première personne || Prima persona
Map credits || Kartennachweis || Crédits de la carte || Crediti della mappa
Journey notification || Benachrichtigung zur Verbindung || Notification de trajet || Notifica del viaggio
Show directions on the lock screen. || Wegweisung auf dem Sperrbildschirm anzeigen. || Afficher les indications sur l’écran verrouillé. || Mostra le indicazioni sulla schermata di blocco.
Vibrate before getting off || Vor dem Aussteigen vibrieren || Vibrer avant la descente || Vibra prima di scendere
Show trains, buses and trams moving on the map. || Fahrende Züge, Busse und Trams auf der Karte zeigen. || Afficher les trains, bus et trams en mouvement sur la carte. || Mostra sulla mappa treni, bus e tram in movimento.
Explore platforms and find a step-free way to change trains. || Gleise erkunden und einen stufenlosen Umsteigeweg finden. || Explorez les voies et trouvez un chemin sans marches pour changer de train. || Esplora i binari e trova un percorso senza gradini per cambiare treno.
Scan stop signs and check your vehicle with the camera. || Haltestellentafeln scannen und das Fahrzeug mit der Kamera prüfen. || Scannez les panneaux d’arrêt et vérifiez votre véhicule avec la caméra. || Scansiona i cartelli delle fermate e controlla il veicolo con la fotocamera.
Explore walking trails, elevation profiles and GPX files. || Wanderwege, Höhenprofile und GPX-Dateien erkunden. || Explorez les sentiers de randonnée, les profils d’altitude et les fichiers GPX. || Esplora i sentieri escursionistici, i profili altimetrici e i file GPX.
Browse ski runs and lifts and plan a route. || Pisten und Bahnen ansehen und eine Route planen. || Parcourez les pistes et remontées et planifiez un itinéraire. || Consulta piste e impianti e pianifica un percorso.
Explore bike trails and find a route through a park. || Velotrails erkunden und eine Route durch einen Bikepark finden. || Explorez les pistes de VTT et trouvez un itinéraire dans un bike park. || Esplora i percorsi in bici e trova un itinerario in un bike park.
Find community events near you. || Veranstaltungen in deiner Nähe finden. || Trouvez des événements communautaires près de chez vous. || Trova eventi della comunità vicino a te.
See drinking water, toilets, health services and more. || Trinkwasser, WC, Gesundheitsangebote und mehr anzeigen. || Voyez l’eau potable, les toilettes, les services de santé et plus. || Vedi acqua potabile, servizi igienici, servizi sanitari e altro.
Swiss hiking routes and your GPX hikes, with the journey to the start. || Schweizer Wanderrouten und eigene GPX-Wanderungen, mit der Verbindung zum Start. || Les itinéraires de randonnée suisses et vos randonnées GPX, avec le trajet jusqu’au départ. || I percorsi escursionistici svizzeri e le tue escursioni GPX, con il viaggio fino alla partenza.
Pistes, lifts and the quickest way on skis to a hut or a lift. || Pisten, Lifte und der schnellste Weg auf Ski zu einer Hütte oder einem Lift. || Pistes, remontées et le chemin le plus rapide à skis vers une cabane ou une remontée. || Piste, impianti e la via più rapida con gli sci verso un rifugio o un impianto.
Bike trails, the lifts that carry bikes and the quickest way by bike to a hut, a shop or a lift. || Biketrails, die Lifte, die Velos mitnehmen, und der schnellste Weg mit dem Velo zu einer Hütte, einem Laden oder einem Lift. || Sentiers VTT, remontées qui prennent les vélos et le chemin le plus rapide à vélo vers une cabane, un magasin ou une remontée. || Sentieri per bici, impianti che trasportano le bici e la via più rapida in bici verso un rifugio, un negozio o un impianto.
Events on the map || Anlässe auf der Karte || Événements sur la carte || Eventi sulla mappa
Show events || Anlässe zeigen || Afficher les événements || Mostra eventi
Show places || Orte zeigen || Afficher les lieux || Mostra luoghi
Show events and places || Events und Orte anzeigen || Afficher événements et lieux || Mostra eventi e luoghi
You see events matching any option you turn on, and language courses with “New to Switzerland”. With all off, you see every event. || Sie sehen Anlässe zu jeder eingeschalteten Option und mit «Neu in der Schweiz» auch Sprachkurse. Sind alle aus, sehen Sie alle Anlässe. || Vous voyez les événements correspondant à chaque option activée, et les cours de langue avec « Nouveau en Suisse ». Si tout est désactivé, vous voyez tous les événements. || Vedi gli eventi che corrispondono a ogni opzione attiva e, con «Nuovo in Svizzera», i corsi di lingua. Con tutto disattivato vedi tutti gli eventi.
Open the web version included in the app. || Die in der App enthaltene Webversion öffnen. || Ouvrir la version web incluse dans l’application. || Apri la versione web inclusa nell’app.
Dev || Entwicklung || Développement || Sviluppo
Liquid Glass || Liquid Glass || Liquid Glass || Liquid Glass
Experimental translucent glass look for map controls and panels. || Experimenteller lichtdurchlässiger Glas-Look für Karten-Bedienelemente und Ansichten. || Aspect de verre translucide expérimental pour les commandes et panneaux de la carte. || Aspetto in vetro traslucido sperimentale per i controlli e i pannelli della mappa.
Paused while Android high contrast is on. Your choice stays saved. || Pausiert, solange hoher Kontrast in Android aktiv ist. Deine Auswahl bleibt gespeichert. || Mis en pause tant que le contraste élevé Android est activé. Votre choix reste enregistré. || In pausa mentre il contrasto elevato di Android è attivo. La tua scelta resta salvata.
# Appearance card and Liquid Glass editor. "Clear glass" is the preset; "Clear" alone erases a field.
Appearance || Darstellung || Apparence || Aspetto
Customize || Anpassen || Personnaliser || Personalizza
Custom || Angepasst || Personnalisé || Personalizzato
Paused || Pausiert || En pause || In pausa
Off · Custom look saved || Aus · Eigener Look gespeichert || Désactivé · Style personnalisé enregistré || Disattivato · Stile personalizzato salvato
Paused by high contrast || Pausiert wegen hohem Kontrast || En pause (contraste élevé) || In pausa per il contrasto elevato
Light glass || Helles Glas || Verre clair || Vetro chiaro
Dark glass || Dunkles Glas || Verre sombre || Vetro scuro
Calm motion || Ruhige Animationen || Animations calmes || Animazioni calme
Less movement while glass is on || Weniger Bewegung bei aktivem Glas || Moins de mouvement avec le verre activé || Meno movimento con il vetro attivo
Clear glass || Klar || Limpide || Limpido
Balanced || Ausgewogen || Équilibré || Equilibrato
Soft || Sanft || Doux || Morbido
Frost || Mattierung || Dépoli || Satinatura
Tint || Tönung || Teinte || Tinta
Edge depth || Randtiefe || Profondeur des bords || Profondità dei bordi
Glass color || Glasfarbe || Couleur du verre || Colore del vetro
Auto || Automatisch || Auto || Auto
Follows app theme || Folgt dem App-Design || Suit le thème de l’app || Segue il tema dell’app
App theme || App-Design || Thème de l’app || Tema dell’app
Done || Fertig || Terminé || Fatto
Adjust glass || Glas anpassen || Ajuster le verre || Regola il vetro
Reset glass || Glas zurücksetzen || Réinitialiser le verre || Ripristina il vetro
Choose a look to turn on Liquid Glass. || Wähle einen Look, um Liquid Glass zu aktivieren. || Choisissez un style pour activer Liquid Glass. || Scegli uno stile per attivare Liquid Glass.
Turn on Liquid Glass with this look || Liquid Glass mit diesem Look aktivieren || Activer Liquid Glass avec ce style || Attiva Liquid Glass con questo stile
Jump to section || Zu Abschnitt springen || Aller à la section || Vai alla sezione
Bottom map bar (experimental) || Untere Kartenleiste (experimentell) || Barre de carte inférieure (expérimental) || Barra mappa inferiore (sperimentale)
Drag to switch Satellite, Maps or Settings. For layers, tap the pin, or slide to Maps then swipe up. || Ziehen, um zwischen Satellit, Karten und Einstellungen zu wechseln. Für Ebenen auf die Stecknadel tippen oder zu Karten ziehen und dann nach oben wischen. || Glissez pour passer entre Satellite, Cartes et Réglages. Pour les couches, touchez le repère, ou glissez jusqu’à Cartes puis balayez vers le haut. || Trascina per passare tra Satellite, Mappe e Impostazioni. Per i livelli, tocca il segnaposto oppure scorri fino a Mappe e poi verso l’alto.
Resets preferences, Half Fare, event filters, map layers and Dev settings. Saved places, journeys, search history, language and add-ons stay. || Setzt Einstellungen, Halbtax, Event-Filter, Kartenebenen und Entwicklungseinstellungen zurück. Gespeicherte Orte, Verbindungen, Suchverlauf, Sprache und Erweiterungen bleiben erhalten. || Réinitialise les préférences, le Demi-tarif, les filtres d’événements, les couches de la carte et les réglages de développement. Les lieux enregistrés, trajets, l’historique de recherche, la langue et les extensions restent. || Reimposta preferenze, Metà-prezzo, filtri per eventi, livelli della mappa e impostazioni di sviluppo. Luoghi salvati, viaggi, cronologia di ricerca, lingua ed estensioni restano.
This resets preferences, theme, Half Fare Travelcard, event filters, map layers and Dev settings (including Liquid Glass). Your saved places, journeys, search history, language and add-ons stay on this device. || Dadurch werden Einstellungen, Design, Halbtax, Event-Filter, Kartenebenen und Entwicklungseinstellungen (einschliesslich Liquid Glass) zurückgesetzt. Deine gespeicherten Orte, Verbindungen, Suchverlauf, Sprache und Erweiterungen bleiben auf diesem Gerät. || Cela réinitialise les préférences, le thème, l’Abonnement demi-tarif, les filtres d’événements, les couches de la carte et les réglages de développement (y compris Liquid Glass). Vos lieux et trajets enregistrés, votre historique de recherche, votre langue et vos extensions restent sur cet appareil. || Vengono reimpostati preferenze, tema, Abbonamento metà-prezzo, filtri per eventi, livelli della mappa e impostazioni di sviluppo (incluso Liquid Glass). I tuoi luoghi e viaggi salvati, la cronologia di ricerca, la lingua e le estensioni restano su questo dispositivo.
# Travel options
Transport || Verkehrsmittel || Transports || Mezzi di trasporto
Walking and changes || Gehen und Umsteigen || Marche et correspondances || A piedi e cambi
Extra time to change || Zusätzliche Umsteigezeit || Temps de correspondance supplémentaire || Tempo di cambio aggiuntivo
Flatter changes || Flachere Umstiege || Correspondances plus plates || Cambi più pianeggianti
Avoid hills || Steigungen meiden || Éviter les côtes || Evita le salite
Ignore hills || Steigungen ignorieren || Ignorer les côtes || Ignora le salite
Avoid stairs and escalators. || Treppen und Rolltreppen meiden. || Éviter les escaliers et les escalators. || Evita scale e scale mobili.
Use step-free paths and accessible boarding. || Stufenlose Wege und barrierefreien Einstieg nutzen. || Utiliser des chemins sans marches et un accès de plain-pied. || Usa percorsi senza gradini e salita accessibile.
Prefer journeys with less time in the open. || Verbindungen mit weniger Zeit im Freien bevorzugen. || Privilégier les trajets avec moins de temps à l’extérieur. || Preferisci viaggi con meno tempo all’aperto.
Learn my walking speed || Meine Gehgeschwindigkeit lernen || Apprendre ma vitesse de marche || Impara la mia velocità a piedi
Adjust from walks during navigation. || Anhand der Fussstrecken während der Navigation anpassen. || Ajuster d’après les marches pendant la navigation. || Regola in base ai tratti a piedi durante la navigazione.
Swiss time || Schweizer Zeit || Heure suisse || Ora svizzera
Choose at least one mode of transport || Mindestens ein Verkehrsmittel wählen || Choisissez au moins un moyen de transport || Scegli almeno un mezzo di trasporto
Includes step-free paths without stairs or escalators. Your other stair choices stay saved. || Enthält stufenlose Wege ohne Treppen oder Rolltreppen. Deine anderen Treppeneinstellungen bleiben gespeichert. || Inclut des chemins sans marches, sans escaliers ni escalators. Vos autres choix d’escaliers restent enregistrés. || Include percorsi senza gradini, senza scale né scale mobili. Le tue altre scelte sulle scale restano salvate.
# Map chrome
North || Norden || Nord || Nord
Show journey || Reise anzeigen || Afficher le trajet || Mostra il viaggio
Starting point || Start || Départ || Partenza
Clear starting point || Startpunkt löschen || Effacer le point de départ || Cancella il punto di partenza
Clear destination || Ziel löschen || Effacer la destination || Cancella la destinazione
Choose a starting point || Startpunkt wählen || Choisir un point de départ || Scegli un punto di partenza
Choose a destination || Ziel wählen || Choisir une destination || Scegli una destinazione
Collapse || Einklappen || Réduire || Comprimi
Expand || Ausklappen || Développer || Espandi
Retry || Erneut versuchen || Réessayer || Riprova
Map || Karte || Carte || Mappa
Map. Drag with two fingers to move. Pinch to zoom. || Karte. Zum Verschieben mit zwei Fingern ziehen. Zum Zoomen die Finger spreizen oder zusammenführen. || Carte. Faites glisser deux doigts pour vous déplacer. Écartez-les ou rapprochez-les pour zoomer. || Mappa. Trascina con due dita per spostarti. Allarga o avvicina le dita per ingrandire o ridurre.
Could not load the map. Check your connection. || Die Karte konnte nicht geladen werden. Verbindung prüfen. || La carte n’a pas pu être chargée. Vérifiez votre connexion. || Impossibile caricare la mappa. Verifica la connessione.
Opening the classic map… || Klassische Karte wird geöffnet… || Ouverture de la carte classique… || Apertura della mappa classica…
The classic map could not start. Please try again. || Die klassische Karte konnte nicht geöffnet werden. Versuche es erneut. || Impossible d’ouvrir la carte classique. Veuillez réessayer. || Impossibile aprire la mappa classica. Riprova.
Classic map || Klassische Karte || Carte classique || Mappa classica
Saved places: {1} || Gespeicherte Orte: {1} || Lieux enregistrés : {1} || Luoghi salvati: {1}
Choose when to leave or arrive || Abfahrts- oder Ankunftszeit wählen || Choisir quand partir ou arriver || Scegli quando partire o arrivare
Edit the departure time || Abfahrtszeit ändern || Modifier l’heure de départ || Modifica l’ora di partenza
Edit the arrival time || Ankunftszeit ändern || Modifier l’heure d’arrivée || Modifica l’ora di arrivo
Journey progress || Reisefortschritt || Progression du trajet || Avanzamento del viaggio
{1} percent complete || {1} Prozent abgeschlossen || {1} pour cent terminé || {1} percento completato
Show the current leg || Aktuellen Abschnitt anzeigen || Afficher l’étape actuelle || Mostra la tratta attuale
Show line {1} || Linie {1} anzeigen || Afficher la ligne {1} || Mostra la linea {1}
{1} min late || {1} min Verspätung || {1} min de retard || {1} min di ritardo
# Library
Add a place || Ort hinzufügen || Ajouter un lieu || Aggiungi un luogo
Change address || Adresse ändern || Modifier l’adresse || Cambia indirizzo
Edit || Bearbeiten || Modifier || Modifica
Remove this journey? || Diese Verbindung entfernen? || Supprimer ce trajet ? || Rimuovere questo viaggio?
Save a journey to find it here until two hours after arrival. || Speichere eine Verbindung, um sie hier bis zwei Stunden nach der Ankunft zu finden. || Enregistrez un trajet pour le retrouver ici jusqu’à deux heures après l’arrivée. || Salva un viaggio per ritrovarlo qui fino a due ore dopo l’arrivo.
Add the departures widget from your home screen. || Das Abfahrts-Widget über den Startbildschirm hinzufügen. || Ajoutez le widget des départs depuis votre écran d’accueil. || Aggiungi il widget delle partenze dalla schermata Home.
Finding connections… || Verbindungen werden gesucht… || Recherche des correspondances… || Ricerca dei collegamenti…
No connections found || Keine Verbindungen gefunden || Aucune correspondance trouvée || Nessun collegamento trovato
That connection is no longer available. || Diese Verbindung ist nicht mehr verfügbar. || Cette correspondance n’est plus disponible. || Questo collegamento non è più disponibile.
Removed from history || Aus dem Verlauf entfernt || Supprimé de l’historique || Rimosso dalla cronologia
Undo || Rückgängig || Annuler || Annulla
# Planner and activity messages
Choose a date within the current timetable. || Ein Datum innerhalb des aktuellen Fahrplans wählen. || Choisissez une date dans l’horaire actuel. || Scegli una data compresa nell’orario attuale.
Choose a starting point or enable location in Android settings. || Einen Startpunkt wählen oder den Standort in den Android-Einstellungen aktivieren. || Choisissez un point de départ ou activez la localisation dans les réglages Android. || Scegli un punto di partenza o attiva la posizione nelle impostazioni di Android.
Could not reach the journey planner. Check your connection. || Der Verbindungsplaner ist nicht erreichbar. Verbindung prüfen. || Le planificateur de trajets est inaccessible. Vérifiez votre connexion. || Impossibile raggiungere il pianificatore di viaggi. Verifica la connessione.
Could not read earlier settings. They are still on this device. || Frühere Einstellungen konnten nicht gelesen werden. Sie sind weiterhin auf diesem Gerät. || Les réglages précédents n’ont pas pu être lus. Ils sont toujours sur cet appareil. || Impossibile leggere le impostazioni precedenti. Sono ancora su questo dispositivo.
Could not save this journey. You can keep up to {1} at a time. || Diese Verbindung konnte nicht gespeichert werden. Es sind höchstens {1} gleichzeitig möglich. || Ce trajet n’a pas pu être enregistré. Vous pouvez en garder {1} au maximum. || Impossibile salvare questo viaggio. Puoi conservarne al massimo {1} alla volta.
Could not save this place. || Dieser Ort konnte nicht gespeichert werden. || Ce lieu n’a pas pu être enregistré. || Impossibile salvare questo luogo.
You can save up to {1} places. || Du kannst höchstens {1} Orte speichern. || Vous pouvez enregistrer jusqu’à {1} lieux. || Puoi salvare fino a {1} luoghi.
Stop not found || Haltestelle nicht gefunden || Arrêt introuvable || Fermata non trovata
That connection is no longer available. Here are the alternatives. || Diese Verbindung ist nicht mehr verfügbar. Hier sind die Alternativen. || Cette correspondance n’est plus disponible. Voici les alternatives. || Questo collegamento non è più disponibile. Ecco le alternative.
No connections found. Check the stops and travel options. || Keine Verbindungen gefunden. Haltestellen und Reiseoptionen prüfen. || Aucune correspondance trouvée. Vérifiez les arrêts et les options de voyage. || Nessun collegamento trovato. Controlla le fermate e le opzioni di viaggio.
This stop or journey is no longer available. || Diese Haltestelle oder Verbindung ist nicht mehr verfügbar. || Cet arrêt ou ce trajet n’est plus disponible. || Questa fermata o questo viaggio non è più disponibile.
The journey planner is busy. Try again in a moment. || Der Verbindungsplaner ist ausgelastet. Gleich nochmals versuchen. || Le planificateur de trajets est occupé. Réessayez dans un instant. || Il pianificatore di viaggi è occupato. Riprova tra un attimo.
This older link doesn't say which trains. These leave around its time. || Dieser ältere Link sagt nicht, welche Züge es sind. Diese fahren um die gleiche Zeit. || Cet ancien lien ne dit pas de quels trains il s’agit. Ceux-ci partent vers la même heure. || Questo vecchio link non dice quali treni siano. Questi partono intorno alla stessa ora.
The {1} from {2} no longer runs. || Die Abfahrt um {1} ab {2} gibt es nicht mehr. || Le départ de {1} de {2} n’existe plus. || La partenza delle {1} da {2} non c’è più.
Now leaves {1} at {2} instead of {3} || Fährt neu um {2} statt {3} ab {1} || Part désormais de {1} à {2} au lieu de {3} || Ora parte da {1} alle {2} invece che alle {3}
No app can open this link || Keine App kann diesen Link öffnen || Aucune application ne peut ouvrir ce lien || Nessuna app può aprire questo link
No place found in what was shared. || Im Geteilten wurde kein Ort gefunden. || Aucun lieu trouvé dans ce qui a été partagé. || Nessun luogo trovato in ciò che è stato condiviso.
Settings could not be synchronized. Saved data is still on this device. || Die Einstellungen konnten nicht synchronisiert werden. Gespeicherte Daten sind weiterhin auf diesem Gerät. || Les réglages n’ont pas pu être synchronisés. Les données enregistrées sont toujours sur cet appareil. || Impossibile sincronizzare le impostazioni. I dati salvati sono ancora su questo dispositivo.
Sharing is unavailable || Teilen ist nicht verfügbar || Le partage n’est pas disponible || La condivisione non è disponibile
You can scan a stop sign without GPS. Tap the stop name. || Du kannst das Schild auch ohne GPS lesen. Tippe auf den Haltestellennamen. || Vous pouvez lire le panneau sans GPS. Touchez le nom de l’arrêt. || Puoi leggere il cartello senza GPS. Tocca il nome della fermata.
No location fix yet. Try again outdoors or choose a starting point. || Noch kein Standort. Versuche es draussen erneut oder wähle einen Startpunkt. || Position indisponible. Réessayez à l’extérieur ou choisissez un point de départ. || Posizione non ancora disponibile. Riprova all’aperto o scegli un punto di partenza.
Waiting for your location || Warten auf den Standort || En attente de votre position || In attesa della posizione
Reminders are unavailable || Erinnerungen sind nicht verfügbar || Les rappels ne sont pas disponibles || I promemoria non sono disponibili
This trip leaves in less than a minute || Diese Fahrt fährt in weniger als einer Minute ab || Ce trajet part dans moins d’une minute || Questo viaggio parte tra meno di un minuto
Allow notifications to receive a reminder || Benachrichtigungen erlauben, um eine Erinnerung zu erhalten || Autorisez les notifications pour recevoir un rappel || Consenti le notifiche per ricevere un promemoria
Allow alarms in Android settings || Alarme in den Android-Einstellungen erlauben || Autorisez les alarmes dans les réglages Android || Consenti le sveglie nelle impostazioni di Android
"""

    /** Introduction, demo, appearance and map chrome added with the native intro. */
    const val INTRO: String =
        """
# Appearance and map chrome
System || System || Système || Sistema
Light || Hell || Clair || Chiaro
Dark || Dunkel || Sombre || Scuro
Resume || Fortsetzen || Reprendre || Riprendi
Cableway || Luftseilbahn || Téléphérique || Funivia
Live vehicles are unavailable || Fahrzeuge in Echtzeit sind nicht verfügbar || Les véhicules en temps réel ne sont pas disponibles || I veicoli in tempo reale non sono disponibili
Last live update {1} || Letztes Live-Update {1} || Dernière mise à jour en direct {1} || Ultimo aggiornamento in tempo reale {1}
Enable and open || Aktivieren und öffnen || Activer et ouvrir || Attiva e apri
Enable {1}? || {1} aktivieren? || Activer {1} ? || Attivare {1}?
This link opens with an add-on. You can turn it off later in Settings. || Dieser Link öffnet sich mit einer Erweiterung. Du kannst sie später in den Einstellungen ausschalten. || Ce lien s’ouvre avec une extension. Vous pourrez la désactiver plus tard dans les réglages. || Questo link si apre con un’estensione. Puoi disattivarla più tardi nelle impostazioni.
This event is no longer available || Diese Veranstaltung ist nicht mehr verfügbar || Cet événement n’est plus disponible || Questo evento non è più disponibile
Fill in the search box || In das Suchfeld übernehmen || Reprendre dans le champ de recherche || Inserisci nel campo di ricerca
Near || In der Nähe von || Près de || Vicino a
Follow || Mitverfolgen || Suivre || Segui
# Introduction
Want to see what the app can do for you? || Möchtest du sehen, was die App für dich tun kann? || Voulez-vous voir ce que l’application peut faire pour vous ? || Vuoi vedere cosa può fare l’app per te?
Walk to the tram, ride one stop and walk to Bern main station, guided by the app. About half a minute. || Geh zum Tram, fahr eine Haltestelle und geh zum Bahnhof Bern, von der App geführt. Etwa eine halbe Minute. || Marchez jusqu’au tram, faites un arrêt et marchez jusqu’à la gare de Berne, guidé par l’application. Environ une demi-minute. || Cammina fino al tram, fai una fermata e cammina fino alla stazione di Berna, guidato dall’app. Circa mezzo minuto.
Yes, show me || Ja, zeig es mir || Oui, montrez-moi || Sì, mostramelo
Skip demo || Demo überspringen || Passer la démo || Salta la demo
Open the map || Karte öffnen || Ouvrir la carte || Apri la mappa
Question {1} of {2} || Frage {1} von {2} || Question {1} sur {2} || Domanda {1} di {2}
How fast do you walk? || Wie schnell gehst du? || À quelle vitesse marchez-vous ? || Quanto velocemente cammini?
Used for every walk. Not sure? Leave it on Normal. || Gilt für jeden Fussweg. Unsicher? Lass es auf «Normal». || Utilisé pour chaque trajet à pied. Vous hésitez ? Laissez « Normal ». || Vale per ogni percorso a piedi. Non sei sicuro? Lascia «Normale».
Measures your pace and sets the speed for you. Stays on this device. || Misst dein Tempo und stellt die Geschwindigkeit für dich ein. Bleibt auf diesem Gerät. || Mesure votre allure et règle la vitesse pour vous. Reste sur cet appareil. || Misura il tuo passo e imposta la velocità per te. Resta su questo dispositivo.
A careful pace, or with small children || Ein vorsichtiges Tempo oder mit kleinen Kindern || Une allure prudente, ou avec de jeunes enfants || Un passo prudente, o con bambini piccoli
Is there anything the app should plan around? || Gibt es etwas, worauf die App bei der Planung achten soll? || Y a-t-il quelque chose dont l’application doit tenir compte ? || C’è qualcosa di cui l’app dovrebbe tenere conto?
Switch on what applies to you. || Schalte ein, was auf dich zutrifft. || Activez ce qui vous concerne. || Attiva ciò che vale per te.
Stays on this device. Change it anytime in Settings. || Bleibt auf diesem Gerät. Jederzeit in den Einstellungen änderbar. || Reste sur cet appareil. Modifiable à tout moment dans les réglages. || Resta su questo dispositivo. Puoi cambiarlo in qualsiasi momento nelle impostazioni.
# Demo (Bern: Hirschengraben, tram 9, Bern, Bahnhof)
The demo: a walk, a tram ride and a walk in Bern || Die Demo: ein Fussweg, eine Tramfahrt und ein Fussweg in Bern || La démo : une marche, un trajet en tram et une marche à Berne || La demo: una camminata, un viaggio in tram e una camminata a Berna
Your trip || Ihre Reise || Votre trajet || Il tuo viaggio
Hirschengraben to Bern main station || Hirschengraben bis Bahnhof Bern || Du Hirschengraben à la gare principale de Berne || Da Hirschengraben alla stazione centrale di Berna
Walk to the stop || Fussweg zur Haltestelle || Marcher jusqu’à l’arrêt || A piedi fino alla fermata
Walk to the tram || Fussweg zum Tram || Marcher jusqu’au tram || A piedi fino al tram
Walk to the station || Fussweg zum Bahnhof || Marcher jusqu’à la gare || A piedi fino alla stazione
Across Hirschengraben to platform B, {1} m || Über den Hirschengraben zur Kante B, {1} m || Par le Hirschengraben jusqu’au quai B, {1} m || Attraverso Hirschengraben fino al binario B, {1} m
Across Hirschengraben, {1} m. Tram {2} comes in {3} min || Über den Hirschengraben, {1} m. Tram {2} kommt in {3} min || Traverser la Hirschengraben, {1} m. Le tram {2} arrive dans {3} min || Attraverso l’Hirschengraben, {1} m. Il tram {2} arriva tra {3} min
One stop to Bern, Bahnhof || Eine Haltestelle bis Bern, Bahnhof || Un arrêt jusqu’à Bern, Bahnhof || Una fermata fino a Bern, Bahnhof
Bern, Hirschengraben, platform B || Bern, Hirschengraben, Kante B || Bern, Hirschengraben, quai B || Bern, Hirschengraben, binario B
Under the Baldachin to the main entrance, {1} m || Unter dem Baldachin zum Haupteingang, {1} m || Sous le Baldachin jusqu’à l’entrée principale, {1} m || Sotto il Baldachin fino all’ingresso principale, {1} m
Across Bahnhofplatz and under the Baldachin, {1} m || Über den Bahnhofplatz und unter dem Baldachin hindurch, {1} m || Traverser la Bahnhofplatz et passer sous le Baldachin, {1} m || Attraverso la Bahnhofplatz e sotto il Baldachin, {1} m
Hold || Halten || Maintenir || Tieni premuto
Hold to play twice as fast || Halten für doppelte Geschwindigkeit || Maintenez pour lire deux fois plus vite || Tieni premuto per riprodurre al doppio della velocità
On || Ein || Activé || Attivata
Off || Aus || Désactivé || Disattivata
"""
}
