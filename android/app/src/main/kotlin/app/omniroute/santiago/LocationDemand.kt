package app.omniroute.santiago

/** User-initiated fixes, active guidance and opted-in speed measurement outlive panels.
 * A screen with no map or position control needs neither one-second GPS nor the compass. */
internal fun needsForegroundPosition(
    panel: Panel?,
    ready: Boolean,
    following: Boolean,
    locating: Boolean,
    measuring: Boolean,
    pickingPin: Boolean,
    showingCategory: Boolean,
): Boolean {
    if (following || locating) return true
    if (!ready) return false
    if (measuring || pickingPin) return true
    return when (panel) {
        Panel.Settings, Panel.Addons, Panel.Language, Panel.Intro, Panel.Options, Panel.Saved -> false
        is Panel.Addon -> panel.id != "fares"
        is Panel.Search -> showingCategory
        else -> true
    }
}
