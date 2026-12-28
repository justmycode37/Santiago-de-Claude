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
        val rust =
            generateSequence(File(".").canonicalFile) { it.parentFile }
                .map { File(it, "engine/rust") }
                .first(File::isDirectory)
        val own =
            File(System.getProperty("user.home"), ".cargo/bin").listFiles()?.firstOrNull {
                it.nameWithoutExtension == "cargo"
            }
        val build = ProcessBuilder(own?.path ?: "cargo", "build", "-q", "-p", "kante-rules", "--example", "door")
        val built = build.directory(rust).redirectErrorStream(true).start()
        val said = built.inputStream.bufferedReader().readText()
        check(built.waitFor() == 0) { "The shared rules could not be built: $said" }
        val target = System.getenv("CARGO_TARGET_DIR")?.let(rust::resolve) ?: File(rust, "target")
        val door =
            File(target, "debug/examples").listFiles().orEmpty().first { it.name == "door" || it.name == "door.exe" }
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
