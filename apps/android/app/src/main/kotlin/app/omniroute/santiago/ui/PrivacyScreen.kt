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
import java.util.Locale
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

internal data class PrivacyHost(
    val name: String,
    val domains: List<String>,
    val description: String,
    val translateName: Boolean = false,
    /** What stands for `{1}` in [description], kilometres: a text to be translated has no digits in it. */
    val km: Double? = null,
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
                    "Draws the map. It gets the parts you look at, in 3D also for the land and buildings there. For when there is no network it also gets the area up to about {1} km around you, and the area along a journey you follow. With the Hiking add-on: the hikes you search for, and the path of a hike you open, one of your own too, for its height profile.",
                km = 2.5,
            ),
            PrivacyHost(
                name = "Mapterhorn",
                domains = listOf("tiles.mapterhorn.com"),
                description =
                    "Holds the heights for the relief on the map and in 3D. It gets the parts of the map you look at.",
            ),
            PrivacyHost(
                name = "Opendata.ch",
                domains = listOf("transport.opendata.ch"),
                description = "Gets the stations and times of a journey you open, for its ticket price.",
            ),
            PrivacyHost(
                name = "Google Translate",
                domains = listOf("translate.googleapis.com"),
                description =
                    "Only when you choose a language other than English, German, French or Italian and allow it: the language and static app labels. Stop, line and place names and what you type are never sent.",
            ),
            PrivacyHost(
                name = "Google Maps",
                domains = listOf("maps.app.goo.gl", "goo.gl"),
                description =
                    "Only when you share a short Google Maps link with the app: that link, to find out which place it means.",
            ),
            PrivacyHost(
                name = "LiftRadar",
                domains = listOf("liftradar.eu"),
                description = "Only when you tap “Check which lifts are open” in Ski day: the ski area.",
            ),
            PrivacyHost(
                name = "Lift companies",
                domains = emptyList(),
                description =
                    "Only when you open a ski area’s piste map: the website hosting that piste map gets which map you opened.",
                translateName = true,
            ),
            PrivacyHost(
                name = "Websites with photos",
                domains = emptyList(),
                description =
                    "Only when you tap “Show photo” or “Show logo” for a place: Wikimedia, or the website that OpenStreetMap names for the picture, gets which picture you load.",
                translateName = true,
            ),
        )
}

@Composable
internal fun PrivacyScreen(model: Planner, modifier: Modifier = Modifier) {
    val colors = santiagoColors
    Column(modifier.fillMaxSize().background(colors.settingsBg)) {
        TopBar(tr("Privacy"), back = { model.back() })
        LazyColumn(
            modifier = Modifier.fillMaxSize(),
            contentPadding = PaddingValues(bottom = 32.dp),
        ) {
            item(key = "intro") {
                Group {
                    PrivacyParagraph(
                        tr(
                            "There is no account, no advertising and no analytics. Your device works out much by itself, but the app has to send some things over the internet. This page lists all of them.",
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
                                "Your device processes your position, searches, journeys, walks, departures and live vehicle locations.",
                            ),
                        )
                        SettingsRowDivider()
                        PrivacyParagraph(
                            tr(
                                "Your language, walking speed, accessibility choices and other journey settings.",
                            ),
                        )
                        SettingsRowDivider()
                        PrivacyParagraph(tr("Home, Work, the places you star, and the ones you pin on the Now page."))
                        SettingsRowDivider()
                        PrivacyParagraph(tr("Your search history. You can switch it off or clear it in Settings."))
                        SettingsRowDivider()
                        PrivacyParagraph(
                            phrase(
                                "The journeys that the Now page last showed, and where you were then, until you switch off “Remember searches”, clear your search history, turn off location for the app, or open it more than {1} hours later.",
                                12,
                            ),
                        )
                        SettingsRowDivider()
                        PrivacyParagraph(
                            phrase(
                                "What you were doing in the app, with the journey on show, for up to {1} hours, so that Android can bring you back to it. It is deleted when you start the app anew.",
                                12,
                            ),
                        )
                        SettingsRowDivider()
                        PrivacyParagraph(
                            tr(
                                "The measurements used by “Adjust to how I walk” while it is on.",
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
                            "Deleting the app removes all of it from this device. If Android’s backup is on, it can hold what is listed here too, except the journeys of the Now page.",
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
                                "Your device requests data files and version information from {1} through Cloudflare. Your searches, routes and map views are processed on this device.",
                                PrivacyNotice.serverHost,
                            ),
                        )
                        SettingsRowDivider()
                        PrivacyParagraph(
                            tr(
                                "The app downloads the nationwide timetable, delays and station data. A journey you follow or a reminder can refresh delays in the background.",
                            ),
                        )
                        SettingsRowDivider()
                        PrivacyParagraph(
                            tr(
                                "For some public lookups, the app downloads additional files for an area. The server can infer the area from the files requested. Personal requests use only data already on your device.",
                            ),
                        )
                        SettingsRowDivider()
                        PrivacyParagraph(
                            tr(
                                "For the order of train coaches, the app can send the operator, train number and date.",
                            ),
                        )
                        SettingsRowDivider()
                        PrivacyParagraph(tr("Your IP address, as with every internet request."))
                    }
                    GroupFootnote(
                        tr(
                            "The server stores none of these requests. Cloudflare may keep its own records of the connections.",
                        ),
                    )
                }
            }

            item(key = "shared-head") {
                SettingsSectionHeader("Shared journeys", accentColor = colors.barSecondary)
            }
            item(key = "shared-group") {
                Column {
                    Group {
                        PrivacyParagraph(
                            tr(
                                "A shared journey is its link and nothing else: our server keeps nothing of it. The link says where the journey starts and ends, the stops you added on the way, and its rides with their times. Anyone who has the link can see it.",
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
        color = santiagoColors.barText,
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
            color = colors.barText,
            fontSize = 15.sp,
            fontWeight = FontWeight.SemiBold,
        )
        if (host.domains.isNotEmpty()) {
            Text(
                text = host.domains.joinToString("\n"),
                color = colors.barSecondary,
                fontSize = 12.5.sp,
                lineHeight = 17.sp,
                fontFamily = FontFamily.Monospace,
            )
        }
        Text(
            text =
                host.km?.let { phrase(host.description, kilometres(it, currentTranslationSnapshot().language)) }
                    ?: tr(host.description),
            color = colors.barText,
            fontSize = 14.sp,
            lineHeight = 20.sp,
        )
    }
}

/**
 * As it is written in that language, whatever the phone is set to: "2.5" in English, "2,5" in German, French and
 * Italian.
 */
internal fun kilometres(km: Double, language: String): String =
    String.format(Locale.forLanguageTag(language), "%.1f", km)
