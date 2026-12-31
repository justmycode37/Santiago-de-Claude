package app.omniroute.santiago.stations

import androidx.compose.runtime.Composable
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import app.omniroute.santiago.indoor.IndoorSession
import app.omniroute.santiago.kante.IdentityWire
import app.omniroute.santiago.kante.StationIdentity
import app.omniroute.santiago.ui.currentTranslationSnapshot
import app.omniroute.santiago.ui.tr
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** Resting detents of the floating station sheet, mirroring `Snap` in `apps/web/src/station-view.ts`. */
internal enum class StationSheetSnap {
    PEEK,
    HALF,
    FULL;

    fun next(): StationSheetSnap =
        when (this) {
            PEEK -> HALF
            HALF -> FULL
            FULL -> PEEK
        }
}

private val BARE_NUMERIC_LEVEL_RE =
    Regex("""^(?:level|ebene|niveau|livello)\s*[-−–+]?\d+(?:\.\d+)?$""", RegexOption.IGNORE_CASE)

/**
 * Formats the number of a floor to one decimal place with proper plus/minus signs (`+1`, `0`, `−0.5`, `−2`), matching
 * web `levelExact`.
 */
internal fun formatLevelTag(level: Double): String {
    val r = (level * 10.0).roundToInt() / 10.0
    if (abs(r) < 1e-6) return "0"
    val whole = r.roundToInt()
    val mag = if (abs(r - whole) < 1e-6) abs(whole).toString() else abs(r).toString()
    return if (r > 0) "+$mag" else "−$mag"
}

/** What the signs in the station call a level, a floor or a place near one. The survey has ids of its own. */
internal fun List<Station3D.Level>.tag(level: Double): String = formatLevelTag(numbers(listOf(level)).single())

internal fun List<Station3D.Level>.numbers(levels: List<Double>): List<Double> =
    StationIdentity.floorNumbers(map { IdentityWire.Floor(id = it.id, number = it.number) }, levels)

internal fun isBareNumericLevelName(name: String): Boolean = BARE_NUMERIC_LEVEL_RE.matches(name.trim())

/**
 * Display text for a 3D floor slab edge label (`0 · Niveau de la rue`, `−1 · Niveau inférieur`, `Niveau 1`). Never
 * stutters `+1 · Niveau 1` when the model's level name is already just `"Level 1"`.
 */
internal fun formatFloorSlabLabel(level: Station3D.Level, language: String): String {
    val tag = formatLevelTag(level.number)
    val raw = level.name.trim()
    if (raw.isEmpty()) {
        val fallback = "Level ${tag.removePrefix("+")}"
        return translateStationLevelName(fallback, language) ?: fallback
    }
    if (isBareNumericLevelName(raw)) {
        return translateStationLevelName(raw, language) ?: raw
    }
    val translated = translateStationLevelName(raw, language) ?: raw
    return "$tag · $translated"
}

/** Display text for a floor chip (`0 · Niveau de la rue`, `−1 · Niveau inférieur`, `Niveau 1`). */
internal fun formatFloorChipLabel(
    level: Station3D.Level,
    language: String,
    levelTemplate: String = "Level {1}",
): String {
    val raw = level.name.trim()
    if (raw.isEmpty()) return levelTemplate.replace("{1}", RouterWords.levelShort(level.number))
    val translated = translateStationLevelName(raw, language) ?: raw
    return if (isBareNumericLevelName(raw)) translated else "${formatLevelTag(level.number)} · $translated"
}

/** Real model floor IDs traversed by [route] (including intermediate floors passed by lifts/escalators). */
internal fun routeUsedFloorIds(levels: List<Station3D.Level>, route: StationRouter.Route?): Set<Double> {
    if (route == null || route.points.isEmpty()) return emptySet()
    if (levels.isEmpty()) return route.points.map { it.level.roundToInt().toDouble() }.toSet()
    fun snapId(lv: Double): Double = levels.minByOrNull { abs(it.id - lv) }?.id ?: lv
    val out = LinkedHashSet<Double>()
    val pts = route.points
    for (i in pts.indices) {
        val a = snapId(pts[i].level)
        val b = if (i + 1 < pts.size) snapId(pts[i + 1].level) else a
        val lo = min(a, b) - 0.05
        val hi = max(a, b) + 0.05
        for (l in levels) if (l.id in lo..hi) out.add(l.id)
    }
    return out
}

internal data class RailFloorItem(
    val level: Station3D.Level,
    val tag: String,
    val displayName: String,
    val usedByRoute: Boolean,
    val isFocused: Boolean,
    val isHere: Boolean,
    val probability: Float,
    val isActiveContext: Boolean = false,
)

/**
 * Selects the floors shown in the right-hand floor rail, ordered from highest to lowest, mirroring `floorsRail` in
 * `apps/web/src/station-view.ts`: when a route is active on a multi-storey complex, prioritizes the route's floors
 * (plus any focused, active-context, or indoor-detected floor) so relevant floors are always immediately reachable
 * without scrolling past unused upper terraces.
 */
internal fun selectRailFloors(
    levels: List<Station3D.Level>,
    route: StationRouter.Route?,
    focusLevel: Double?,
    indoorShown: IndoorSession.Shown?,
    showAll: Boolean = false,
    language: String = "en",
    levelTemplate: String = "Level {1}",
    activeFloorLevel: Double? = null,
): List<RailFloorItem> {
    if (levels.isEmpty()) return emptyList()
    val used = routeUsedFloorIds(levels, route)
    val hereId = indoorShown?.level?.let { lv -> levels.minByOrNull { abs(it.id - lv) }?.id }
    val activeId = activeFloorLevel?.let { lv -> levels.minByOrNull { abs(it.id - lv) }?.id }
    val probs = indoorShown?.levelProbs.orEmpty()
    val sorted = levels.sortedByDescending { it.id }
    val items = sorted.map { lv ->
        val raw = lv.name.trim()
        val trName = if (raw.isEmpty()) "" else (translateStationLevelName(raw, language) ?: raw)
        val fullName =
            when {
                trName.isEmpty() -> levelTemplate.replace("{1}", formatLevelTag(lv.number))
                isBareNumericLevelName(raw) -> trName
                else -> "${levelTemplate.replace("{1}", formatLevelTag(lv.number))}, $trName"
            }
        val prob = probs.firstOrNull { abs(it.first - lv.id) < 0.35 }?.second?.toFloat()?.coerceIn(0f, 1f) ?: 0f
        val focused = focusLevel != null && abs(focusLevel - lv.id) < 0.05
        RailFloorItem(
            level = lv,
            tag = formatLevelTag(lv.number),
            displayName = fullName,
            usedByRoute = lv.id in used,
            isFocused = focused,
            isHere = hereId != null && abs(hereId - lv.id) < 0.05,
            probability = prob,
            isActiveContext = !focused && activeId != null && abs(activeId - lv.id) < 0.05,
        )
    }
    if (showAll || route == null || used.isEmpty() || items.size <= 4) return items
    val filtered = items.filter { it.usedByRoute || it.isFocused || it.isHere || it.isActiveContext }
    return filtered.ifEmpty { items }
}

/** Converts an overlay widget's root bounds into viewport-local pixel space and inflates by [clearancePx]. */
internal fun expandObstacleRect(
    boundsInRoot: Rect,
    viewportOriginInRoot: Offset,
    clearancePx: Float,
): Rect {
    if (boundsInRoot.width <= 0.5f || boundsInRoot.height <= 0.5f) return Rect.Zero
    return Rect(
        left = boundsInRoot.left - viewportOriginInRoot.x - clearancePx,
        top = boundsInRoot.top - viewportOriginInRoot.y - clearancePx,
        right = boundsInRoot.right - viewportOriginInRoot.x + clearancePx,
        bottom = boundsInRoot.bottom - viewportOriginInRoot.y + clearancePx,
    )
}

internal data class FloorChangeChipData(
    val kind: StationRouter.StepKind,
    val dir: String?,
    val toLevel: Double,
    val toLevelTag: String,
)

internal fun routeFloorChanges(route: StationRouter.Route): List<FloorChangeChipData> =
    route.steps.zip(route.markers).mapNotNull { (s, m) ->
        if (m.changes) FloorChangeChipData(s.kind, s.dir, s.toLevel, formatLevelTag(m.toNumber)) else null
    }

internal fun formatFloorChangeSummary(
    count: Int,
    language: String,
    allOnOneFloorText: String,
): String {
    if (count <= 0) return allOnOneFloorText
    val lang = language.lowercase().substringBefore('-').substringBefore('_')
    return when (lang) {
        "de" -> "$count Ebenenwechsel"
        "fr" -> if (count == 1) "1 changement d'étage" else "$count changements d'étage"
        "it" -> if (count == 1) "1 cambio di piano" else "$count cambi di piano"
        else -> if (count == 1) "1 change of floor" else "$count changes of floor"
    }
}

/**
 * True when the guidance/overlay card should dock as a side panel at BottomStart instead of spanning the bottom:
 * - landscape phones (including compact displays / large display scale): width >= 480dp and width > height * 1.15f;
 * - desk, tablet, and unfolded inner screens: width >= 640dp.
 */
internal fun isHorizontalStationLayout(viewportWidthDp: Float, viewportHeightDp: Float): Boolean =
    (viewportWidthDp >= 480f && viewportWidthDp > viewportHeightDp * 1.15f) || viewportWidthDp >= 640f

/** Responsive max height (in dp) of the guidance sheet across portrait, landscape phones, and desk/tablet detents. */
internal fun computeSheetMaxHeightDp(
    viewportHeightDp: Float,
    topReservedDp: Float,
    snap: StationSheetSnap,
    isHorizontal: Boolean,
): Float {
    val ceiling = (viewportHeightDp - topReservedDp).coerceAtLeast(136f)
    if (isHorizontal) {
        val desk = viewportHeightDp >= 600f
        return when (snap) {
            StationSheetSnap.PEEK ->
                min(
                    ceiling,
                    if (desk) min(260f, max(viewportHeightDp * 0.32f, 168f)) else max(viewportHeightDp * 0.44f, 148f),
                )
            StationSheetSnap.HALF ->
                min(
                    ceiling,
                    if (desk) min(520f, max(viewportHeightDp * 0.62f, 260f)) else max(viewportHeightDp * 0.72f, 210f),
                )
            StationSheetSnap.FULL -> ceiling
        }
    }
    return when (snap) {
        StationSheetSnap.PEEK -> min(ceiling, max(viewportHeightDp * 0.30f, 184f))
        StationSheetSnap.HALF -> min(ceiling, max(viewportHeightDp * 0.48f, 276f))
        StationSheetSnap.FULL -> min(ceiling, max(viewportHeightDp * 0.84f, 320f))
    }
}

/**
 * What lies over the 3D view, pixels from left, top, right and bottom: floating headers and cues, the card in the
 * foreground (under it or, on landscape and desk screens, beside it) and the rail on the right.
 */
internal fun coveredEdges(
    viewportWidthPx: Float,
    viewportHeightPx: Float,
    topStartRect: Rect?,
    topEndRect: Rect?,
    rightRailRect: Rect?,
    bottomCardRect: Rect?,
    isHorizontal: Boolean,
    statusBarTopPx: Float = 0f,
    navBarBottomPx: Float = 0f,
): List<Int> {
    if (viewportWidthPx <= 1f || viewportHeightPx <= 1f) return listOf(0, 0, 0, 0)
    val ts = topStartRect?.takeIf { !it.isEmpty }
    val te = topEndRect?.takeIf { !it.isEmpty }
    val rr = rightRailRect?.takeIf { !it.isEmpty }
    val bc = bottomCardRect?.takeIf { !it.isEmpty }

    // Candidate A: vertical band below top overlays and above bottom sheet/card, clear of right controls rail
    val topA = max(statusBarTopPx, max(ts?.bottom ?: 0f, te?.bottom ?: 0f)).coerceIn(0f, viewportHeightPx * 0.45f)
    val botA =
        (if (bc != null) max(navBarBottomPx, viewportHeightPx - bc.top) else navBarBottomPx).coerceIn(
            0f,
            viewportHeightPx * 0.65f,
        )
    val bandBottomY = viewportHeightPx - botA
    val rightA =
        if (rr != null && rr.bottom > topA + 8f && rr.top < bandBottomY - 8f) {
            (viewportWidthPx - rr.left).coerceIn(0f, viewportWidthPx * 0.22f)
        } else 0f
    val widthA = (viewportWidthPx - rightA).coerceAtLeast(0f)
    val heightA = (viewportHeightPx - topA - botA).coerceAtLeast(0f)
    val areaA = widthA * heightA

    // Candidate B: open right pane beside a side-docked card (landscape phones, tablets, desktop windows)
    val sideDocked =
        bc != null && (isHorizontal || bc.right < viewportWidthPx * 0.68f) && bc.right < viewportWidthPx * 0.72f
    if (sideDocked) {
        val leftHeaderRight =
            if (ts != null && ts.right <= viewportWidthPx * 0.62f && ts.bottom > viewportHeightPx * 0.28f) ts.right
            else 0f
        val leftB = max(bc.right, leftHeaderRight).coerceIn(0f, viewportWidthPx * 0.65f)
        val rightB = if (rr != null) (viewportWidthPx - rr.left).coerceIn(0f, viewportWidthPx * 0.22f) else 0f
        val topB =
            max(
                    statusBarTopPx,
                    if (ts != null && ts.right > leftB + 12f) ts.bottom else 0f,
                )
                .coerceIn(0f, viewportHeightPx * 0.35f)
        val botB = navBarBottomPx.coerceIn(0f, viewportHeightPx * 0.20f)
        val widthB = (viewportWidthPx - leftB - rightB).coerceAtLeast(0f)
        val heightB = (viewportHeightPx - topB - botB).coerceAtLeast(0f)
        if (widthB * heightB > areaA) {
            return listOf(leftB, topB, rightB, botB).map(Float::roundToInt)
        }
    }

    return listOf(0f, topA, rightA, botA).map(Float::roundToInt)
}

/**
 * Frame-0 offline fallback for station UI keys sourced from `shared/i18n/{de,fr,it}.json`, so station controls never
 * flash English while bundled JSON assets are still loading on IO (or in isolated JVM Compose UI tests).
 */
private val STATION_WEB_STRINGS: Map<String, Triple<String, String, String>> =
    mapOf(
        "Start" to Triple("Start", "Départ", "Partenza"),
        "Next" to Triple("Weiter", "Suivant", "Avanti"),
        "Previous step" to Triple("Vorheriger Schritt", "Étape précédente", "Passo precedente"),
        "All steps" to Triple("Alle Schritte", "Toutes les étapes", "Tutti i passi"),
        "Hide all steps" to Triple("Alle Schritte ausblenden", "Masquer toutes les étapes", "Nascondi tutti i passi"),
        "all on one floor" to Triple("alles auf einer Ebene", "tout sur un seul étage", "tutto sullo stesso piano"),
        "The way to {1}" to Triple("Der Weg nach {1}", "Le chemin vers {1}", "Il percorso verso {1}"),
        "You are already there." to Triple("Sie sind schon da.", "Vous y êtes déjà.", "Sei già arrivato."),
        "Escalator" to Triple("Rolltreppe", "Escalator", "Scala mobile"),
        "Stairs" to Triple("Treppe", "Escalier", "Scale"),
        "Lift" to Triple("Lift", "Ascenseur", "Ascensore"),
        "Ramp" to Triple("Rampe", "Rampe", "Rampa"),
        "Level {1}" to Triple("Ebene {1}", "Niveau {1}", "Livello {1}"),
        "Platform {1}" to Triple("Gleis {1}", "Voie {1}", "Binario {1}"),
        "Pier {1}" to Triple("Steg {1}", "Débarcadère {1}", "Pontile {1}"),
        "Bay {1}" to Triple("Kante {1}", "Quai {1}", "Corsia {1}"),
        "· sector {1}" to Triple("· Sektor {1}", "· secteur {1}", "· settore {1}"),
        "Step-free" to Triple("Stufenlos", "Sans marches", "Senza gradini"),
        "Close" to Triple("Schliessen", "Fermer", "Chiudi"),
        "Close the 3D view" to Triple("3D-Ansicht schliessen", "Fermer la vue 3D", "Chiudi la vista 3D"),
        "Show more of the card" to
            Triple("Mehr Infos zeigen", "Afficher plus de la fiche", "Mostra di più della scheda"),
        "Show less of the card" to
            Triple("Weniger Infos zeigen", "Afficher moins de la fiche", "Mostra meno della scheda"),
        "Show the whole station" to
            Triple("Den ganzen Bahnhof zeigen", "Afficher toute la gare", "Mostra tutta la stazione"),
        "The whole way" to Triple("Der ganze Weg", "Tout le chemin", "Tutto il percorso"),
        "The whole station" to Triple("Der ganze Bahnhof", "Toute la gare", "Tutta la stazione"),
        "Then:" to Triple("Danach:", "Puis :", "Poi:"),
        "Start here" to Triple("Hier starten", "Départ ici", "Partenza da qui"),
        "Go here" to Triple("Hierhin", "Aller ici", "Vai qui"),
        "Clear" to Triple("Löschen", "Effacer", "Cancella"),
        "Change" to Triple("Ändern", "Modifier", "Modifica"),
        "From" to Triple("Von", "De", "Da"),
        "To" to Triple("Nach", "À", "A"),
        "Sector" to Triple("Sektor", "Secteur", "Settore"),
        "Play the way through" to Triple("Weg abspielen", "Lire le parcours", "Riproduci il percorso"),
        "Pause the play-through" to
            Triple("Wiedergabe pausieren", "Mettre le parcours en pause", "Metti in pausa la riproduzione"),
        "Walk it in first person" to
            Triple("In der Ich-Perspektive gehen", "Parcourir à la première personne", "Percorrilo in prima persona"),
        "Leave first person" to
            Triple("Ich-Perspektive verlassen", "Quitter la première personne", "Esci dalla prima persona"),
        "Coach {1}" to Triple("Wagen {1}", "Voiture {1}", "Carrozza {1}"),
        "Coach" to Triple("Wagen", "Voiture", "Carrozza"),
        "Class {1}" to Triple("{1}. Klasse", "Classe {1}", "Classe {1}"),
        "Closed" to Triple("Geschlossen", "Fermé", "Chiuso"),
        "Station" to Triple("Bahnhof", "Gare", "Stazione"),
        "Loading the station…" to
            Triple("Bahnhof wird geladen…", "Chargement de la gare…", "Caricamento della stazione…"),
        "3D view of" to Triple("3D-Ansicht von", "Vue 3D de", "Vista 3D di"),
        "Drag to turn, pinch to zoom" to
            Triple(
                "Ziehen zum Drehen, mit zwei Fingern zoomen",
                "Glisser pour tourner, pincer pour zoomer",
                "Trascinare per ruotare, pizzicare per ingrandire",
            ),
        "Turn left" to Triple("Links abbiegen", "Tourner à gauche", "Svoltare a sinistra"),
        "Turn right" to Triple("Rechts abbiegen", "Tourner à droite", "Svoltare a destra"),
        "Bear left" to Triple("Leicht links halten", "Légèrement à gauche", "Tenere la sinistra"),
        "Bear right" to Triple("Leicht rechts halten", "Légèrement à droite", "Tenere la destra"),
        "Turn around" to Triple("Umkehren", "Faire demi-tour", "Fare inversione"),
        "There is no 3D view of this station." to
            Triple(
                "Für diesen Bahnhof gibt es keine 3D-Ansicht.",
                "Il n’y a pas de vue 3D pour cette gare.",
                "Nessuna vista 3D per questa stazione.",
            ),
        "The 3D view could not be loaded." to
            Triple(
                "Die 3D-Ansicht konnte nicht geladen werden.",
                "La vue 3D n’a pas pu être chargée.",
                "Impossibile caricare la vista 3D.",
            ),
        "The 3D view could not be shown" to
            Triple(
                "Die 3D-Ansicht konnte nicht angezeigt werden",
                "La vue 3D n’a pas pu être affichée",
                "Impossibile mostrare la vista 3D",
            ),
        "No way found inside the station for this walk." to
            Triple(
                "Für diesen Fussweg wurde im Bahnhof kein Weg gefunden.",
                "Aucun chemin trouvé dans la gare pour ce parcours.",
                "Nessun percorso trovato nella stazione per questo tragitto.",
            ),
        "Destination" to Triple("Ziel", "Destination", "Destinazione"),
        "Tickets" to Triple("Billette", "Billets", "Biglietti"),
        "Toilets" to Triple("Toiletten", "Toilettes", "Servizi igienici"),
        "Information" to Triple("Information", "Informations", "Informazioni"),
        "Meeting point" to Triple("Treffpunkt", "Point de rencontre", "Punto d’incontro"),
        "Lockers" to Triple("Schliessfächer", "Consignes", "Armadietti"),
        "Entrance" to Triple("Eingang", "Entrée", "Ingresso"),
        "Your location" to Triple("Dein Standort", "Votre position", "La tua posizione"),
        "Where you are" to Triple("Hier bist du", "Vous êtes ici", "Sei qui"),
        "Dropped pin" to Triple("Gesetzte Markierung", "Repère placé", "Segnaposto"),
        "Map centre" to Triple("Kartenmitte", "Centre de la carte", "Centro mappa"),
        "Schematic walls" to Triple("Schematische Wände", "Murs schématiques", "Pareti schematiche"),
        "Show details" to Triple("Details anzeigen", "Afficher les détails", "Mostra dettagli"),
        "Hide details" to Triple("Details ausblenden", "Masquer les détails", "Nascondi dettagli"),
        "First person: heights from the model; walls and rooms are schematic." to
            Triple(
                "Ego-Perspektive: Höhen aus dem Modell; Wände und Räume sind schematisch.",
                "Première personne : hauteurs issues du modèle ; murs et pièces schématiques.",
                "Prima persona: altezze dal modello; pareti e locali sono schematici.",
            ),
    )

internal fun translateStationUiString(english: String, language: String): String {
    val lang = language.lowercase().substringBefore('-').substringBefore('_')
    if (lang != "de" && lang != "fr" && lang != "it") return english
    val row = STATION_WEB_STRINGS[english] ?: return english
    return when (lang) {
        "de" -> row.first
        "fr" -> row.second
        else -> row.third
    }
}

@Composable
internal fun trStation(english: String): String {
    val resolved = tr(english)
    if (resolved != english) return resolved
    return translateStationUiString(english, currentTranslationSnapshot().language)
}
