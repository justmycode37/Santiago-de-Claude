package app.omniroute.santiago;

import static org.junit.Assert.*;
import static org.junit.Assume.assumeNotNull;

import android.content.Context;
import android.content.SharedPreferences;

import org.junit.Before;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.RuntimeEnvironment;
import org.robolectric.annotation.Config;

import java.io.File;
import java.io.IOException;
import java.nio.file.Files;
import java.util.ArrayList;

@RunWith(RobolectricTestRunner.class)
@Config(sdk = 35)
public class WebUpdatesTest {
    private Context context;
    private SharedPreferences state;

    @Before
    public void setUp() {
        context = RuntimeEnvironment.getApplication();
        state =
                context.getSharedPreferences(
                        "web-updates-" + BuildConfig.VERSION_CODE, Context.MODE_PRIVATE);
    }

    private void stage(long version) throws IOException {
        File dir = new File(context.getNoBackupFilesDir(), "web-updates/" + version + "/public");
        assertTrue(dir.mkdirs());
        assertTrue(new File(dir, "index.html").createNewFile());
        state.edit().putLong("next", version).commit();
    }

    @Test
    public void onlyConfirmedReleasesSurviveRestart() throws IOException {
        stage(1);
        WebUpdates trial = new WebUpdates(context);
        assertTrue(trial.onTrial());
        assertNull(new WebUpdates(context).webRoot());
        stage(2);
        WebUpdates second = new WebUpdates(context);
        second.confirm();
        stage(3);
        assertTrue(new WebUpdates(context).onTrial());
        WebUpdates recovered = new WebUpdates(context);
        assertFalse(recovered.onTrial());
        assertEquals(second.webRoot(), recovered.webRoot());
    }

    @Test
    public void unsignedReleaseCannotReplaceBundle() {
        WebUpdates updates = new WebUpdates(context);
        assertThrows(
                SecurityException.class,
                () ->
                        updates.install(
                                (name, out, max) -> out.write("{\"key\":\"AAAA\"}".getBytes())));
        assertFalse(updates.pending());
        assertNull(updates.webRoot());
    }

    // Optional cross-check against the actual publisher without putting a signing secret in tests.
    @Test
    public void signedUpdateReusesUnchangedPacksAndRejectsCorruption() throws Exception {
        String fixture = System.getenv("SANTIAGO_TEST_UPDATE");
        assumeNotNull(fixture);
        ArrayList<String> requests = new ArrayList<>();
        WebUpdates.Source feed =
                (name, out, max) -> {
                    requests.add(name);
                    Files.copy(new File(fixture, name).toPath(), out);
                };
        WebUpdates original = new WebUpdates(context);
        assertThrows(
                SecurityException.class,
                () ->
                        original.install((name, out, max) -> {
                            if (name.equals("latest.json")) feed.get(name, out, max);
                            else out.write(0);
                        }));
        assertFalse(original.pending());
        requests.clear();
        original.install(feed);
        assertTrue(original.pending());
        assertNull(original.webRoot());
        assertEquals(2, requests.size());
        WebUpdates trial = new WebUpdates(context);
        assertTrue(trial.onTrial());
        for (String name :
                new String[] {"version.js", "index.html", "android-bridge.js", "icons/icon.svg"}) {
            assertTrue(name, new File(trial.webRoot(), name).isFile());
        }
        trial.confirm();
        WebUpdates active = new WebUpdates(context);
        assertEquals(trial.webRoot(), active.webRoot());
        requests.clear();
        active.install(feed);
        assertEquals(1, requests.size());
        assertFalse(active.pending());
    }
}
