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

/** What the engine lays over the ground for hikers (its channel `overlay`): the signposted trails of Switzerland. */
internal const val HIKING_OVERLAY =
    """{"address":"https://wmts.geo.admin.ch/1.0.0/ch.astra.wanderland/default/current/3857/{z}/{x}/{y}.png",""" +
        """"deepest":18,"box":[5.140242,45.398181,11.47757,48.230651],"alpha":0.6}"""
internal const val HIKING_CREDIT = "© FEDRO + canton"
internal const val HIKING_URL = "https://www.astra.admin.ch/astra/en/home.html"
internal const val RELIEF_CREDIT = "© Mapterhorn · swissALTI3D © swisstopo"
internal const val RELIEF_CREDITS_URL = "https://mapterhorn.com/attribution/"
