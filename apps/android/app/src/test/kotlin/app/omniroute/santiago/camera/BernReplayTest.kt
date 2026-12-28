package app.omniroute.santiago.camera

import app.omniroute.santiago.kante.SharedRules
import java.io.File
import kante.v1.DueResponse
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Replays the checked-in, labelled vehicle passes directly through native association and voting. These are recorded
 * OCR results, so this exercises decisions, not camera or model performance.
 */
class BernReplayTest {
    init {
        SharedRules.use()
    }

    private val root =
        generateSequence(File(".").canonicalFile) { it.parentFile }
            .map { File(it, "tools/display-bench") }
            .first { it.isDirectory }

    @Test fun developmentPasses() = replay("data", minimumFound = 70, minimumNegatives = 340)

    @Test fun heldOutPasses() = replay("data-holdout", minimumFound = 29, minimumNegatives = 110)

    private fun replay(set: String, minimumFound: Int, minimumNegatives: Int) {
        fun records(name: String, key: String): List<JSONObject> =
            JSONObject(File(root, "$set/bern-$name.json").readText()).getJSONArray(key).objects()
        val names = records("board", "candidates").map { it.name() }
        val labels = records("video-labels", "labels")
        val events = records("video-events", "events").associateBy { it.getInt("id") }
        val frames = records("video-ocr", "frames").associateBy { it.getString("image") }
        var found = 0
        var negatives = 0
        for (label in labels) {
            val id = label.getInt("event")
            val images = events.getValue(id).getJSONArray("frames")
            val actual = label.name()
            // Same-line, same-destination and unrelated alternatives as in tools/test_arcore.mts.
            val others = names.filterNot { it.looksLike(actual) }
            val sameLine = others.filter { it.line == actual.line }.take(1)
            val sameName = others.filter { Display(actual.line, it.destination).looksLike(actual) }.take(1)
            val rest = others - sameLine.toSet() - sameName.toSet()
            val alternatives = sameLine + sameName + listOf(rest[id % rest.size], rest[(id + 7) % rest.size])
            val expected = if (actual.line == "-") alternatives else listOf(actual) + alternatives
            for (target in expected) {
                val positive = target == actual
                if (!positive) negatives++
                val board = board(names, target)
                val tracker = VehicleTracker()
                val sight = Sight()
                var accepted = false
                for (index in 0 until images.length()) {
                    val frame = frames[images.getString(index)] ?: continue
                    val vehicles = frame.getJSONArray("vehicles").objects()
                    val tall = vehicles.maxByOrNull { it.box().height } ?: continue
                    val box = tall.box()
                    val text =
                        tall.getJSONArray("texts").objects().map {
                            Reading(it.getString("text"), it.getDouble("score").toFloat(), it.box())
                        }
                    val at = index * 500L
                    val othersInView = (vehicles - tall).map { it.box() }
                    tracker.detect(at, null, listOf(Detection(box, tall.getDouble("score").toFloat())), board)
                    tracker.read(ViewBox.Full, sight.onlyOn(box, othersInView, text))
                    val decision = tracker.labels(at).singleOrNull()?.verdict ?: continue
                    val detail = "$set pass $id at $at ms, " + actual.title + ", looking for " + target.title
                    if (positive) assertTrue(detail, decision == Verdict.DISPLAY || decision == Verdict.YOURS)
                    else assertFalse(detail, decision == Verdict.YOURS)
                    // The event's label names the *first* pass. A second vehicle can enter
                    // before the event ends (holdout 101, frame 26). Stop at first acceptance
                    // as in tools/test_arcore.mts, and test later identity changes separately.
                    if (decision == Verdict.YOURS) {
                        accepted = true
                        break
                    }
                }
                tracker.close()
                sight.close()
                if (positive && accepted) found++
            }
        }
        assertTrue("$set accepted $found", found >= minimumFound)
        assertTrue("$set compared $negatives alternatives", negatives >= minimumNegatives)
    }

    /** The text on this vehicle and on none of the others in the picture, of which the tracker is not told here. */
    private fun Sight.onlyOn(box: ViewBox, others: List<ViewBox>, text: List<Reading>): List<Reading> {
        val question = JSONObject().put("texts", text.json()).put("vehicle", box.json()).put("score", 1.0)
        val seen = ask("display", question.put("others", JSONArray(others.map { it.json() })))!!
        return seen.getJSONArray("texts").each { i ->
            val item = getJSONArray(i)
            val at = JSONArray(List(4) { side -> item.getDouble(side + 2) })
            Reading(item.getString(0), item.getDouble(1).toFloat(), at.box())
        }
    }

    private fun board(names: List<Display>, target: Display): DepartureBoard {
        val own = published(target.line, target.destination, "planned")
        val runs = DueResponse.newBuilder().setComplete(true).addDue(own)
        names
            .filterNot { it == target }
            .forEachIndexed { i, name ->
                runs.addDue(published(name.line, name.destination, i.toString()))
            }
        return DepartureBoard(runs.build(), 0, planned(own))
    }

    private fun JSONArray.objects() = List(length()) { getJSONObject(it) }

    private fun JSONObject.name() = Display(getString("line"), getString("destination"))

    private fun JSONObject.box(): ViewBox {
        val b = getJSONArray("box")
        val left = b.getDouble(0).toFloat()
        val top = b.getDouble(1).toFloat()
        return ViewBox(left, top, left + b.getDouble(2).toFloat(), top + b.getDouble(3).toFloat())
    }
}
