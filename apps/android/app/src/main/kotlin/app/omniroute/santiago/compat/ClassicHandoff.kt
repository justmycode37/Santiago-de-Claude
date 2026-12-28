package app.omniroute.santiago.compat

import java.util.Locale

/**
 * What a native screen hands to the classic (web) map when "Web version" is tapped: one of the addresses the web app
 * itself reads as it opens. Every target here is an address the web already has a reader for (its layers' readAddress,
 * apps/web/src/layers.ts), so the page opens it as a link would: each layer gets its own history entry, Back closes them one at
 * a time and then returns to native (WebActivity), and an add-on that is off is offered on Settings › Add-ons and
 * opened once it is switched on (apps/web/src/extensions/runtime.ts offerLinkOwner). Nothing is evaluated as script and nothing
 * leaves the phone: the fragment is only the start path of the local page (https://localhost/#…).
 *
 *  - [Hikes]        → `#hikes`                         hiking add-on: the list   (apps/web/src/extensions/hiking/index.ts)
 *  - [Hike]         → `#hike/<id>`                     hiking add-on: that card; an id the web does not know opens
 *                                                       the list instead
 *  - [Event]        → `#event/<id>`                    events add-on: that event's page (apps/web/src/extensions/events)
 *  - [Board]        → `#go=board&id=<UIC>`             core: that stop's departures (src/app/board-widget.ts)
 *  - [Destination]  → `#go=share&title=…&text=geo:…`   core: a pin there and the trip to it (src/shared-place.ts,
 *                                                       app/pins.ts dropPin). It replaces a journey on the web map.
 *  - [Settings]     → `#settings`, [AddOns] → `#settings/addons`
 *
 * Ski, MTB, fares, AR (scan), the places add-on and the 3D station have no address in the web app: their panels open
 * only from the map or the menu. For those, pass no target (null) and the classic map opens as today, with the
 * current journey if there is one ([app.omniroute.santiago.Planner.classic]).
 */
sealed interface ClassicTarget {
    data object Hikes : ClassicTarget
    /** `s:<SchweizMobil feature id>` or `g:<imported GPX id>` (HikingModels.Hike.id). */
    data class Hike(val id: String) : ClassicTarget
    /** CommunityEvent.id (the same catalogue as the web's events add-on, apps/android/tools/community.mjs). */
    data class Event(val id: String) : ClassicTarget
    /** A stop's 7-digit UIC number. */
    data class Board(val uic: String) : ClassicTarget
    /** A point in Switzerland, with an optional label shown on the pin. */
    data class Destination(val lat: Double, val lon: Double, val name: String? = null) : ClassicTarget
    data object Settings : ClassicTarget
    data object AddOns : ClassicTarget
}

object ClassicHandoff {
    /** Switzerland, roughly, as the web's map-start.ts CH_BOUNDS: a pin outside it is refused there. */
    private const val WEST = 5.7
    private const val EAST = 10.7
    private const val SOUTH = 45.6
    private const val NORTH = 48.0
    private const val NAME_MAX = 80

    private val HIKE_ID = Regex("[sg]:[A-Za-z0-9._-]{1,80}")
    private val EVENT_ID = Regex("[A-Za-z0-9][A-Za-z0-9._-]{0,99}")
    private val UIC = Regex("\\d{7}")
    private val CONTROL = Regex("[\\p{Cc}\\p{Cf}\\u2028\\u2029]")
    private val SPACES = Regex("\\s+")

    /**
     * The fragment (with its '#') for [Planner.classic], or null when there is no target or it does not validate: the
     * caller then keeps today's behaviour (the current journey, or the bare map).
     */
    @JvmStatic
    fun fragment(target: ClassicTarget?): String? = when (target) {
        null -> null
        ClassicTarget.Hikes -> "#hikes"
        is ClassicTarget.Hike -> target.id.takeIf(HIKE_ID::matches)?.let { "#hike/" + encode(it) }
        is ClassicTarget.Event -> target.id.takeIf(EVENT_ID::matches)?.let { "#event/" + encode(it) }
        is ClassicTarget.Board -> target.uic.takeIf(UIC::matches)?.let { "#go=board&id=$it" }
        is ClassicTarget.Destination -> destination(target)
        ClassicTarget.Settings -> "#settings"
        ClassicTarget.AddOns -> "#settings/addons"
    }

    /** The first 7-digit UIC of a station's list (StationModel uics, StationCatalog.uicOf), as a [ClassicTarget.Board]. */
    @JvmStatic
    fun board(uics: Iterable<String?>): ClassicTarget.Board? =
        uics.firstNotNullOfOrNull { it?.trim()?.takeIf(UIC::matches) }?.let(ClassicTarget::Board)

    /** Read only the supported local panels. The caller has already validated the app URL and origin. */
    fun screen(fragment: String): ClassicTarget? {
        val hash = fragment.removePrefix("#")
        if (hash.length > 360) return null
        return when (hash) {
            "settings" -> ClassicTarget.Settings
            "settings/addons" -> ClassicTarget.AddOns
            "hikes" -> ClassicTarget.Hikes
            else -> {
                if (!hash.startsWith("hike/") && !hash.startsWith("event/")) return null
                val id = runCatching {
                    java.net.URLDecoder.decode(hash.substringAfter('/'), "UTF-8")
                }.getOrNull() ?: return null
                when {
                    hash.startsWith("hike/") && HIKE_ID.matches(id) -> ClassicTarget.Hike(id)
                    hash.startsWith("event/") && EVENT_ID.matches(id) -> ClassicTarget.Event(id)
                    else -> null
                }
            }
        }
    }

    private fun destination(t: ClassicTarget.Destination): String? {
        if (!t.lat.isFinite() || !t.lon.isFinite() || t.lat !in SOUTH..NORTH || t.lon !in WEST..EAST) return null
        val geo = String.format(Locale.ROOT, "geo:%.6f,%.6f", t.lat, t.lon)
        val name = t.name?.let(::label)
        return "#go=share" + (if (name != null) "&title=" + encode(name) else "") + "&text=" + encode(geo)
    }

    /** A pin's label: one line, no control or format characters, at most [NAME_MAX] characters, null if empty. */
    internal fun label(raw: String): String? {
        val one = raw.replace(CONTROL, " ").replace(SPACES, " ").trim()
        if (one.isEmpty() || one.none(Char::isLetter)) return null
        if (one.length <= NAME_MAX) return one
        // (not inside a surrogate pair)
        val cut = if (one[NAME_MAX - 1].isHighSurrogate()) NAME_MAX - 1 else NAME_MAX
        return one.substring(0, cut).trimEnd()
    }

    /**
     * Percent-encodes everything but A-Z a-z 0-9 - _ . ~ as UTF-8 (a subset of what encodeURIComponent leaves): the
     * web decodes it with decodeURIComponent / URLSearchParams. Pure JVM, so the unit tests need no android.net.Uri.
     */
    internal fun encode(s: String): String {
        val out = StringBuilder(s.length + 8)
        for (b in s.toByteArray(Charsets.UTF_8)) {
            val c = b.toInt() and 0xff
            val ch = c.toChar()
            if (c < 0x80 && (ch.isLetterOrDigit() || ch == '-' || ch == '_' || ch == '.' || ch == '~')) out.append(ch)
            else out.append('%').append(HEX[c shr 4]).append(HEX[c and 0xf])
        }
        return out.toString()
    }

    private const val HEX = "0123456789ABCDEF"
}
