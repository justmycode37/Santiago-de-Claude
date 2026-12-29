package app.omniroute.santiago

import androidx.activity.ComponentActivity
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import org.junit.After
import org.junit.Before
import org.junit.Rule
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController

/** JUnit runs the subclass's setup and cleanup between these two activity lifecycle calls. */
@RunWith(RobolectricTestRunner::class)
abstract class ComposeActivityTest {
    @get:Rule val ui = createEmptyComposeRule()

    protected lateinit var host: ActivityController<ComponentActivity>
        private set

    protected val hasHost
        get() = ::host.isInitialized

    @Before
    fun createHost() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
    }

    @After
    fun destroyHost() {
        if (hasHost) host.pause().stop().destroy()
    }
}
