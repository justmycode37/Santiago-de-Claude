package app.omniroute.santiago.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.Planner
import app.omniroute.santiago.journeys.phrase
import app.omniroute.santiago.kante.ENGINE
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

internal data class PrivacyHost(
    val name: String,
    val domains: List<String>,
    val description: String,
    val translateName: Boolean = false,
)

/**
 * Facts shown on Settings › Privacy. Every entry reflects what this Android app actually keeps on the device and sends
 * over the network (packaged offline photos and camera models do not contact GitHub or Wikimedia at runtime).
 */
internal object PrivacyNotice {
    val serverHost: String
        get() = ENGINE.toHttpUrlOrNull()?.host ?: ENGINE

    val others: List<PrivacyHost> =
        listOf(
            PrivacyHost(
                name = "swisstopo",
                domains =
                    listOf("vectortiles.geo.admin.ch", "wmts.geo.admin.ch", "3d.geo.admin.ch", "api3.geo.admin.ch"),
                description =
                    "Draws the map, aerial imagery, hiking overlay, 3D buildings and 3D terrain. With the Hiking add-on, searches hikes and loads height profiles for hikes you open, including imported GPX tracks. If you enable swisstopo search, searches addresses and places.",
            ),
            PrivacyHost(
                name = "Mapterhorn",
                domains = listOf("tiles.mapterhorn.com"),
                description = "Elevation tiles for relief shading on the map and for the 3D terrain view.",
            ),
            PrivacyHost(
                name = "Opendata.ch",
                domains = listOf("transport.opendata.ch"),
                description =
                    "Gets the stations and times of a journey you open for ticket fares, and coach or occupancy data when our server does not have it.",
            ),
            PrivacyHost(
                name = "Google Translate",
                domains = listOf("translate.googleapis.com"),
                description =
                    "Only when you choose a language other than English, German, French or Italian and allow it: the language and static app labels. Stop, line and place names and what you type are never sent.",
            ),
            PrivacyHost(
                name = "LiftRadar",
                domains = listOf("liftradar.eu"),
                description =
                    "Only in the Ski areas add-on when checking open lifts and lift busyness for ski areas you open.",
            ),
            PrivacyHost(
                name = "Lift companies",
                domains = emptyList(),
                description =
                    "Only when you open a ski area’s piste map: the website hosting that piste map gets which map you opened.",
                translateName = true,
            ),
        )
}

@Composable
internal fun PrivacyScreen(model: Planner, modifier: Modifier = Modifier) {
    val colors = santiagoColors
    Column(modifier.fillMaxSize().background(colors.settingsBg)) {
        TopBar(tr("Privacy")) { model.back() }
        LazyColumn(
            modifier = Modifier.fillMaxSize(),
            contentPadding = PaddingValues(bottom = 32.dp),
        ) {
            item(key = "intro") {
                Group {
                    PrivacyParagraph(
                        tr(
                            "There is no account, no advertising and no analytics. To plan a journey the app has to send some things over the internet. This page lists all of them.",
                        ),
                    )
                }
            }

            item(key = "device-head") {
                SettingsSectionHeader("Stays on this device", accentColor = colors.barSecondary)
            }
            item(key = "device-group") {
                Column {
                    Group {
                        PrivacyParagraph(
                            tr(
                                "Your settings, appearance and language. Walking and accessibility settings are also sent with server journey requests, as listed below.",
                            ),
                        )
                        SettingsRowDivider()
                        PrivacyParagraph(tr("Home, Work, starred places, and places you pin on the Now page."))
                        SettingsRowDivider()
                        PrivacyParagraph(tr("Your search history. You can switch it off or clear it in Settings."))
                        SettingsRowDivider()
                        PrivacyParagraph(
                            phrase(
                                "The journeys last shown on the Now page while Remember searches is on, with your position rounded to about {1} metres, until you clear search history, turn off location, or open the app more than {2} hours later.",
                                10,
                                12,
                            ),
                        )
                        SettingsRowDivider()
                        PrivacyParagraph(
                            tr(
                                "The measurements behind “Learn my walking speed” while it is on. The walking speed they set is sent like any walking speed.",
                            ),
                        )
                        SettingsRowDivider()
                        PrivacyParagraph(
                            tr(
                                "The trips kept for fare suggestions while Trip history is on, and the travel profile you enter with them.",
                            ),
                        )
                        SettingsRowDivider()
                        PrivacyParagraph(
                            tr(
                                "Journeys you save, and what an add-on keeps, including your imported GPX hikes and ski or bike speed measurements.",
                            ),
                        )
                        SettingsRowDivider()
                        PrivacyParagraph(
                            tr(
                                "Your departure reminders, and the journey you follow in the notification. This device creates them itself without a push service.",
                            ),
                        )
                        SettingsRowDivider()
                        PrivacyParagraph(
                            tr(
                                "What the departures widget and launcher shortcuts show: the stop you chose and its departures, and your Home, Work and recent destinations.",
                            ),
                        )
                        SettingsRowDivider()
                        PrivacyParagraph(
                            tr(
                                "The camera image and what Scan and AR read in it. Signs and displays are matched on this device against the packaged stop data and models.",
                            ),
                        )
                    }
                    GroupFootnote(
                        tr(
                            "Deleting the app removes its local data from this device. Settings and saved places may be included in Android backup if it is enabled on this device.",
                        ),
                    )
                }
            }

            item(key = "server-head") {
                SettingsSectionHeader("Sent to our server", accentColor = colors.barSecondary)
            }
            item(key = "server-group") {
                Column {
                    Group {
                        PrivacyParagraph(
                            phrase(
                                "Journeys, walks, search and live vehicles come from our own server, {1}. It is reached through Tailscale, which passes requests on and cannot read them. The server gets:",
                                PrivacyNotice.serverHost,
                            ),
                        )
                        SettingsRowDivider()
                        PrivacyParagraph(
                            tr(
                                "What you type in search, with your position or the middle of the map so nearby places come first. Category searches use packaged data on this device.",
                            ),
                        )
                        SettingsRowDivider()
                        PrivacyParagraph(
                            tr(
                                "The start, end and via stops of journeys and walks planned on the server, together with your walking, accessibility, hill, transfer-time and transport settings. When the on-device engine answers from cached files, your location and saved places stay on this device.",
                            ),
                        )
                        SettingsRowDivider()
                        PrivacyParagraph(
                            tr(
                                "The part of the map you view for live vehicles when browsing without your location or a followed trip.",
                            ),
                        )
                        SettingsRowDivider()
                        PrivacyParagraph(
                            tr(
                                "The stops whose departures you open, the vehicles and trains you view, and live updates for public journeys, departure reminders and the departures widget.",
                            ),
                        )
                        SettingsRowDivider()
                        PrivacyParagraph(
                            tr(
                                "While the app is open, the timetable and map files loaded for the on-device engine: the timetable, footpaths, line shapes, and map squares around you, search results and planned routes. They stay in app cache until Android needs the space or the app is deleted.",
                            ),
                        )
                        SettingsRowDivider()
                        PrivacyParagraph(
                            tr(
                                "A point you tap to drop a pin or set Home or Work, when looking up its address on the server.",
                            ),
                        )
                        SettingsRowDivider()
                        PrivacyParagraph(tr("Your IP address, as with every internet request."))
                    }
                    GroupFootnote(
                        tr(
                            "The server stores none of these requests. Tailscale may keep its own records of the connections.",
                        ),
                    )
                }
            }

            item(key = "shared-head") {
                SettingsSectionHeader("Shared journeys", accentColor = colors.barSecondary)
            }
            item(key = "shared-group") {
                Group {
                    PrivacyParagraph(
                        tr(
                            "A shared journey is encoded in its link, or stored briefly as a short link on our server when you tap Share. It contains the start, end, via stops and rides with their times. Anyone who has the link can see it, and opening it asks our server for those trains and place names.",
                        ),
                    )
                    SettingsRowDivider()
                    PrivacyParagraph(
                        tr(
                            "A journey from your location starts in the link at the stop where you get on. On foot all the way, or with a via stop before the first ride, it starts where you stand.",
                        ),
                    )
                }
            }

            item(key = "others-head") {
                SettingsSectionHeader("Sent to others", accentColor = colors.barSecondary)
            }
            item(key = "others-group") {
                Column {
                    Group {
                        PrivacyNotice.others.forEachIndexed { index, host ->
                            if (index > 0) SettingsRowDivider()
                            PrivacyHostRow(host)
                        }
                    }
                    GroupFootnote(tr("Each of these sees your IP address and what is listed."))
                }
            }

            item(key = "notes") {
                Column(
                    modifier = Modifier.fillMaxWidth().padding(top = 12.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    GroupFootnote(
                        tr(
                            "Opening an external link, such as a ticket at sbb.ch, OpenStreetMap or a place’s website, takes you to that website in your browser.",
                        ),
                    )
                    GroupFootnote(
                        tr(
                            "Your position comes from Android only after you grant location permission. While you follow a journey with the trip notification or get-off vibration on, the foreground service also reads location with the screen off until you arrive or stop guidance.",
                        ),
                    )
                }
            }
        }
    }
}

@Composable
private fun PrivacyParagraph(text: String) {
    Text(
        text = text,
        color = santiagoColors.ink,
        fontSize = 15.sp,
        lineHeight = 21.sp,
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp),
    )
}

@Composable
private fun PrivacyHostRow(host: PrivacyHost) {
    val colors = santiagoColors
    Column(
        modifier =
            Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp).semantics(mergeDescendants = true) {},
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Text(
            text = if (host.translateName) tr(host.name) else host.name,
            color = colors.ink,
            fontSize = 15.sp,
            fontWeight = FontWeight.SemiBold,
        )
        if (host.domains.isNotEmpty()) {
            Text(
                text = host.domains.joinToString("\n"),
                color = colors.muted,
                fontSize = 12.5.sp,
                lineHeight = 17.sp,
                fontFamily = FontFamily.Monospace,
            )
        }
        Text(
            text = tr(host.description),
            color = colors.ink,
            fontSize = 14.sp,
            lineHeight = 20.sp,
        )
    }
}
