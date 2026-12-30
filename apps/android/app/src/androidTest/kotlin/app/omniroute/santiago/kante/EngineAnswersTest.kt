package app.omniroute.santiago.kante

import android.app.Activity
import android.content.Intent
import android.util.Base64
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.zip.GZIPOutputStream
import kotlin.concurrent.thread
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertNotNull
import org.junit.Assume.assumeNotNull
import org.junit.Test

/** On-device response, latency and memory measurements for tools/engine-answers.mjs. */
class EngineAnswersTest {
    private val run = InstrumentationRegistry.getInstrumentation()

    private fun text(data: ByteArray) = Base64.encodeToString(data, Base64.NO_WRAP)

    private fun text(buffer: java.nio.ByteBuffer): String {
        val view = buffer.duplicate()
        return text(ByteArray(view.remaining()).also(view::get))
    }

    /** Memory of this process alone (kB): without what is only mapped from files. */
    private fun ownKb() = status("RssAnon").filter(Char::isDigit).toInt()

    private fun status(what: String) = File("/proc/self/status").readLines().first { it.startsWith(what) }

    @Test
    fun localEngineAnswers() = runBlocking {
        val url = InstrumentationRegistry.getArguments().getString("engine")
        assumeNotNull(url)
        val app = run.targetContext
        // (in front, as when somebody asks: else the phone gives it only its slow cores)
        val window =
            run.startActivitySync(
                Intent(app, Activity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
        val questions = File(app.filesDir, "engine-questions").readLines().filter(String::isNotBlank)
        val atStart = ownKb()
        val most = AtomicInteger()
        val isOver = AtomicBoolean()
        val watch =
            thread(isDaemon = true) {
                while (!isOver.get()) {
                    ownKb().let { now -> most.accumulateAndGet(now, ::maxOf) }
                    Thread.sleep(10)
                }
            }
        val engine = OwnEngine.local(app, url!!)
        assertNotNull(engine)
        engine!!.isInFront(true)
        withTimeout(60_000) { while (!engine.isReady) delay(20) }
        val out = File(app.filesDir, "engine-answers.gz")
        GZIPOutputStream(out.outputStream()).bufferedWriter().use { to ->
            to.write("start $atStart open ${ownKb()}\n")
            to.write("cores ${status("Cpus_allowed_list").substringAfter(':').trim()}: of these\n")
            for (line in questions) {
                val (method, hex) = line.split(' ')
                val request = hex.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
                val base = ownKb()
                most.set(0)
                val start = System.nanoTime()
                val here = engine.ask(method, request, alone = true)
                val tookMs = (System.nanoTime() - start) / 1_000_000
                val peak = maxOf(most.get(), ownKb())
                val said =
                    when (here) {
                        is LocalEngine.Answer.Done -> here.use { text(it.buffer) }
                        is LocalEngine.Answer.Refused -> "!${here.code}"
                        LocalEngine.Answer.None -> "none"
                        LocalEngine.Answer.Later -> "not_ready"
                        LocalEngine.Answer.PathsLater -> "paths_later"
                        LocalEngine.Answer.PathsHeld -> "paths_held"
                    }
                to.write("result $method $said $tookMs $base $peak\n")
            }
            engine.memoryIsShort()
            delay(500)
            to.write("given back ${ownKb()}\n")
            // Nobody asks for a minute: it sleeps, and the next question wakes it.
            withTimeout(90_000) { while (engine.state.value != LocalEngine.State.Asleep) delay(100) }
            delay(500)
            to.write("asleep ${ownKb()}\n")
            val (method, hex) = questions.first().split(' ')
            val woken = System.nanoTime()
            engine.ask(method, hex.chunked(2).map { it.toInt(16).toByte() }.toByteArray(), alone = true).close()
            to.write("awake again after ${(System.nanoTime() - woken) / 1_000_000}ms ${ownKb()}\n")
            engine.isInFront(false)
            delay(500)
            to.write("closed ${ownKb()}\n")
        }
        isOver.set(true)
        watch.join()
        window.finish()
    }
}
