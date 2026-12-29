package app.omniroute.santiago.journeys

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.ui.SantiagoTheme
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Mode
import kante.v1.Quay
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Walk
import kante.v1.WalkKind
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w411dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class JourneyResultsLayoutTest {
    @get:org.junit.Rule val rules = app.omniroute.santiago.kante.SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()
    private lateinit var host: ActivityController<ComponentActivity>

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun awaitDictionary(language: String) {
        val engine = AppLocalization.engine(host.get())
        ui.waitUntil(5_000) {
            val snap = engine.state.value
            snap.language == language && !snap.loading
        }
        ui.waitForIdle()
    }

    private fun showResults(
        language: String,
        vararg journeys: Journey,
        fontScale: Float = 1f,
        layoutDirection: LayoutDirection? = null,
    ) {
        val plan = offer(*journeys)
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme(language = language, dark = true) {
                    val baseDensity = LocalDensity.current
                    val direction = layoutDirection ?: LocalLayoutDirection.current
                    CompositionLocalProvider(
                        LocalDensity provides Density(density = baseDensity.density, fontScale = fontScale),
                        LocalLayoutDirection provides direction,
                    ) {
                        JourneyResults(
                            plan = plan,
                            onSelect = {},
                            selected = journeys.first(),
                            modifier = Modifier.fillMaxSize(),
                        )
                    }
                }
            }
        }
        awaitDictionary(language)
    }

    private fun rootBounds(): Rect = ui.onRoot(useUnmergedTree = true).fetchSemanticsNode().boundsInRoot

    /** [start]: all of the text, or what stands before when the first train leaves ("… · Board 08:04"). */
    private fun assertTextVisibleWithoutOverflow(start: String): Pair<SemanticsNode, TextLayoutResult> {
        fun SemanticsNode.shown() = config.getOrNull(SemanticsProperties.Text)?.joinToString("") { it.text }.orEmpty()
        val matcher =
            ui.onNode(
                SemanticsMatcher("shows <$start>") { it.shown() == start || it.shown().startsWith("$start · ") },
                useUnmergedTree = true,
            )
        matcher.assertIsDisplayed()
        val node = matcher.fetchSemanticsNode()
        val text = node.shown()
        val layouts = mutableListOf<TextLayoutResult>()
        val ok = node.config.getOrNull(SemanticsActions.GetTextLayoutResult)?.action?.invoke(layouts) == true
        assertTrue("Expected TextLayoutResult for <$text>", ok && layouts.isNotEmpty())
        val layout = layouts.first()
        // GetTextLayoutResult builds a paragraph with the *available* width even for
        // wrap-content Text. Compare the actual lines to the visible node instead.
        assertFalse("Text <$text> must not overflow vertically", layout.didOverflowHeight)
        assertEquals(
            "All characters of <$text> should be laid out",
            text.length,
            layout.getLineEnd(layout.lineCount - 1, visibleEnd = true),
        )
        for (line in 0 until layout.lineCount) {
            assertFalse("Text <$text> line $line must not be ellipsized", layout.isLineEllipsized(line))
            val width = layout.getLineRight(line) - layout.getLineLeft(line)
            assertTrue(
                "Text <$text> line $line needs $width px in ${node.boundsInRoot}",
                width <= node.boundsInRoot.width + 1f,
            )
            assertTrue(
                "Text <$text> line $line must fit vertically in ${node.boundsInRoot}",
                layout.getLineBottom(line) <= node.boundsInRoot.height + 1f,
            )
        }
        val bounds = node.boundsInRoot
        val root = rootBounds()
        assertTrue("Text <$text> must have positive size ($bounds)", bounds.width > 0f && bounds.height > 0f)
        assertTrue(
            "Text <$text> bounds ($bounds) must stay inside root ($root)",
            bounds.left >= root.left - 1f && bounds.right <= root.right + 1f,
        )
        return node to layout
    }

    private fun assertBadgeVisible(contentDescription: String): SemanticsNode {
        val matcher = ui.onNodeWithContentDescription(contentDescription, useUnmergedTree = true)
        matcher.assertIsDisplayed()
        val node = matcher.fetchSemanticsNode()
        val bounds = node.boundsInRoot
        val root = rootBounds()
        assertTrue(
            "Badge <$contentDescription> must have positive size ($bounds)",
            bounds.width > 0f && bounds.height > 0f,
        )
        assertTrue(
            "Badge <$contentDescription> bounds ($bounds) must stay inside root ($root)",
            bounds.left >= root.left - 1f && bounds.right <= root.right + 1f,
        )
        return node
    }

    private fun assertNoOverlap(aLabel: String, a: Rect, bLabel: String, b: Rect) {
        val overlapsX = a.left < b.right - 0.5f && b.left < a.right - 0.5f
        val overlapsY = a.top < b.bottom - 0.5f && b.top < a.bottom - 0.5f
        assertFalse("$aLabel ($a) must not overlap $bLabel ($b)", overlapsX && overlapsY)
    }

    private fun assertSameRow(aLabel: String, a: Rect, bLabel: String, b: Rect) {
        assertTrue(
            "$aLabel ($a) and $bLabel ($b) should share the same horizontal row",
            a.top < b.bottom && b.top < a.bottom,
        )
    }

    private fun liveCall(
        stop: String,
        seq: Int,
        platform: String = "",
        plannedPlatform: String = "",
        dep: Int? = null,
        aimedDep: Int? = dep,
        arr: Int? = null,
        aimedArr: Int? = arr,
        live: Boolean = false,
    ): StopCall =
        StopCall.newBuilder()
            .setQuay(
                Quay.newBuilder()
                    .setStationName(stop)
                    .setStationId("st:${stop.lowercase()}")
                    .setId("ch:1:sloid:${stop.lowercase()}:$seq")
                    .setLabel(platform),
            )
            .setSeq(seq)
            .setLive(live)
            .apply {
                if (plannedPlatform.isNotEmpty()) setPlannedLabel(plannedPlatform)
                if (dep != null) setDep(dep)
                if (aimedDep != null) setAimedDep(aimedDep)
                if (arr != null) setArr(arr)
                if (aimedArr != null) setAimedArr(aimedArr)
            }
            .build()

    private fun liveWalk(dep: Int, durationS: Int, kind: WalkKind): Leg =
        Leg.newBuilder()
            .setWalk(
                Walk.newBuilder()
                    .setDep(dep)
                    .setArr(dep + durationS)
                    .setDurationS(durationS)
                    .setKind(kind)
                    .setDistanceM(durationS),
            )
            .build()

    private fun liveRide(
        id: String,
        category: String,
        name: String,
        from: String,
        to: String,
        dep: Int,
        arr: Int,
        platform: String,
        plannedPlatform: String = "",
        delayMin: Int = 0,
    ): Leg =
        Leg.newBuilder()
            .setRide(
                RideLeg.newBuilder()
                    .setTripId(id)
                    .setServiceDate("20261217")
                    .setLine(testLine(Mode.MODE_RAIL, category, name, "SBB"))
                    .setHeadsign(to)
                    .setFrom(
                        liveCall(
                            stop = from,
                            seq = 1,
                            platform = platform,
                            plannedPlatform = plannedPlatform,
                            dep = dep,
                            aimedDep = dep - delayMin * 60,
                            live = delayMin != 0,
                        ),
                    )
                    .setTo(liveCall(stop = to, seq = 2, arr = arr, aimedArr = arr)),
            )
            .build()

    private fun directJourney(
        id: String,
        now: Int,
        leaveInMin: Int,
        platform: String,
        delayMin: Int,
        walkFirst: Boolean = true,
    ): Journey {
        val start = now + leaveInMin * 60 + 30
        return if (walkFirst) {
            val access = liveWalk(start, 240, WalkKind.WALK_KIND_ACCESS)
            val ride =
                liveRide(
                    id = "$id-r1",
                    category = "IC",
                    name = "1",
                    from = "Bern",
                    to = "Zürich HB",
                    dep = start + 240,
                    arr = start + 3840,
                    platform = platform,
                    delayMin = delayMin,
                )
            trip(id, access, ride)
        } else {
            val ride =
                liveRide(
                    id = "$id-r1",
                    category = "IC",
                    name = "1",
                    from = "Bern",
                    to = "Zürich HB",
                    dep = start,
                    arr = start + 3600,
                    platform = platform,
                    delayMin = delayMin,
                )
            trip(id, ride)
        }
    }

    private fun singleTransferJourney(
        id: String,
        now: Int,
        leaveInMin: Int,
        platform: String,
        delayMin: Int,
        transferGapMin: Int = 10,
        plannedPlatform: String = "",
        walkFirst: Boolean = true,
    ): Journey {
        val start = now + leaveInMin * 60 + 30
        val ride1Dep = if (walkFirst) start + 240 else start
        val ride1Arr = ride1Dep + 1800
        val ride2Dep = ride1Arr + transferGapMin * 60
        val ride2Arr = ride2Dep + 2100
        val r1 =
            liveRide(
                id = "$id-r1",
                category = "IR",
                name = "16",
                from = "Bern",
                to = "Olten",
                dep = ride1Dep,
                arr = ride1Arr,
                platform = platform,
                plannedPlatform = plannedPlatform,
                delayMin = delayMin,
            )
        val xfer = liveWalk(ride1Arr, 120, WalkKind.WALK_KIND_TRANSFER)
        val r2 =
            liveRide(
                id = "$id-r2",
                category = "IR",
                name = "37",
                from = "Olten",
                to = "Zürich HB",
                dep = ride2Dep,
                arr = ride2Arr,
                platform = "7",
            )
        return if (walkFirst) {
            trip(id, liveWalk(start, 240, WalkKind.WALK_KIND_ACCESS), r1, xfer, r2)
        } else {
            trip(id, r1, xfer, r2)
        }
    }

    private fun tightTwoTransferJourney(
        id: String,
        now: Int,
        leaveInMin: Int,
        platform: String,
        delayMin: Int,
        walkFirst: Boolean = false,
    ): Journey {
        val start = now + leaveInMin * 60 + 30
        val r1Dep = if (walkFirst) start + 180 else start
        val r1Arr = r1Dep + 1200
        val r2Dep = r1Arr + 240 // 4 min gap, 3 min walk -> 1 min spare (Tight)
        val r2Arr = r2Dep + 900
        val r3Dep = r2Arr + 480 // 8 min gap
        val r3Arr = r3Dep + 1200
        val r1 = liveRide("$id-r1", "IR", "16", "Bern", "Olten", r1Dep, r1Arr, platform, delayMin = delayMin)
        val w1 = liveWalk(r1Arr, 180, WalkKind.WALK_KIND_TRANSFER)
        val r2 = liveRide("$id-r2", "S", "23", "Olten", "Aarau", r2Dep, r2Arr, "4")
        val w2 = liveWalk(r2Arr, 120, WalkKind.WALK_KIND_TRANSFER)
        val r3 = liveRide("$id-r3", "IC", "5", "Aarau", "Zürich HB", r3Dep, r3Arr, "2")
        return if (walkFirst) {
            trip(id, liveWalk(start, 180, WalkKind.WALK_KIND_ACCESS), r1, w1, r2, w2, r3)
        } else {
            trip(id, r1, w1, r2, w2, r3)
        }
    }

    @Test
    @Config(qualifiers = "w411dp-h892dp-mdpi")
    fun french411dpKeepsTheDepartureInOneRowAndWrapsTheTextBelowWithoutOverflow() {
        val now = EngineClock.nowS().toInt()
        val direct = directJourney("fr-direct", now, leaveInMin = 14, platform = "6", delayMin = 2)
        val transfer = singleTransferJourney("fr-xfer", now, leaveInMin = 19, platform = "12", delayMin = 4)

        showResults("fr", direct, transfer)

        // The departure and its delay are one row; what follows ("Direct · Départ à 08:04") wraps below them.
        val plat1 = assertBadgeVisible("Voie 6").boundsInRoot
        val (act1Node, _) = assertTextVisibleWithoutOverflow("Partir dans 14 min")
        val delay1 = assertBadgeVisible("2 minutes de retard").boundsInRoot
        val (directNode, _) = assertTextVisibleWithoutOverflow("Direct")
        assertSameRow("Voie 6", plat1, "Partir dans 14 min", act1Node.boundsInRoot)
        assertSameRow("Partir dans 14 min", act1Node.boundsInRoot, "2 minutes de retard", delay1)
        assertNoOverlap("Voie 6", plat1, "Partir dans 14 min", act1Node.boundsInRoot)
        assertNoOverlap("2 minutes de retard", delay1, "Direct", directNode.boundsInRoot)
        assertTrue(
            "Direct (${directNode.boundsInRoot}) should wrap below departure row (${act1Node.boundsInRoot})",
            directNode.boundsInRoot.top >= act1Node.boundsInRoot.bottom - 0.5f,
        )

        // Transfer row wraps cleanly so exact transfer minutes ("1 correspondance · 10 min") never clip.
        val plat2 = assertBadgeVisible("Voie 12").boundsInRoot
        val (act2Node, _) = assertTextVisibleWithoutOverflow("Partir dans 19 min")
        val delay2 = assertBadgeVisible("4 minutes de retard").boundsInRoot
        val (chg2Node, _) = assertTextVisibleWithoutOverflow("1 correspondance · 10 min")
        assertSameRow("Voie 12", plat2, "Partir dans 19 min", act2Node.boundsInRoot)
        assertNoOverlap("Voie 12", plat2, "Partir dans 19 min", act2Node.boundsInRoot)
        assertNoOverlap("Partir dans 19 min", act2Node.boundsInRoot, "4 minutes de retard", delay2)
        assertNoOverlap("Voie 12", plat2, "1 correspondance · 10 min", chg2Node.boundsInRoot)
        assertNoOverlap("Partir dans 19 min", act2Node.boundsInRoot, "1 correspondance · 10 min", chg2Node.boundsInRoot)
        assertNoOverlap("4 minutes de retard", delay2, "1 correspondance · 10 min", chg2Node.boundsInRoot)
        assertTrue(
            "Transfer summary (${chg2Node.boundsInRoot}) should wrap below departure row (${act2Node.boundsInRoot})",
            chg2Node.boundsInRoot.top >= act2Node.boundsInRoot.bottom - 0.5f,
        )
    }

    @Test
    @Config(qualifiers = "w360dp-h800dp-mdpi")
    fun french360dpMixedLabelsShowFullTransferTimesWithoutOverflow() {
        val now = EngineClock.nowS().toInt()
        val direct = directJourney("fr360-direct", now, leaveInMin = 14, platform = "6", delayMin = 4)
        val changedPlat =
            singleTransferJourney(
                id = "fr360-changed",
                now = now,
                leaveInMin = 19,
                platform = "43/44",
                plannedPlatform = "12",
                delayMin = 3,
                walkFirst = false,
            )
        val tight =
            tightTwoTransferJourney(
                id = "fr360-tight",
                now = now,
                leaveInMin = 8,
                platform = "12",
                delayMin = 2,
                walkFirst = true,
            )

        showResults("fr", direct, changedPlat, tight)

        assertBadgeVisible("Voie 6")
        assertTextVisibleWithoutOverflow("Partir dans 14 min")
        assertBadgeVisible("4 minutes de retard")
        assertTextVisibleWithoutOverflow("Direct")

        val plat2 = assertBadgeVisible("Voie 43/44, modifié (avant : 12)").boundsInRoot
        val (act2, _) = assertTextVisibleWithoutOverflow("Départ dans 19 min")
        val delay2 = assertBadgeVisible("3 minutes de retard").boundsInRoot
        val (chg2, _) = assertTextVisibleWithoutOverflow("1 correspondance · 10 min")
        assertNoOverlap("Voie 43/44", plat2, "Départ dans 19 min", act2.boundsInRoot)
        assertNoOverlap("Départ dans 19 min", act2.boundsInRoot, "1 correspondance · 10 min", chg2.boundsInRoot)
        assertNoOverlap("3 minutes de retard", delay2, "1 correspondance · 10 min", chg2.boundsInRoot)

        val plat3 = assertBadgeVisible("Voie 12").boundsInRoot
        val (act3, _) = assertTextVisibleWithoutOverflow("Partir dans 8 min")
        val delay3 = assertBadgeVisible("2 minutes de retard").boundsInRoot
        val (chg3, _) = assertTextVisibleWithoutOverflow("Correspondance courte · 2 correspondances · ≥ 4 min")
        assertNoOverlap("Voie 12", plat3, "Correspondance courte · 2 correspondances · ≥ 4 min", chg3.boundsInRoot)
        assertNoOverlap(
            "Partir dans 8 min",
            act3.boundsInRoot,
            "Correspondance courte · 2 correspondances · ≥ 4 min",
            chg3.boundsInRoot,
        )
        assertNoOverlap(
            "2 minutes de retard",
            delay3,
            "Correspondance courte · 2 correspondances · ≥ 4 min",
            chg3.boundsInRoot,
        )
    }

    @Test
    @Config(qualifiers = "w360dp-h800dp-mdpi")
    fun german360dpMixedLabelsKeepTransferTimesAndChangedPlatformVisible() {
        val now = EngineClock.nowS().toInt()
        val transfer =
            singleTransferJourney(
                id = "de-xfer",
                now = now,
                leaveInMin = 19,
                platform = "43/44",
                plannedPlatform = "12",
                delayMin = 3,
                walkFirst = true,
            )
        val tight =
            tightTwoTransferJourney(
                id = "de-tight",
                now = now,
                leaveInMin = 12,
                platform = "7",
                delayMin = 2,
                walkFirst = false,
            )

        showResults("de", transfer, tight)

        val plat1 = assertBadgeVisible("Gleis 43/44, geändert von 12").boundsInRoot
        val (act1, _) = assertTextVisibleWithoutOverflow("Losgehen in 19 min")
        val delay1 = assertBadgeVisible("3 Minuten Verspätung").boundsInRoot
        val (chg1, _) = assertTextVisibleWithoutOverflow("1 Umstieg · 10 min")
        assertNoOverlap("Gleis 43/44", plat1, "Losgehen in 19 min", act1.boundsInRoot)
        assertNoOverlap("Losgehen in 19 min", act1.boundsInRoot, "1 Umstieg · 10 min", chg1.boundsInRoot)
        assertNoOverlap("3 Minuten Verspätung", delay1, "1 Umstieg · 10 min", chg1.boundsInRoot)

        val plat2 = assertBadgeVisible("Gleis 7").boundsInRoot
        val (act2, _) = assertTextVisibleWithoutOverflow("Abfahrt in 12 min")
        val delay2 = assertBadgeVisible("2 Minuten Verspätung").boundsInRoot
        val (chg2, _) = assertTextVisibleWithoutOverflow("Knappes Umsteigen · 2 Umstiege · ≥ 4 min")
        assertNoOverlap("Gleis 7", plat2, "Knappes Umsteigen · 2 Umstiege · ≥ 4 min", chg2.boundsInRoot)
        assertNoOverlap(
            "Abfahrt in 12 min",
            act2.boundsInRoot,
            "Knappes Umsteigen · 2 Umstiege · ≥ 4 min",
            chg2.boundsInRoot,
        )
        assertNoOverlap("2 Minuten Verspätung", delay2, "Knappes Umsteigen · 2 Umstiege · ≥ 4 min", chg2.boundsInRoot)
    }

    @Test
    @Config(qualifiers = "w411dp-h892dp-mdpi")
    fun italian411dpLongTightTransferShowsFullTransferTimeWithoutOverflow() {
        val now = EngineClock.nowS().toInt()
        val transfer =
            singleTransferJourney(
                id = "it-xfer",
                now = now,
                leaveInMin = 14,
                platform = "6",
                delayMin = 4,
                walkFirst = true,
            )
        val tight =
            tightTwoTransferJourney(
                id = "it-tight",
                now = now,
                leaveInMin = 19,
                platform = "12",
                delayMin = 2,
                walkFirst = false,
            )

        showResults("it", transfer, tight)

        assertBadgeVisible("Binario 6")
        assertTextVisibleWithoutOverflow("Partire tra 14 min")
        assertBadgeVisible("4 minuti di ritardo")
        assertTextVisibleWithoutOverflow("1 cambio · 10 min")

        val plat2 = assertBadgeVisible("Binario 12").boundsInRoot
        val (act2, _) = assertTextVisibleWithoutOverflow("Partenza tra 19 min")
        val delay2 = assertBadgeVisible("2 minuti di ritardo").boundsInRoot
        val (chg2, _) = assertTextVisibleWithoutOverflow("Coincidenza stretta · 2 cambi · ≥ 4 min")
        assertNoOverlap("Binario 12", plat2, "Partenza tra 19 min", act2.boundsInRoot)
        assertNoOverlap(
            "Partenza tra 19 min",
            act2.boundsInRoot,
            "Coincidenza stretta · 2 cambi · ≥ 4 min",
            chg2.boundsInRoot,
        )
        assertNoOverlap("2 minuti di ritardo", delay2, "Coincidenza stretta · 2 cambi · ≥ 4 min", chg2.boundsInRoot)
    }

    @Test
    @Config(qualifiers = "w360dp-h800dp-mdpi")
    fun largeText360dpFrenchWrapsGracefullyWithoutOverflow() {
        val now = EngineClock.nowS().toInt()
        val frTransfer = singleTransferJourney("fr-lg", now, leaveInMin = 19, platform = "12", delayMin = 4)
        val frTight = tightTwoTransferJourney("fr-lg-tight", now, leaveInMin = 9, platform = "7", delayMin = 2)

        showResults("fr", frTransfer, frTight, fontScale = 1.6f)

        val frPlat = assertBadgeVisible("Voie 12").boundsInRoot
        val (frAct, _) = assertTextVisibleWithoutOverflow("Partir dans 19 min")
        val frDelay = assertBadgeVisible("4 minutes de retard").boundsInRoot
        val (frChg, _) = assertTextVisibleWithoutOverflow("1 correspondance · 10 min")
        assertNoOverlap("Voie 12", frPlat, "Partir dans 19 min", frAct.boundsInRoot)
        assertNoOverlap("Partir dans 19 min", frAct.boundsInRoot, "4 minutes de retard", frDelay)
        assertNoOverlap("Partir dans 19 min", frAct.boundsInRoot, "1 correspondance · 10 min", frChg.boundsInRoot)
        assertNoOverlap("4 minutes de retard", frDelay, "1 correspondance · 10 min", frChg.boundsInRoot)

        assertBadgeVisible("Voie 7")
        assertTextVisibleWithoutOverflow("Départ dans 9 min")
        assertBadgeVisible("2 minutes de retard")
        assertTextVisibleWithoutOverflow("Correspondance courte · 2 correspondances · ≥ 4 min")
    }

    @Test
    @Config(qualifiers = "w360dp-h800dp-mdpi")
    fun largeText360dpItalianTightTransferWrapsWithoutOverflow() {
        val now = EngineClock.nowS().toInt()
        val itTight = tightTwoTransferJourney("it-lg-tight", now, leaveInMin = 19, platform = "12", delayMin = 2)

        showResults("it", itTight, fontScale = 1.5f)

        val itPlat = assertBadgeVisible("Binario 12").boundsInRoot
        val (itAct, _) = assertTextVisibleWithoutOverflow("Partenza tra 19 min")
        val itDelay = assertBadgeVisible("2 minuti di ritardo").boundsInRoot
        val (itChg, _) = assertTextVisibleWithoutOverflow("Coincidenza stretta · 2 cambi · ≥ 4 min")
        assertNoOverlap("Binario 12", itPlat, "Partenza tra 19 min", itAct.boundsInRoot)
        assertNoOverlap("Partenza tra 19 min", itAct.boundsInRoot, "2 minuti di ritardo", itDelay)
        assertNoOverlap(
            "Partenza tra 19 min",
            itAct.boundsInRoot,
            "Coincidenza stretta · 2 cambi · ≥ 4 min",
            itChg.boundsInRoot,
        )
        assertNoOverlap("2 minuti di ritardo", itDelay, "Coincidenza stretta · 2 cambi · ≥ 4 min", itChg.boundsInRoot)
    }

    @Test
    @Config(qualifiers = "w411dp-h892dp-mdpi")
    fun largeText411dpGermanKeepsAllTransferMetadataVisible() {
        val now = EngineClock.nowS().toInt()
        val deTransfer = singleTransferJourney("de-lg-411", now, leaveInMin = 19, platform = "12", delayMin = 3)
        val deTight = tightTwoTransferJourney("de-lg-411-tight", now, leaveInMin = 11, platform = "7", delayMin = 4)

        showResults("de", deTransfer, deTight, fontScale = 1.6f)

        val dePlat = assertBadgeVisible("Gleis 12").boundsInRoot
        val (deAct, _) = assertTextVisibleWithoutOverflow("Losgehen in 19 min")
        val deDelay = assertBadgeVisible("3 Minuten Verspätung").boundsInRoot
        val (deChg, _) = assertTextVisibleWithoutOverflow("1 Umstieg · 10 min")
        assertNoOverlap("Gleis 12", dePlat, "Losgehen in 19 min", deAct.boundsInRoot)
        assertNoOverlap("Losgehen in 19 min", deAct.boundsInRoot, "3 Minuten Verspätung", deDelay)
        assertNoOverlap("Losgehen in 19 min", deAct.boundsInRoot, "1 Umstieg · 10 min", deChg.boundsInRoot)

        assertBadgeVisible("Gleis 7")
        assertTextVisibleWithoutOverflow("Abfahrt in 11 min")
        assertBadgeVisible("4 Minuten Verspätung")
        assertTextVisibleWithoutOverflow("Knappes Umsteigen · 2 Umstiege · ≥ 4 min")
    }

    @Test
    @Config(qualifiers = "w360dp-h800dp-mdpi")
    fun rtl360dpLargeTextPreservesFullTransferTimeAndHierarchy() {
        val now = EngineClock.nowS().toInt()
        val rtlTransfer = singleTransferJourney("fr-rtl", now, leaveInMin = 19, platform = "12", delayMin = 4)

        showResults("fr", rtlTransfer, fontScale = 1.2f, layoutDirection = LayoutDirection.Rtl)

        val rtlPlat = assertBadgeVisible("Voie 12").boundsInRoot
        val (rtlAct, _) = assertTextVisibleWithoutOverflow("Partir dans 19 min")
        val rtlDelay = assertBadgeVisible("4 minutes de retard").boundsInRoot
        val (rtlChg, _) = assertTextVisibleWithoutOverflow("1 correspondance · 10 min")
        assertTrue(
            "In RTL, platform ($rtlPlat) should start on the right side of the row",
            rtlPlat.right > rootBounds().width / 2f,
        )
        assertNoOverlap("Voie 12", rtlPlat, "Partir dans 19 min", rtlAct.boundsInRoot)
        assertNoOverlap("Partir dans 19 min", rtlAct.boundsInRoot, "4 minutes de retard", rtlDelay)
        assertNoOverlap("Partir dans 19 min", rtlAct.boundsInRoot, "1 correspondance · 10 min", rtlChg.boundsInRoot)
    }
}
