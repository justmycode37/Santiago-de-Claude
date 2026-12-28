package app.omniroute.santiago;

import android.content.Context;
import android.content.SharedPreferences;
import android.os.SystemClock;
import android.util.Base64;
import android.util.Log;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.*;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.security.*;
import java.security.spec.X509EncodedKeySpec;
import java.util.HashSet;
import java.util.Set;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.zip.ZipEntry;
import java.util.zip.ZipInputStream;

/** One immutable web root per release. Only the next Activity may switch roots. */
final class WebUpdates {
    private static final String SITE =
            "https://justmycode37.github.io/Santiago-de-Claude/android-v1/";
    private static final AtomicBoolean checking = new AtomicBoolean();
    private static volatile long nextCheck;
    private final SharedPreferences state;
    private final Context app;
    private final File root;
    private final long chosen;
    private boolean trial;

    WebUpdates(Context context) {
        app = context.getApplicationContext();
        root = new File(app.getNoBackupFilesDir(), "web-updates");
        state =
                app.getSharedPreferences(
                        "web-updates-" + BuildConfig.VERSION_CODE, Context.MODE_PRIVATE);
        long candidate = state.getLong("next", 0);
        // Consume before navigating. A killed process, renderer crash or timeout will restart on
        // "good".
        trial = candidate > 0 && state.edit().remove("next").commit() && present(candidate);
        long good = state.getLong("good", 0);
        chosen = trial ? candidate : present(good) ? good : 0;
    }

    private File release(long version) {
        return new File(root, Long.toString(version));
    }

    private boolean present(long version) {
        return version > 0 && new File(release(version), "public/index.html").isFile();
    }

    File webRoot() {
        return chosen == 0 ? null : new File(release(chosen), "public");
    }

    boolean onTrial() {
        return trial;
    }

    boolean pending() {
        return state.contains("next");
    }

    void confirm() {
        if (!trial) return;
        state.edit().putLong("good", chosen).apply();
        trial = false;
    }

    void check() {
        if (trial
                || pending()
                || SystemClock.elapsedRealtime() < nextCheck
                || !checking.compareAndSet(false, true)) return;
        new Thread(
                        () -> {
                            try {
                                install(WebUpdates::fetch);
                                nextCheck = SystemClock.elapsedRealtime() + 30 * 60_000;
                            } catch (Exception e) {
                                nextCheck = SystemClock.elapsedRealtime() + 5 * 60_000;
                                Log.w("Santiago", "Keeping current web release", e);
                            } finally {
                                checking.set(false);
                            }
                        },
                        "web-update")
                .start();
    }

    interface Source {
        void get(String file, OutputStream out, int limit) throws IOException;
    }

    private static void fetch(String file, OutputStream out, int limit) throws IOException {
        HttpURLConnection c = (HttpURLConnection) new URL(SITE + file).openConnection();
        c.setInstanceFollowRedirects(false);
        c.setUseCaches(false);
        c.setConnectTimeout(10000);
        c.setReadTimeout(20000);
        try {
            if (c.getResponseCode() != 200)
                throw new IOException("Update HTTP " + c.getResponseCode());
            try (InputStream in = c.getInputStream()) {
                copy(in, out, limit);
            }
        } finally {
            c.disconnect();
        }
    }

    private static int copy(InputStream in, OutputStream out, int remaining) throws IOException {
        byte[] buffer = new byte[16384];
        for (int n; (n = in.read(buffer)) != -1; ) {
            if ((remaining -= n) < 0) throw new IOException("Update too large");
            out.write(buffer, 0, n);
        }
        return remaining;
    }

    private static JSONObject read(InputStream input) throws Exception {
        try (InputStream in = input) {
            ByteArrayOutputStream out = new ByteArrayOutputStream();
            copy(in, out, 2 * 1024 * 1024);
            return new JSONObject(out.toString("UTF-8"));
        }
    }

    private static String hex(byte[] data) {
        StringBuilder s = new StringBuilder();
        for (byte b : data) s.append(Integer.toHexString(256 + (b & 255)).substring(1));
        return s.toString();
    }

    static JSONObject verify(JSONObject envelope, String pin) throws Exception {
        byte[] publicKey = Base64.decode(envelope.getString("key"), Base64.DEFAULT);
        if (!hex(MessageDigest.getInstance("SHA-256").digest(publicKey)).equals(pin))
            throw new SecurityException("Wrong signer");
        Signature verifier = Signature.getInstance("SHA256withECDSA");
        verifier.initVerify(
                KeyFactory.getInstance("EC").generatePublic(new X509EncodedKeySpec(publicKey)));
        byte[] payload = Base64.decode(envelope.getString("payload"), Base64.DEFAULT);
        verifier.update(payload);
        if (!verifier.verify(Base64.decode(envelope.getString("signature"), Base64.DEFAULT)))
            throw new SecurityException("Bad signature");
        JSONObject release = new JSONObject(new String(payload, StandardCharsets.UTF_8));
        if (release.getInt("format") != 1) throw new IOException("Incompatible web release");
        return release;
    }

    // Only called on the single update thread. Unfinished directories never become launchable.
    void install(Source source) throws Exception {
        if (trial || pending()) return;
        File[] old = root.listFiles();
        if (old != null) for (File dir : old) if (!dir.equals(release(chosen))) remove(dir);
        ByteArrayOutputStream body = new ByteArrayOutputStream();
        source.get("latest.json", body, 16384);
        JSONObject bundled = read(app.getAssets().open("bundled.json"));
        JSONObject update =
                verify(new JSONObject(body.toString("UTF-8")), bundled.getString("keyId"));
        long version = update.getLong("version");
        if (version <= Math.max(bundled.getLong("version"), state.getLong("highest", 0))) return;

        JSONArray packs = update.getJSONArray("packs");
        JSONObject assets = bundled.getJSONObject("inventory");
        JSONObject current =
                chosen == 0
                        ? assets
                        : read(new FileInputStream(new File(release(chosen), "inventory.json")));
        Set<String> wanted = new HashSet<>();
        for (int i = 0; i < packs.length(); i++) {
            String hash = packs.getString(i);
            if (!hash.matches("[0-9a-f]{64}") || !wanted.add(hash))
                throw new IOException("Invalid pack");
        }
        if (wanted.size() == current.length() && wanted.stream().allMatch(current::has)) {
            state.edit().putLong("highest", version).apply();
            return;
        }
        File dest = release(version);
        if (!dest.mkdirs()) throw new IOException("Cannot create release");
        try {
            JSONObject inventory = new JSONObject();
            File web = new File(dest, "public");
            int remaining = 320 * 1024 * 1024;
            for (String hash : wanted) {
                boolean link = chosen != 0 && current.has(hash);
                JSONArray paths = (link ? current : assets).optJSONArray(hash);
                if (paths == null) {
                    paths = new JSONArray();
                    remaining = unpack(source, hash, web, paths, remaining);
                } else {
                    // Reuse verified packs locally. Hard links survive removal of the old release.
                    for (int j = 0; j < paths.length(); j++) {
                        String name = paths.getString(j);
                        File target = target(web, name);
                        if (link) {
                            File previous = new File(webRoot(), name);
                            try {
                                Files.createLink(target.toPath(), previous.toPath());
                            } catch (IOException | UnsupportedOperationException noLinks) {
                                Files.copy(previous.toPath(), target.toPath());
                            }
                        } else {
                            try (InputStream in = app.getAssets().open("public/" + name);
                                    OutputStream out = new FileOutputStream(target)) {
                                remaining = copy(in, out, remaining);
                            }
                        }
                    }
                }
                inventory.put(hash, paths);
            }
            if (!present(version) || !new File(web, "android-bridge.js").isFile())
                throw new IOException("Missing entry point");
            Files.write(
                    new File(dest, "inventory.json").toPath(),
                    inventory.toString().getBytes(StandardCharsets.UTF_8));
            if (!state.edit().putLong("highest", version).putLong("next", version).commit())
                throw new IOException("Cannot stage release");
        } catch (Exception e) {
            remove(dest);
            throw e;
        }
    }

    private static File target(File web, String name) throws IOException {
        if (!name.matches("[a-zA-Z0-9_./-]+") || name.startsWith("/") || name.contains(".."))
            throw new IOException("Invalid path");
        File file = new File(web, name);
        if (file.exists()) throw new IOException("Duplicate file");
        File dir = file.getParentFile();
        if (!dir.isDirectory() && !dir.mkdirs()) throw new IOException("Cannot create directory");
        return file;
    }

    private static int unpack(Source source, String hash, File web, JSONArray names, int remaining)
            throws Exception {
        File zip = new File(web.getParentFile(), "pack.zip");
        MessageDigest digest = MessageDigest.getInstance("SHA-256");
        try (OutputStream out = new DigestOutputStream(new FileOutputStream(zip), digest)) {
            source.get(hash + ".zip", out, 64 * 1024 * 1024);
        }
        if (!hash.equals(hex(digest.digest()))) throw new SecurityException("Wrong pack digest");
        try (ZipInputStream stream =
                new ZipInputStream(new BufferedInputStream(new FileInputStream(zip)))) {
            for (ZipEntry entry; (entry = stream.getNextEntry()) != null; ) {
                String name = entry.getName();
                try (OutputStream out = new FileOutputStream(target(web, name))) {
                    remaining = copy(stream, out, remaining);
                }
                names.put(name);
            }
        }
        Files.delete(zip.toPath());
        return remaining;
    }

    private static void remove(File file) throws IOException {
        File[] children = file.listFiles();
        if (children != null) for (File child : children) remove(child);
        Files.deleteIfExists(file.toPath());
    }
}
