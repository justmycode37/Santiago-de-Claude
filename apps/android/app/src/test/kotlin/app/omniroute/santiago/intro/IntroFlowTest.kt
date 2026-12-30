package app.omniroute.santiago.intro

import app.omniroute.santiago.storage.Preferences
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class IntroFlowTest {
    @get:org.junit.Rule val applicationRules = app.omniroute.santiago.kante.SharedRules.use()

    @Test
    fun welcomeLeadsToTheDemoOrStraightToTheQuestions() {
        assertEquals(IntroStep.Show(IntroPage.Demo), IntroFlow.forward(IntroPage.Welcome))
        assertEquals(IntroStep.Show(IntroPage.Speed), IntroFlow.toQuestions())
    }

    @Test
    fun theDemoLeadsOnByItsButtonAndByTheBackGesture() {
        assertEquals(IntroStep.Show(IntroPage.Speed), IntroFlow.forward(IntroPage.Demo))
        assertEquals(IntroStep.Show(IntroPage.Speed), IntroFlow.back(IntroPage.Demo))
    }

    @Test
    fun theQuestionsGoForwardToTheMapAndBackOnePage() {
        assertEquals(IntroStep.Show(IntroPage.Access), IntroFlow.forward(IntroPage.Speed))
        assertEquals(IntroStep.Finish, IntroFlow.forward(IntroPage.Access))
        assertEquals(IntroStep.Show(IntroPage.Speed), IntroFlow.back(IntroPage.Access))
        // the demo is not shown again on the way back
        assertEquals(IntroStep.Show(IntroPage.Welcome), IntroFlow.back(IntroPage.Speed))
    }

    @Test
    fun backOnTheWelcomePageIsTheAppsOwn() {
        assertEquals(IntroStep.Leave, IntroFlow.back(IntroPage.Welcome))
    }

    @Test
    fun onlyTheQuestionsAreNumbered() {
        assertEquals(1, IntroFlow.questionNumber(IntroPage.Speed))
        assertEquals(2, IntroFlow.questionNumber(IntroPage.Access))
        assertNull(IntroFlow.questionNumber(IntroPage.Welcome))
        assertNull(IntroFlow.questionNumber(IntroPage.Demo))
    }

    @Test
    fun theFiveSpeedsAreThoseOfSettings() {
        assertEquals(listOf(3.0, 4.0, 4.7, 5.5, 6.5), IntroChoices.speeds.map { it.kmh })
        assertEquals(listOf("Slow", "Relaxed", "Normal", "Brisk", "Fast"), IntroChoices.speeds.map { it.label })
        assertTrue(IntroChoices.speeds.all { it.note.isNotEmpty() })
        assertEquals("Normal", IntroChoices.speeds[IntroChoices.nearestSpeed(Preferences().walkKmh)].label)
    }

    @Test
    fun aSpeedBetweenTwoTicksTheNearer() {
        assertEquals(0, IntroChoices.nearestSpeed(2.0))
        assertEquals(3, IntroChoices.nearestSpeed(5.4))
        assertEquals(4, IntroChoices.nearestSpeed(9.0))
    }

    @Test
    fun choosingASpeedSetsItAndKeepsTheRest() {
        val before = Preferences(autoSpeed = true, stepFree = true)
        val after = IntroChoices.chooseSpeed(before, 3)
        assertEquals(5.5, after.walkKmh, 0.0)
        assertEquals(before.copy(walkKmh = 5.5), after)
        assertEquals(6.5, IntroChoices.chooseSpeed(before, 99).walkKmh, 0.0)
    }

    @Test
    fun speedsReadAsInSettings() {
        assertEquals("3 km/h", IntroChoices.formatKmh(3.0))
        assertEquals("4.7 km/h", IntroChoices.formatKmh(4.7))
    }

    @Test
    fun aWheelchairIncludesTheMilderNeeds() {
        val p = Need.Wheelchair.toggled(Preferences())
        assertTrue(p.wheelchair)
        assertFalse(p.stepFree)
        for (need in listOf(Need.StepFree, Need.FewerStairs, Need.NoEscalators)) {
            assertTrue(need.name, need.impliedIn(p))
            assertTrue(need.name, need.shownOn(p))
            // switching an included need does nothing
            assertEquals(need.name, p, need.toggled(p))
        }
        assertFalse(Need.LowVision.impliedIn(p))
    }

    @Test
    fun stepFreeIncludesStairsAndEscalatorsButNotAWheelchair() {
        val p = Need.StepFree.toggled(Preferences())
        assertTrue(p.stepFree)
        assertTrue(Need.FewerStairs.impliedIn(p))
        assertTrue(Need.NoEscalators.impliedIn(p))
        assertFalse(Need.Wheelchair.shownOn(p))
        assertFalse(Need.StepFree.impliedIn(p))
        assertEquals(Preferences(), Need.StepFree.toggled(p))
    }

    @Test
    fun eachNeedSetsItsOwnSwitch() {
        for (need in Need.entries) {
            val on = need.set(Preferences(), true)
            assertTrue(need.name, need.isOn(on))
            assertFalse(need.name, need.isOn(need.set(on, false)))
            assertEquals(need.name, 1, Need.entries.count { it.isOn(on) })
        }
    }

    @Test
    fun theIntroductionKeepsNothingOfItsOwnButWhereItIs() {
        val s = IntroSession()
        s.page = IntroPage.Access
        s.demoMs = 1234.0
        s.still = 3
        s.demoArrived = true
        val run = s.run
        s.reset()
        assertEquals(IntroPage.Welcome, s.page)
        assertEquals(0.0, s.demoMs, 0.0)
        assertEquals(1, s.still)
        assertFalse(s.demoArrived)
        assertFalse(s.demoShown)
        assertEquals(run + 1, s.run)
    }

    @Test
    fun shortWideScreensPutTheAnswersSideBySide() {
        assertEquals(IntroShape(short = true, sideways = true), introShape(800f.dp, 380f.dp))
        assertEquals(IntroShape(short = true, sideways = false), introShape(360f.dp, 480f.dp))
        assertEquals(IntroShape(short = false, sideways = false), introShape(411f.dp, 860f.dp))
    }

    @Test
    fun transitionDirectionDistinguishesForwardAndBackMoves() {
        assertTrue(IntroFlow.transitionDirection(IntroPage.Welcome, IntroPage.Demo) > 0)
        assertTrue(IntroFlow.transitionDirection(IntroPage.Welcome, IntroPage.Speed) > 0)
        assertTrue(IntroFlow.transitionDirection(IntroPage.Demo, IntroPage.Speed) > 0)
        assertTrue(IntroFlow.transitionDirection(IntroPage.Speed, IntroPage.Access) > 0)
        assertTrue(IntroFlow.transitionDirection(IntroPage.Access, IntroPage.Speed) < 0)
        assertTrue(IntroFlow.transitionDirection(IntroPage.Speed, IntroPage.Welcome) < 0)
        assertEquals(0, IntroFlow.transitionDirection(IntroPage.Speed, IntroPage.Speed))
    }

    @Test
    fun webSvgPathsAndNeedIconsAllParseAndMapToSantiagoTokens() {
        val validTokens = setOf("navy", "sun", "tang", "rose")
        for (need in Need.entries) {
            assertTrue(need.name, need.colorToken in validTokens)
            assertFalse(
                need.name,
                androidx.compose.ui.graphics.vector.PathParser().parsePathString(need.iconPath).toNodes().isEmpty(),
            )
        }
        for (svgPath in IntroVectorPaths.allPaths) {
            assertFalse(
                svgPath,
                androidx.compose.ui.graphics.vector.PathParser().parsePathString(svgPath).toNodes().isEmpty(),
            )
        }
        assertEquals(
            androidx.compose.ui.graphics.Color(0xFF636366),
            app.omniroute.santiago.ui.LightSantiagoColors.obDim(),
        )
        assertEquals(
            androidx.compose.ui.graphics.Color(0xFFAEAEB2),
            app.omniroute.santiago.ui.DarkSantiagoColors.obDim(),
        )
    }

    @Test
    fun responsiveLayoutsFollowWebBreakpointsAndLargeType() {
        val tallPhone = introLayout(412f.dp, 892f.dp, fontScale = 1f)
        assertFalse(tallPhone.compactHeight)
        assertFalse(tallPhone.tablet)
        assertFalse(tallPhone.largeType)
        assertEquals(28f.dp, tallPhone.topPadding)
        assertEquals(22f.dp, tallPhone.leadBottom)

        val compactPhone = introLayout(360f.dp, 740f.dp, fontScale = 1f)
        assertTrue(compactPhone.compactHeight)
        assertEquals(16f.dp, compactPhone.topPadding)
        assertEquals(18f.dp, compactPhone.leadBottom)

        val sidewaysPhone = introLayout(800f.dp, 380f.dp, fontScale = 1f)
        assertTrue(sidewaysPhone.shape.sideways)
        assertFalse(sidewaysPhone.tablet)
        assertEquals(14f.dp, sidewaysPhone.topPadding)
        assertEquals(10f.dp, sidewaysPhone.leadBottom)
        assertEquals(114f, sidewaysPhone.artMaxHeight.value, 0.001f)

        val tablet = introLayout(800f.dp, 1280f.dp, fontScale = 1f)
        assertTrue(tablet.tablet)
        assertFalse(tablet.shape.sideways)

        val bigText = introLayout(412f.dp, 892f.dp, fontScale = 1.6f)
        assertTrue(bigText.largeType)
        val narrow = introLayout(320f.dp, 700f.dp, fontScale = 1f)
        assertTrue(narrow.largeType)
        assertEquals(12f.dp, narrow.horizontalPadding)
    }

    @Test
    fun sessionScrubbingAndActJumpingWorkInNormalAndReducedMotion() {
        val s = IntroSession()
        s.jumpToAct(2, reduced = false)
        assertTrue(s.demoShown)
        assertFalse(s.demoArrived)
        assertEquals(DemoScript.act2At, s.demoMs, 1e-6)
        assertEquals(2, s.still)

        s.scrubTo(1.0, reduced = false)
        assertTrue(s.demoArrived)
        assertEquals(DemoScript.endAt, s.demoMs, 1e-6)

        // Scrubbing back from arrived re-enables playback in the chosen act
        s.scrubTo(0.5, reduced = false)
        assertFalse(s.demoArrived)
        assertEquals(2, DemoScript.actAt(s.demoMs))

        // Reduced motion snaps to the chosen act's still picture
        s.jumpToAct(3, reduced = true)
        assertEquals(3, s.still)
        assertTrue(s.demoArrived)
        s.jumpToAct(1, reduced = true)
        assertEquals(1, s.still)
        assertFalse(s.demoArrived)
    }

    private val Float.dp
        get() = androidx.compose.ui.unit.Dp(this)
}
