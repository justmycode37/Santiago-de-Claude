package app.omniroute.santiago.kante

import android.app.Activity
import android.content.Intent
import android.util.Base64
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.zip.GZIPOutputStream
import kotlin.concurrent.thread
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.runInterruptible
import kotlinx.coroutines.withTimeout
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.junit.Assert.assertNotNull
import org.junit.Assume.assumeNotNull
import org.junit.Test

/**
 * The same questions to the engine on the phone and to the server, with the time and the memory they take. Only with
 * tools/engine-answers.mjs, which makes the questions and compares the answers; else it does nothing.
 */
class EngineAnswersTest {
    private val run = InstrumentationRegistry.getInstrumentation()
    private val http = OkHttpClient.Builder().callTimeout(60, TimeUnit.SECONDS).build()

    /** The message of the answer; "!code" for a refusal. */
    private fun server(url: String, method: String, request: ByteArray): String {
        val body = byteArrayOf(0) + java.nio.ByteBuffer.allocate(4).putInt(request.size).array() + request
        val call =
            Request.Builder()
                .url("$url/kante.v1.Engine/$method")
                .header("Content-Type", GRPC_WEB)
                .header("X-Grpc-Web", "1")
                .post(body.toRequestBody())
                .build()
        http.newCall(call).execute().use { reply ->
            reply
                .header("grpc-status")
                ?.takeIf { it != "0" }
                ?.let {
                    return "!$it"
                }
            val said = reply.body!!.bytes()
            val size = java.nio.ByteBuffer.wrap(said, 1, 4).int
            if (said[0].toInt() != 0) return "!" + Regex("grpc-status: ?(\\d+)").find(String(said))!!.groupValues[1]
            return text(said.copyOfRange(5, 5 + size))
        }
    }

    private fun text(data: ByteArray) = Base64.encodeToString(data, Base64.NO_WRAP)

    private fun text(buffer: java.nio.ByteBuffer): String {
        val view = buffer.duplicate()
        return text(ByteArray(view.remaining()).also(view::get))
    }

    private fun live(url: String) =
        http.newCall(Request.Builder().url("$url/live/now").head().build()).execute().use { it.header("ETag") }

    /** Memory of this process alone (kB): without what is only mapped from files. */
    private fun ownKb() = status("RssAnon").filter(Char::isDigit).toInt()

    private fun status(what: String) = File("/proc/self/status").readLines().first { it.startsWith(what) }

    @Test
    fun asTheServerSays() = runBlocking {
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
                // (what is asked while the live data changes says nothing: the caller sees that the server's two
                // differ)
                val before = live(url)
                val one = server(url, method, request)
                val base = ownKb()
                most.set(0)
                val start = System.nanoTime()
                val here = engine.ask(method, request, alone = false)
                val tookMs = (System.nanoTime() - start) / 1_000_000
                val peak = maxOf(most.get(), ownKb())
                val again = System.nanoTime()
                val two = server(url, method, request)
                val serverMs = (System.nanoTime() - again) / 1_000_000
                val isSteady = before == live(url)
                val said =
                    when (here) {
                        is LocalEngine.Answer.Done -> here.use { text(it.buffer) }
                        is LocalEngine.Answer.Refused -> "!${here.code}"
                        LocalEngine.Answer.None -> "none"
                        LocalEngine.Answer.NotReady -> "not_ready"
                        LocalEngine.Answer.Servers -> "servers"
                    }
                to.write("$method $hex $one $said $two $tookMs $serverMs $base $peak $isSteady\n")
            }
            // As in the app: with the server, and then without the server.
            val trips = questions.map { it.split(' ') }.filter { it[0] == "Plan" }.take(30)
            for (what in listOf("both", "alone")) {
                val sides = EngineSides(engine, log = { to.write("$what $it\n") })
                for ((method, hex) in trips) {
                    val request = hex.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
                    try {
                        sides.answer(method, request, read = { text(it) }) {
                            if (what == "alone") throw KanteException(14, "away")
                            runInterruptible(Dispatchers.IO) { server(url, method, request) }
                        }
                    } catch (why: KanteException) {
                        if (!why.refused) throw why // (that there is no such trip is an answer too)
                    }
                }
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
            engine.ask(method, hex.chunked(2).map { it.toInt(16).toByte() }.toByteArray(), alone = false).close()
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
