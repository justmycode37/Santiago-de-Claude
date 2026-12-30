package app.omniroute.santiago.kante

import java.io.File
import org.junit.rules.ExternalResource

/**
 * The rules all apps share, answered in tests by the same Rust code through a pipe (engine/rust/crates/rules): a
 * computer has no engine's library. It is built when it is missing or old, which needs Rust (rustup.rs). As a rule of
 * the test, so that the next one is without them again.
 */
object SharedRules : ExternalResource() {
    private val pipe by lazy {
        val door =
            File(
                checkNotNull(System.getProperty("santiago.rulesDoor")) {
                    "Run the Android unit test task to build the shared Rust rules."
                },
            )
        val process = ProcessBuilder(door.path).redirectError(ProcessBuilder.Redirect.INHERIT).start()
        // (it also ends by itself when nobody can ask it any more)
        Runtime.getRuntime().addShutdownHook(Thread { process.destroy() })
        process.inputStream.bufferedReader() to process.outputStream.bufferedWriter()
    }

    /** From here on [Rules] has answers in this test. One process for all of them. */
    fun use(): SharedRules {
        Rules.forTests = ::answer
        return this
    }

    override fun after() {
        Rules.forTests = null
    }

    @Synchronized
    private fun answer(question: String): String {
        val (answers, questions) = pipe
        questions.write(question)
        questions.write("\n")
        questions.flush()
        return checkNotNull(answers.readLine()) { "The shared rules have ended" }
    }
}
