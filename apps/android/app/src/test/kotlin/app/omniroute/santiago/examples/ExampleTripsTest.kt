package app.omniroute.santiago.examples

import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.isRoot
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import app.omniroute.santiago.Planner
import app.omniroute.santiago.journeys.JourneyDetails
import app.omniroute.santiago.journeys.JourneyResults
import app.omniroute.santiago.journeys.planJourneys
import app.omniroute.santiago.journeys.preferredJourney
import app.omniroute.santiago.journeys.sameAs
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.KanteException
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.live.PlanLive
import app.omniroute.santiago.storage.Preferences
import app.omniroute.santiago.transfers.StationTransfers
import app.omniroute.santiago.transfers.StreetRequests
import app.omniroute.santiago.ui.SantiagoTheme
import com.google.protobuf.MessageLite
import java.io.File
import java.io.IOException
import java.util.Locale
import kante.v1.Coord
import kante.v1.Journey
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.PlanRequest
import kante.v1.PlanResponse
import kante.v1.ShareEnd
import kante.v1.SharedJourney
import kotlinx.coroutines.runBlocking
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * What this app shows of the example trips that the website and the iPhone app must show the same way. The app asks its
 * own question, chooses with its own code and draws its own screens; the engine's answers are the stored ones. What to
 * do when it fails: shared/example-trips/README.md. What it shows of each is written to app/build/example-trips/.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h6000dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class ExampleTripsTest {
    @get:Rule val ui = createEmptyComposeRule()
    private lateinit var host: ActivityController<ComponentActivity>

    private val language = Locale.getDefault()

    @Before
    fun setup() {
        Locale.setDefault(Locale.US)
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
    }

    @After
    fun tearDown() {
        clock = null
        Locale.setDefault(language)
        host.pause().stop().destroy()
    }

    @Test
    fun everyExampleIsThere() {
        assertEquals(ExampleTrip.made, ExampleTrip.all.map { it.name })
    }

    @Test
    fun everyExampleIsShownAsInTheOtherApps() {
        val out = File("build/example-trips").apply { mkdirs() }
        val wrong =
            ExampleTrip.all.mapNotNull { x ->
                val shown =
                    try {
                        shown(x)
                    } catch (e: AssertionError) {
                        return@mapNotNull "${x.name}: ${e.message}"
                    }
                File(out, "${x.name}.json").writeText((json(shown) as JSONObject).toString(1))
                differences(x.shows(ExampleTrip.known), shown)
                    .takeIf { it.isNotEmpty() }
                    ?.let { d -> "${x.name} (must show | shows):\n" + d.joinToString("\n") { "  $it" } }
            }
        assertTrue(
            "${wrong.size} of ${ExampleTrip.all.size} examples are shown otherwise than they must be:\n${wrong.joinToString("\n")}",
            wrong.isEmpty(),
        )
    }

    @Test
    fun aChangeIsNoticed() {
        val must = ExampleTrip.all.first { it.name == "one-change" }.shows(ExampleTrip.known)
        val shows = ExampleTrip.all.first { it.name == "one-change" }.shows(ExampleTrip.known)
        at(shows, "trips.0.leaves".split('.')) { "08:11" }
        at(shows, "opened.steps.3.spare".split('.')) { null }
        assertEquals(
            listOf("trips.0.leaves: 08:10 | 08:11", "opened.steps.3.spare: 8 min to spare | nothing"),
            differences(must, shows),
        )
    }

    private fun shown(x: ExampleTrip): Map<String, Any?> {
        val prefs = Preferences.read(x.json.optJSONObject("settings") ?: JSONObject())
        val asked = question(x)
        // The shared recordings predate strict walking limits. Require the flag on the
        // current planner request and compare every other field with the recording.
        val stored =
            x.asked.indexOfFirst { recorded ->
                recorded.toBuilder().setChoose(recorded.choose.toBuilder().setStrictWalk(true)).build() == asked
            }
        if (stored < 0)
            throw AssertionError(
                "the app asks the engine something else than what is stored:\n$asked\nstored:\n${x.asked.first()}",
            )
        var plan =
            try {
                runBlocking {
                    client(x.refused) { x.answers.getOrNull(stored) }.planJourneys(asked, prefs.lessOutside)
                }
            } catch (e: KanteException) {
                if (x.refused?.getInt("code") != e.code || e.message != x.refused.getString("message")) throw e
                return mapOf("trips" to "none")
            }
        var best =
            preferredJourney(plan, asked.arriveBy, prefs.lessOutside, prefs.maxWalkMin.toFloat())
                ?: return mapOf("trips" to "none")
        var now = x.now
        x.json.optJSONObject("later")?.let { later ->
            now = ExampleTrip.seconds(later.getString("now"))
            // (as its half-minute refresh does, before a new way is known: no station's 3D model, and nobody answers
            // for the street)
            val news = runBlocking {
                PlanLive(
                        { q ->
                            x.news.find { it.tripId == q.id && it.serviceDate == q.date }
                                ?: throw IOException("nothing new")
                        },
                        { j, options ->
                            StationTransfers(emptyMap(), StreetRequests(true) { throw IOException("offline") }) { null }
                                .refine(j, options)
                        },
                    )
                    .update(plan, best, asked.options, now * 1000L, alternatives = true, force = true)
            }
            plan = news.plan!!
            best = news.selected
        }
        val from = x.json.getJSONObject("from").getString("name")
        val to = x.json.getJSONObject("to").getString("name")
        val isWalk = plan.hasWalkOnly() && plan.walkOnly.sameAs(best)
        val margin = asked.options.transferMarginS
        // The list: on the tab for public transport, where walking is best the walk's own tab is open first
        val list =
            screen(now) {
                JourneyResults(
                    plan = plan,
                    onSelect = {},
                    selected = plan.journeysList.firstOrNull() ?: best,
                    from = from,
                    to = to,
                    transferMarginS = margin,
                    stepFree = prefs.needsStepFree,
                    modifier = Modifier.fillMaxSize(),
                )
            }
        var day: String? = null
        val trips = mutableListOf<Map<String, Any?>>()
        fun visit(node: SemanticsNode) {
            val heading = node.config.contains(SemanticsProperties.Heading)
            when {
                node.isRow &&
                    node.children.isNotEmpty() &&
                    node.config.getOrElse(SemanticsProperties.ContentDescription) { emptyList() }.isEmpty() -> {
                    trips += Reader(node.seen()).row(day)
                    day = null
                }
                heading -> day = node.seen().single().text.takeIf { it != "Journeys" }
                else -> node.children.forEach(::visit)
            }
        }
        visit(list)
        val card =
            if (!plan.hasWalkOnly()) null
            else
                screen(now) {
                        JourneyResults(
                            plan = plan,
                            onSelect = {},
                            selected = plan.walkOnly,
                            from = from,
                            to = to,
                            transferMarginS = margin,
                            stepFree = prefs.needsStepFree,
                            modifier = Modifier.fillMaxSize(),
                        )
                    }
                    .all()
                    .single { row -> row.isRow && row.seen().any { it.text == "Walking directions" } }
                    .let { Reader(it.seen()).card() } // (at once: the next screen takes its place)
        val open = x.json.opt("open") ?: if (isWalk) "walk" else plan.journeysList.indexOfFirst { it.sameAs(best) } + 1
        val journey: Journey = if (open == "walk") plan.walkOnly else plan.getJourneys(open as Int - 1)
        val sheet =
            screen(now) {
                JourneyDetails(
                    journey = journey,
                    onBack = {},
                    from = from,
                    to = to,
                    transferMarginS = margin,
                    stepFree = prefs.needsStepFree,
                    lessOutside = prefs.lessOutside,
                    modifier = Modifier.fillMaxSize(),
                )
            }
        return linkedMapOf<String, Any?>("trips" to trips).apply {
            card?.let { put("onFoot", it) }
            put("first", if (isWalk) "on foot" else plan.journeysList.indexOfFirst { it.sameAs(best) } + 1)
            put("opened", linkedMapOf<String, Any?>("trip" to open) + Reader(sheet.seen()).opened())
        }
    }

    /** What the app asks for these places, this time and these settings. */
    private fun question(x: ExampleTrip): PlanRequest {
        var asked: PlanRequest? = null
        val model =
            Planner(
                host.get().application,
                client(JSONObject("""{"code":3,"message":"only asked"}""")) {
                    asked = it
                    null
                },
            )
        model.ready = true
        model.storage["app-settings"] = (x.json.optJSONObject("settings") ?: JSONObject()).toString()
        model.settings.load()
        model.origin = place(x.json.getJSONObject("from"))
        model.destination = place(x.json.getJSONObject("to"))
        val by = x.json.optString("arrive")
        model.time = ExampleTrip.seconds(by.ifEmpty { x.json.getString("leave") })
        model.arriveBy = by.isNotEmpty()
        x.json.optJSONArray("via")?.objects()?.single()?.let { via ->
            // (this app has no field for a via: it takes one from a shared trip)
            val end = place(via)
            val share =
                SharedJourney.newBuilder()
                    .setViaStayS(via.optInt("stayMin") * 60)
                    .setVia(ShareEnd.newBuilder().setTitle(end.name).setPos(end.pos).setKanteId(end.id))
                    .build()
            Planner::class
                .java
                .getDeclaredField("sharedVia")
                .apply { isAccessible = true }
                .set(model, model.destination to share)
        }
        model.route()
        ui.waitUntil(12_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            asked != null && !model.loading
        }
        return asked!!
    }

    private fun place(end: JSONObject): Place =
        end.getJSONArray("at").let { at ->
            val pos: Coord = coord(at.getDouble(0), at.getDouble(1))
            Place.newBuilder()
                .setName(end.getString("name"))
                .setPos(pos)
                .apply { if (end.has("id")) setId(end.getString("id")).setKind(PlaceKind.PLACE_KIND_STATION) }
                .build()
        }

    /** The app's own client; [answer] stands for the server, which refuses where there is none. */
    private fun client(refused: JSONObject? = null, answer: (PlanRequest) -> PlanResponse?) =
        KanteClient(
            http =
                OkHttpClient.Builder()
                    .addInterceptor { chain ->
                        val req = chain.request()
                        if (req.url.pathSegments.last() != "Plan") throw IOException("not asked for in this test")
                        val body =
                            Buffer().also {
                                req.body!!.writeTo(it)
                                it.skip(5)
                            }
                        val reply: MessageLite? = answer(PlanRequest.parseFrom(body.readByteArray()))
                        val frame = Buffer()
                        if (reply != null) frame.writeByte(0).writeInt(reply.serializedSize).write(reply.toByteArray())
                        val status =
                            if (reply != null) "grpc-status: 0\r\n"
                            else
                                "grpc-status: ${refused!!.getInt("code")}\r\ngrpc-message: ${refused.getString("message")}\r\n"
                        frame.writeByte(128).writeInt(status.length).write(status.toByteArray())
                        Response.Builder()
                            .request(req)
                            .protocol(Protocol.HTTP_2)
                            .code(200)
                            .message("OK")
                            .header("Content-Type", "application/grpc-web+proto")
                            .body(frame.readByteArray().toResponseBody())
                            .build()
                    }
                    .build(),
        )

    /** The app's clock, in milliseconds: it stands still at the example's time; null: this computer's. */
    private var clock: Long? = null
        set(value) {
            field = value
            val estimate =
                EngineClock::class.java.getDeclaredField("estimate").apply { isAccessible = true }.get(EngineClock)!!
            estimate.javaClass
                .getDeclaredField("wall")
                .apply { isAccessible = true }
                .set(estimate, value?.let { { it } } ?: System::currentTimeMillis)
        }

    /** What is on the screen at [now]. */
    private fun screen(now: Int, content: @Composable () -> Unit): SemanticsNode {
        clock = now * 1000L
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme(language = "en", dark = false) { content() }
            }
        }
        ui.waitForIdle()
        assertEquals("the app's clock stands still", now, EngineClock.nowS())
        return ui.onNode(isRoot(), useUnmergedTree = true).fetchSemanticsNode()
    }
}
