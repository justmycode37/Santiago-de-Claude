package app.omniroute.santiago

import app.omniroute.santiago.kante.AppWire

/** Keep Compose state and native object identity on this side. Each ID names a visit, even on repeat screens. */
internal val Panel.screen: AppWire.Screen
    get() =
        when (this) {
            is Panel.Search -> if (start) AppWire.Screen.START else AppWire.Screen.SEARCH
            is Panel.Info -> AppWire.Screen.PLACE
            is Panel.Board -> AppWire.Screen.BOARD
            is Panel.TripInfo -> AppWire.Screen.SERVICE
            is Panel.Station -> AppWire.Screen.STATION
            is Panel.Addon ->
                when {
                    this.id == "ar" -> AppWire.Screen.AR
                    this.id == "fares" -> AppWire.Screen.FARES
                    sportsTrip != null -> AppWire.Screen.OUTING
                    this.id == "events" || this.id == "places" -> AppWire.Screen.COMMUNITY
                    else -> AppWire.Screen.ADDON
                }
            Panel.Time -> AppWire.Screen.TIME
            Panel.Results -> AppWire.Screen.RESULTS
            Panel.Details -> AppWire.Screen.DETAILS
            Panel.Nearby -> AppWire.Screen.NEARBY
            Panel.Onboard -> AppWire.Screen.ONBOARD
            Panel.Settings -> AppWire.Screen.SETTINGS
            Panel.Now -> AppWire.Screen.NOW
            is Panel.Explore -> AppWire.Screen.EXPLORE
            Panel.Stations3d -> AppWire.Screen.STATIONS
            Panel.Intro -> AppWire.Screen.ONBOARDING
            Panel.FollowRide -> AppWire.Screen.FOLLOW
            Panel.Options -> AppWire.Screen.OPTIONS
            Panel.Saved -> AppWire.Screen.SAVED
            Panel.Language -> AppWire.Screen.LANGUAGE
            Panel.Privacy -> AppWire.Screen.PRIVACY
            Panel.Addons -> AppWire.Screen.ADDONS
        }

internal fun PanelStack.transition(event: AppWire.Event, next: Panel? = null): AppWire.Update {
    val cards = mapIndexed { index, panel -> AppWire.Card(index, panel.screen) }
    val state = AppWire.State(page = AppWire.Page.MAP, stacks = listOf(emptyList(), cards, emptyList()))
    val reply = AppWire.transition(AppWire.Transition(event, state))
    renderVisits(reply.state.stacks[AppWire.Page.MAP.ordinal].map { it.id }, next)
    return reply
}
