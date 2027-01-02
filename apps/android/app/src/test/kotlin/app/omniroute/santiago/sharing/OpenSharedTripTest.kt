package app.omniroute.santiago.sharing

import android.app.Application
import android.os.Looper
import android.os.SystemClock
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.Effect
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.incoming.previewKey
import app.omniroute.santiago.journeys.VIA_ROLE
import app.omniroute.santiago.journeys.moved
import app.omniroute.santiago.journeys.offer
import app.omniroute.santiago.journeys.staying
import app.omniroute.santiago.journeys.swissTime
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.KanteException
import app.omniroute.santiago.kante.LocalEngine
import app.omniroute.santiago.kante.PlanSession
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.asRef
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.localClient
import app.omniroute.santiago.map.TripPin
import app.omniroute.santiago.system.Fix
import com.google.protobuf.MessageLite
import java.io.IOException
import java.util.concurrent.CopyOnWriteArrayList
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Line
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.PlaceRef
import kante.v1.PlanRequest
import kante.v1.PlanResponse
import kante.v1.Quay
import kante.v1.ReverseRequest
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Via
import kante.v1.Walk
import kante.v1.WalkKind
import kante.v1.WantedChange
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/** A link or a kept trip, opened in the real [Planner] with an engine that answers as [answer] says. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class OpenSharedTripTest {
    @get:Rule val rules = SharedRules.use()
    private val app: Application
        get() = ApplicationProvider.getApplicationContext()

    private val scope = CoroutineScope(Dispatchers.Unconfined)
    private val asked = CopyOnWriteArrayList<String>()
    private val plans = CopyOnWriteArrayList<PlanRequest>()
    private val effects = CopyOnWriteArrayList<Effect>()
    private val said
        get() = effects.filterIsInstance<Effect.Message>().map { it.text }

    private val engine = PlanSession(LocalEngine.Answer.None)
    private var online = true
    private var refusal: String? = null
    private var answer: PlanResponse = PlanResponse.getDefaultInstance()

    private val dep = (EngineClock.nowS().toInt() / 60 + 120) * 60
    private val olten = station(218, "Olten")
    private val bern = station(7000, "Bern")

    private fun station(n: Int, name: String) =
        Place.newBuilder()
            .setId("st:Parentch:1:sloid:$n")
            .setName(name)
            .setPos(coord(47.0, 7.5 + n / 1e4))
            .setKind(PlaceKind.PLACE_KIND_STATION)
            .build()

    /** The IC 1 from Olten to Bern, which leaves at [at]. */
    private fun train(id: String, at: Int = dep): Journey {
        fun call(place: Place) =
            StopCall.newBuilder()
                .setQuay(Quay.newBuilder().setStationId(place.id).setStationName(place.name).setPos(place.pos))
        val ride =
            RideLeg.newBuilder()
                .setTripId(id)
                .setLine(Line.newBuilder().setCategory("IC").setName("IC1"))
                .setFrom(call(olten).setSeq(1).setDep(at).setAimedDep(at))
                .setTo(call(bern).setSeq(2).setArr(at + 1600).setAimedArr(at + 1600))
        return Journey.newBuilder()
            .setId(id)
            .setDep(at)
            .setArr(at + 1600)
            .addLegs(Leg.newBuilder().setRide(ride))
            .build()
    }

    private fun PlanResponse.wanted(id: String?, vararg changes: WantedChange.Builder): PlanResponse {
        val choice = choice.toBuilder()
        if (id != null) choice.wanted = id
        changes.forEach { choice.addChanges(it) }
        return toBuilder().setFrom(olten).setTo(bern).setChoice(choice).build()
    }

    private fun change() = WantedChange.newBuilder().setStop("Olten").setDep(dep)

    private fun planner(): Planner {
        val client =
            localClient(engine) { name, sent ->
                if (!online) throw IOException("offline")
                if (name == "Plan" || name == "Reverse" || name == "Refresh") asked += name
                val body: MessageLite =
                    when (name) {
                        "Plan" -> {
                            plans += PlanRequest.parseFrom(sent)
                            refusal?.let { throw KanteException(3, it) }
                            answer
                        }
                        "Reverse" -> {
                            val sought = ReverseRequest.parseFrom(sent)
                            if (sought.hasPos()) Place.newBuilder().setName("Pinned location").build()
                            else
                                listOf(olten, bern).firstOrNull { it.id == sought.station }
                                    ?: Place.getDefaultInstance()
                        }
                        else -> throw IOException("Not in this test: $name")
                    }
                if (name == "Reverse" && body.serializedSize == 0) throw KanteException(5, "Not found")
                body
            }
        val model = Planner(app, client)
        model.ready = true
        scope.launch { model.effects.collect { effects += it } }
        return model
    }

    private fun Planner.settle() {
        val until = System.nanoTime() + 10_000_000_000
        do {
            shadowOf(Looper.getMainLooper()).idle()
            Thread.sleep(5)
        } while (loading && System.nanoTime() < until)
        assertTrue("still loading", !loading)
        shadowOf(Looper.getMainLooper()).idle()
    }

    private fun link(): String = requireNotNull(sentTrip(buildShare(olten, bern, train("a")), train("a")).link)

    private fun key() = requireNotNull(previewKey(link()))

    @Before
    fun prepare() {
        assertTrue(app.getSharedPreferences("santiago.shared", 0).edit().clear().commit())
    }

    @After fun done() = scope.cancel()

    /** From where the traveller stands to a kept place, its pages, a retry and its delays: the same as any other. */
    @Test
    fun aTripFromTheirOwnPositionIsPlannedAsAnyOther() {
        val model = planner()
        val here = coord(47.02, 7.53)
        model.fix = Fix(here, 8f, SystemClock.elapsedRealtime(), null, null)
        assertTrue(model.library.savePlace(bern, "home"))
        answer = offer(train("a")).wanted(null).toBuilder().setLater("next").build()
        model.choose(bern)
        model.settle()
        assertEquals("a", model.active?.id)
        assertEquals(PlaceRef.newBuilder().setPos(here).build(), plans.single().from)
        assertEquals(PlaceRef.newBuilder().setId(bern.id).setPos(bern.pos).build(), plans.single().to)
        runBlocking { model.refreshTimes(force = true, now = EngineClock.onPhone(dep * 1000L)) }
        answer = offer(train("b", dep + 600)).wanted(null)
        model.page("next")
        model.settle()
        assertEquals("next", plans.last().page)
        model.routeAgain()
        model.settle()
        assertEquals(listOf("Plan", "Refresh", "Plan", "Plan"), asked)
        assertTrue(engine.remoteCalls.isEmpty())
    }

    @Test
    fun aLinkShowsItsTrainsWithOneQuestionForTheTrip() {
        answer = offer(train("other", dep - 600), train("a")).wanted("a")
        val model = planner()
        model.openLink(key())
        model.settle()
        assertEquals(listOf("Plan", "Reverse", "Reverse"), asked.sorted())
        val plan = plans.single()
        // (from the place itself, so that the walk to the platform is counted)
        assertEquals(olten.pos to bern.id, plan.from.pos to plan.to.id)
        assertFalse(plan.from.hasId())
        assertEquals(dep - 60, plan.time)
        val wanted = plan.choose.wanted.rides.split('|')
        assertEquals(listOf(olten.id, "$dep", bern.id), wanted.take(3))
        assertEquals("a", model.active?.id)
        assertEquals(Panel.Details, model.panel)
        assertEquals("Olten" to "Bern", model.origin?.name to model.destination?.name)
        assertEquals(emptyList<String>(), said)
        // Shared on as it came, and planned again with the line's whole name.
        assertEquals(buildShare(olten, bern, train("a")).rides, model.shareRecord()?.rides)
        model.routeAgain()
        model.settle()
        assertEquals(ridesOf(train("a")), plans.last().choose.wanted.rides)
    }

    @Test
    fun whatIsNoLongerAsItWasIsSaid() {
        val model = planner()
        answer = offer(train("a", dep + 120)).wanted("a", change().setDepNow(dep + 120))
        model.openLink(key())
        model.settle()
        assertEquals(listOf("Now leaves Olten at ${swissTime(dep + 120)} instead of ${swissTime(dep)}"), said)
        assertEquals("a", model.active?.id)
        effects.clear()
        answer = offer(train("next", dep + 1800)).wanted(null, change())
        model.openLink(key())
        model.settle()
        assertEquals(listOf("The ${swissTime(dep)} from Olten no longer runs."), said)
        assertEquals("next", model.active?.id)
        effects.clear()
        answer = offer(train("a")).wanted("a", change().setDepNow(dep).setLineNow("7"))
        model.openLink(key())
        model.settle()
        assertEquals(listOf("The ${swissTime(dep)} from Olten is now line 7"), said)
        assertEquals(3, plans.size)
    }

    @Test
    fun aKeptTripIsCalledByItsNewNameOnceItWasSeen() {
        val model = planner()
        val old = buildShare(olten, bern, train("a"))
        assertTrue(model.library.saveTrip(old, dep, dep + 1600))
        answer = offer(train("b", dep + 120)).wanted("b", change().setDepNow(dep + 120))
        model.openShared(old)
        model.settle()
        assertEquals(old.rides, plans.single().choose.wanted.rides)
        assertNull(model.library.findTrip(old))
        assertEquals(ridesOf(train("b", dep + 120)), model.library.trips.single().trip.rides)
        assertEquals(dep + 120, model.library.trips.single().dep)
    }

    /** Told without the map, its walk guessed: asked for again until the server answers. */
    @Test
    fun aTripToldWithoutTheMapIsAskedForAgain() {
        fun walked(isGuessed: Boolean): Journey {
            val walk =
                Walk.newBuilder()
                    .setKind(WalkKind.WALK_KIND_ACCESS)
                    .setDep(dep - 300)
                    .setArr(dep - 60)
                    .setDurationS(240)
                    .setDistanceM(300)
                    .setApproximate(isGuessed)
            return train("a").toBuilder().setDep(dep - 300).addLegs(0, Leg.newBuilder().setWalk(walk)).build()
        }
        val model = planner()
        fun again() {
            val job = scope.launch(Dispatchers.Main) { model.refreshTimes(true) }
            val until = System.nanoTime() + 10_000_000_000
            while (!job.isCompleted && System.nanoTime() < until) {
                shadowOf(Looper.getMainLooper()).idle()
                Thread.sleep(5)
            }
            assertTrue(job.isCompleted)
        }
        fun isGuessed() = requireNotNull(model.active).getLegs(0).walk.approximate
        answer = offer(walked(true)).wanted("a")
        model.openLink(key())
        model.settle()
        assertTrue(isGuessed())
        again()
        assertEquals("still no server", 2 to true, plans.size to isGuessed())
        answer = offer(train("other", dep - 600), walked(false)).wanted("a").toBuilder().setRealtime(true).build()
        again()
        assertEquals(3 to false, plans.size to isGuessed())
        assertEquals(ridesOf(train("a")), plans.last().choose.wanted.rides)
        assertEquals(listOf("other", "a"), model.plan?.journeysList?.map { it.id })
        assertEquals("a" to Panel.Details, model.active?.id to model.panel)
        assertEquals(emptyList<String>(), said)
        again()
        assertEquals("once", 3, plans.size)

        plans.clear()
        answer = offer(walked(true)).wanted("a")
        val kept = buildShare(olten, bern, train("a"))
        assertTrue(model.library.saveTrip(kept, dep, dep + 1600))
        model.openShared(kept)
        model.settle()
        assertTrue(isGuessed())
        again()
        assertEquals("a saved trip too", 2, plans.size)
    }

    /** The pins of a journey are moved on the map: what goes there is planned, and all else about the trip stays. */
    @Test
    fun aViaMovedOnTheMapKeepsItsStayAndTheOthers() {
        val thun = station(7100, "Thun")
        fun via(place: Place, stay: Int) =
            Via.newBuilder().setPlace(place.asRef().toBuilder().setName(place.name)).setStayS(stay).build()
        val vias = listOf(via(olten, 600), via(thun, 1200))
        val model = planner()
        answer = offer(train("a").toBuilder().addAllVia(vias).build()).wanted("a")
        model.openShared(buildShare(olten, bern, train("a"), vias = vias))
        model.settle()
        assertEquals(vias.map { it.stayS }, plans.last().viaList.map { it.stayS })
        // Nothing of Switzerland, and no such via.
        val before = plans.size
        model.movePin(TripPin.Via(1), coord(48.8, 9.0))
        model.movePin(TripPin.Via(2), coord(46.9, 7.6))
        assertEquals(before, plans.size)
        val there = coord(46.9, 7.6)
        answer = offer(train("b")).wanted(null)
        model.movePin(TripPin.Via(1), there)
        assertEquals(there, model.askedVias[1].place.pos)
        model.settle()
        fun last() = plans.last().viaList.map { Triple(it.place.id, it.place.pos.takeIf { p -> p == there }, it.stayS) }
        assertEquals(listOf(Triple(olten.id, null, 600), Triple("", there, 1200)), last())
        // (a start is asked for by where it is: the way to its platform is part of the journey)
        assertEquals(olten.pos to bern.id, plans.last().from.pos to plans.last().to.id)
        // The destination goes somewhere else, and the way there still leads through both.
        model.movePin(TripPin.End, coord(46.95, 7.45))
        model.settle()
        assertEquals(listOf(600, 1200), plans.last().viaList.map { it.stayS })
        assertEquals("Dropped pin", model.destination?.name)
        assertEquals(coord(46.95, 7.45), plans.last().to.pos)
    }

    /** Set by a search or a pin, kept in the list: each change plans again at once. */
    @Test
    fun viaStopsAreSetWhilePlanning() {
        val thun = station(7100, "Thun")
        val biel = station(4300, "Biel/Bienne")
        val cafe = Place.newBuilder().setName("Café").setPos(coord(46.95, 7.44)).build()
        val model = planner()
        answer = offer(train("a")).wanted(null)
        assertFalse("no trip yet", model.takesVia)
        model.choose(thun, role = VIA_ROLE)
        assertEquals(emptyList<Via>(), model.askedVias)
        model.origin = olten
        model.destination = bern
        fun planned(vararg vias: Pair<String, Int>) {
            model.settle()
            assertEquals(vias.toList(), plans.last().viaList.map { it.place.id to it.stayS })
            assertEquals(vias.toList(), model.askedVias.map { it.place.id to it.stayS })
        }
        model.search(false, role = VIA_ROLE)
        model.choose(thun, role = VIA_ROLE)
        planned(thun.id to 0)
        assertEquals("Olten" to "Bern", model.origin?.name to model.destination?.name)
        model.setVias(model.askedVias.staying(0, 1200))
        planned(thun.id to 1200)
        model.choose(biel, role = VIA_ROLE)
        planned(thun.id to 1200, biel.id to 0)
        model.setVias(model.askedVias.moved(1, 0))
        planned(biel.id to 0, thun.id to 1200)
        model.choose(cafe, role = VIA_ROLE)
        planned(biel.id to 0, thun.id to 1200, "" to 0)
        assertEquals(cafe.pos, plans.last().getVia(2).place.pos)
        assertEquals("the name stays here", "", plans.last().getVia(2).place.name)
        assertEquals("Café", model.askedVias[2].place.name)
        assertFalse(model.takesVia)
        val before = plans.size
        model.choose(biel, role = VIA_ROLE)
        assertEquals("three are the most", before to 3, plans.size to model.askedVias.size)
        model.swap()
        planned("" to 0, thun.id to 1200, biel.id to 0)
        assertEquals(bern.pos to olten.id, plans.last().from.pos to plans.last().to.id)
        for ((why, said) in
            listOf(
                "two via places in a row are within walking distance" to "Two via stops in a row",
                "a via station or place is an end of the journey" to "A via stop is too close",
            )) {
            refusal = why
            model.routeAgain()
            model.settle()
            assertTrue("${model.planError}", model.planError!!.startsWith(said))
            assertEquals("none is left out", 3, model.askedVias.size)
        }
        refusal = null
        model.setVias(model.askedVias.take(1))
        planned("" to 0)
        assertNull(model.planError)
        model.setVias(emptyList())
        planned()
        assertTrue(engine.remoteCalls.isEmpty())
    }

    @Test
    fun aSavedJourneyFinishingInTheBackgroundDoesNotCoverANewerSearch() {
        val model = planner()
        answer = offer(train("a")).wanted("a")
        model.openShared(buildShare(olten, bern, train("a")))
        assertTrue(model.loading)
        assertEquals(Panel.Results, model.panel)
        model.search(start = true)
        model.settle()
        assertEquals("a", model.active?.id)
        assertEquals(Panel.Search(true), model.panel)
        model.back()
        assertEquals(Panel.Results, model.panel)
    }

    @Test
    fun anAlternativeToASavedJourneyDoesNotRecenterANewerBoard() {
        val model = planner()
        answer = offer(train("other", dep + 600)).wanted(null)
        model.openShared(buildShare(olten, bern, train("gone")))
        assertTrue(model.loading)
        model.show(olten)
        val boardCamera = requireNotNull(model.camera)
        model.settle()
        assertEquals("other", model.active?.id)
        assertEquals(Panel.Board(olten), model.panel)
        assertEquals(boardCamera, model.camera)
    }

    @Test
    fun withoutAConnectionTheLinkIsTriedAgain() {
        answer = offer(train("a")).wanted("a")
        val model = planner()
        val link = key()
        online = false
        model.openLink(link)
        model.settle()
        assertNotNull(model.planError)
        assertEquals(Panel.Results, model.panel)
        online = true
        model.routeAgain()
        model.settle()
        assertNull(model.planError)
        assertEquals("a", model.active?.id)
        assertEquals(1, plans.size)
    }

    /** Android ended the app before the trains were there: the link still opens those, and no others. */
    @Test
    fun aLinkOutlivesTheApp() {
        answer = offer(train("other", dep - 600), train("a")).wanted("a")
        online = false
        val first = planner()
        first.openLink(key())
        first.settle()
        val places = first.snapshot()
        val second = planner()
        second.openShared(buildShare(olten, bern, train("a")))
        second.settle()
        val trains = second.snapshot()
        online = true
        for (state in listOf(places, trains)) {
            plans.clear()
            val model = planner()
            model.restoreTask(state)
            model.settle()
            assertEquals("a", model.active?.id)
            assertTrue(plans.single().choose.hasWanted())
        }
    }

    @Test
    fun aLinkThatCannotBeReadSaysSoAndPlansNothing() {
        val model = planner()
        val unknown = station(999, "Nowhere")
        val toNowhere = requireNotNull(sentTrip(buildShare(olten, unknown, train("a")), train("a")).link)
        for (bad in listOf("abc", key() + "!", "r=d1~2", requireNotNull(previewKey(toNowhere)))) {
            effects.clear()
            model.openLink(bad)
            model.settle()
            assertEquals(bad, listOf("This shared journey could not be read."), said)
            assertNull(model.panel)
        }
        assertEquals(0, plans.size)
    }

    @Test
    fun anOlderLinkIsASearchAtItsTime() {
        answer = offer(train("a")).wanted(null)
        val model = planner()
        val at = "d" + dep.toString(36)
        model.openLink("r=$at~1549ulj~Olten~~Bern~~${bern.id}~7.5218~47~8.2~47")
        model.settle()
        assertNotNull("the plan has come before it is ready", model.plan)
        val plan = plans.single()
        assertEquals(dep, plan.time)
        assertTrue(!plan.choose.hasWanted())
        assertEquals(listOf("This older link doesn’t say which trains. These leave around its time."), said)
        assertEquals("a", model.active?.id)
        model.routeAgain()
        model.settle()
        assertEquals("said once", 1, said.size)
    }

    @Test
    fun whereTheSenderWasIsNotWhereTheOneWhoOpensItIs() {
        val model = planner()
        val at = "d" + dep.toString(36)
        model.openLink("r=$at~1549ulj~Your location~~Bern~~${bern.id}~7.5218~47~8.2~47")
        model.settle()
        assertEquals("Dropped pin", model.plannedFrom?.name)
        assertEquals("nothing to choose from, and the page says so", emptyList<String>(), said)
    }

    @Test
    fun aPointWhereNothingIsKnownIsAPin() {
        answer = offer(train("a")).wanted("a")
        val pin = Place.newBuilder().setName("Up there").setPos(coord(47.01, 7.53)).build()
        val model = planner()
        val sent = requireNotNull(sentTrip(buildShare(pin, bern, train("a")), train("a")).link)
        model.openLink(requireNotNull(previewKey(sent)))
        model.settle()
        assertEquals(listOf("Plan", "Reverse", "Reverse"), asked.sorted())
        assertEquals("Dropped pin", model.plannedFrom?.name)
    }

    @Test
    fun sharingAsksNobody() {
        val model = planner()
        online = false
        model.plannedFrom = olten
        model.plannedTo = bern
        model.active = train("a")
        model.share()
        val sent = effects.filterIsInstance<Effect.Share>().single()
        assertEquals(link(), sent.url)
        assertEquals(emptyList<String>(), asked.toList())
    }
}
