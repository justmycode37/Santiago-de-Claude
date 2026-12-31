package app.omniroute.santiago.map

/** The maps that the engine has, by its names for them. */
internal enum class BaseMap(val styleName: String) {
    DAY("light"),
    NIGHT("dark"),
    AERIAL("satellite"),
}

/** Channels of the engine. */
internal const val ROUTE = "transit.route"
internal const val TRAILS = "shapes.trails"

internal const val HIKING_CREDIT = "© FEDRO + canton"
internal const val HIKING_URL = "https://www.astra.admin.ch/astra/en/home.html"
internal const val RELIEF_CREDIT = "© Mapterhorn · swissALTI3D © swisstopo"
internal const val RELIEF_CREDITS_URL = "https://mapterhorn.com/attribution/"
