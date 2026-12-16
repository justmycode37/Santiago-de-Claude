package app.omniroute.santiago.i18n

/**
 * Offline German (Swiss spelling), French and Italian text for the common native screens: settings, onboarding,
 * map chrome, travel options, saved places and journeys, planner messages and system actions.
 *
 * One entry per line: `English || Deutsch || Français || Italiano`. English is the exact static key passed to `tr(...)`
 * (numbers appear as `{1}`, `{2}` and must survive in every language). Terminology follows the files under `src/i18n/`:
 * Gleis/voie/binario, Verbindung/trajet/viaggio, Velo, Fussweg, Billett, Kante/quai/corsia.
 * Parsed by [NativeOfflineDictionary]; never contains user, stop, line or place names.
 */
internal object NativeStringsCore {
    /** Settings, onboarding, travel options, library. */
    const val SETTINGS: String = """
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
3D stations, camera, hiking and more || 3D-Bahnhöfe, Kamera, Wandern und mehr || Gares en 3D, caméra, randonnée et plus || Stazioni 3D, fotocamera, escursionismo e altro
3D buildings || 3D-Gebäude || Bâtiments en 3D || Edifici 3D
3D stations on the map || 3D-Bahnhöfe auf der Karte || Gares en 3D sur la carte || Stazioni 3D sulla mappa
Compact controls || Kompakte Bedienelemente || Commandes compactes || Controlli compatti
Keep more of the map visible. || Mehr von der Karte sichtbar lassen. || Garder une plus grande partie de la carte visible. || Mantieni visibile una parte maggiore della mappa.
Rotate with two fingers || Mit zwei Fingern drehen || Pivoter avec deux doigts || Ruota con due dita
First person || Ego-Perspektive || Vue à la première personne || Prima persona
Start station walks in first person. || Bahnhofswege in der Ego-Perspektive starten. || Démarrer les trajets en gare à la première personne. || Avvia i percorsi in stazione in prima persona.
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
Open the web version included in the app. || Die in der App enthaltene Webversion öffnen. || Ouvrir la version web incluse dans l’application. || Apri la versione web inclusa nell’app.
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
# Map chrome
North || Norden || Nord || Nord
Show journey || Verbindung anzeigen || Afficher le trajet || Mostra il viaggio
Starting point || Startpunkt || Point de départ || Punto di partenza
Clear starting point || Startpunkt löschen || Effacer le point de départ || Cancella il punto di partenza
Clear destination || Ziel löschen || Effacer la destination || Cancella la destinazione
Choose a starting point || Startpunkt wählen || Choisir un point de départ || Scegli un punto di partenza
Choose a destination || Ziel wählen || Choisir une destination || Scegli una destinazione
Collapse || Einklappen || Réduire || Comprimi
Expand || Ausklappen || Développer || Espandi
Retry || Erneut versuchen || Réessayer || Riprova
Map || Karte || Carte || Mappa
Could not load the map. Check your connection. || Die Karte konnte nicht geladen werden. Verbindung prüfen. || La carte n’a pas pu être chargée. Vérifiez votre connexion. || Impossibile caricare la mappa. Verifica la connessione.
Classic map || Klassische Karte || Carte classique || Mappa classica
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
Invalid journey link || Ungültiger Verbindungslink || Lien de trajet non valide || Link del viaggio non valido
No app can open this link || Keine App kann diesen Link öffnen || Aucune application ne peut ouvrir ce lien || Nessuna app può aprire questo link
No place found in what was shared. || Im geteilten Inhalt wurde kein Ort gefunden. || Aucun lieu trouvé dans le contenu partagé. || Nessun luogo trovato nel contenuto condiviso.
Settings could not be synchronized. Saved data is still on this device. || Die Einstellungen konnten nicht synchronisiert werden. Gespeicherte Daten sind weiterhin auf diesem Gerät. || Les réglages n’ont pas pu être synchronisés. Les données enregistrées sont toujours sur cet appareil. || Impossibile sincronizzare le impostazioni. I dati salvati sono ancora su questo dispositivo.
Sharing is unavailable || Teilen ist nicht verfügbar || Le partage n’est pas disponible || La condivisione non è disponibile
Waiting for your location || Warten auf deinen Standort || En attente de votre position || In attesa della tua posizione
Reminders are unavailable || Erinnerungen sind nicht verfügbar || Les rappels ne sont pas disponibles || I promemoria non sono disponibili
This trip leaves in less than a minute || Diese Fahrt fährt in weniger als einer Minute ab || Ce trajet part dans moins d’une minute || Questo viaggio parte tra meno di un minuto
Allow notifications to receive a reminder || Benachrichtigungen erlauben, um eine Erinnerung zu erhalten || Autorisez les notifications pour recevoir un rappel || Consenti le notifiche per ricevere un promemoria
Allow alarms in Android settings || Alarme in den Android-Einstellungen erlauben || Autorisez les alarmes dans les réglages Android || Consenti le sveglie nelle impostazioni di Android
"""
}
