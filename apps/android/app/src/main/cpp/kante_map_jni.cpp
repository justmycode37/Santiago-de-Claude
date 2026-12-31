// The map's engine (engine/rust/crates/map, behind the C interface the iPhone app uses too) for map/MapEngineLibrary.kt.
#include <android/native_window_jni.h>
#include <cmath>
#include <cstdint>
#include <jni.h>
#include <cstring>
#include <string>
#include <vector>

extern "C" {
#include "kante_map.h"
}

#define MAP(type, name) extern "C" JNIEXPORT type JNICALL Java_app_omniroute_santiago_map_MapEngineLibrary_##name

namespace {

// The engine's map, and the windows it shows itself on: held as long as the map has them.
struct Shown {
    KanteMap *map;
    ANativeWindow *window;
    ANativeWindow *above;
};

Shown *shown(jlong handle) { return reinterpret_cast<Shown *>(static_cast<uintptr_t>(handle)); }

KanteMapView view(JNIEnv *env, jdoubleArray array) {
    jdouble v[5] = {};
    env->GetDoubleArrayRegion(array, 0, 5, v);
    return {v[0], v[1], v[2], v[3], v[4]};
}

std::vector<double> numbers(JNIEnv *env, jdoubleArray array) {
    std::vector<double> all(array == nullptr ? 0 : static_cast<size_t>(env->GetArrayLength(array)));
    if (!all.empty()) env->GetDoubleArrayRegion(array, 0, static_cast<jsize>(all.size()), all.data());
    return all;
}

// Four numbers, or null.
const double *four(const std::vector<double> &all) { return all.size() == 4 ? all.data() : nullptr; }

// MapNow.kt has the same numbers in the same order.
constexpr jsize kNow = sizeof(KanteMapNow) / sizeof(jdouble);
static_assert(kNow == 17);

KanteMapNow now_of(JNIEnv *env, jdoubleArray array) {
    KanteMapNow now = {};
    env->GetDoubleArrayRegion(array, 0, kNow, reinterpret_cast<jdouble *>(&now));
    return now;
}

} // namespace

MAP(jlong, open)(JNIEnv *env, jobject, jobject surface, jdouble width, jdouble height, jdouble ratio, jstring style, jdoubleArray at) {
    ANativeWindow *window = surface == nullptr ? nullptr : ANativeWindow_fromSurface(env, surface);
    const char *text = env->GetStringUTFChars(style, nullptr);
    KanteMap *map = text == nullptr ? nullptr : kante_map_new(window, width, height, ratio, text, view(env, at));
    if (text != nullptr) env->ReleaseStringUTFChars(style, text);
    if (map == nullptr) {
        if (window != nullptr) ANativeWindow_release(window);
        return 0;
    }
    return static_cast<jlong>(reinterpret_cast<uintptr_t>(new Shown{map, window, nullptr}));
}

MAP(void, close)(JNIEnv *, jobject, jlong handle) {
    Shown *s = shown(handle);
    kante_map_free(s->map);
    if (s->window != nullptr) ANativeWindow_release(s->window);
    if (s->above != nullptr) ANativeWindow_release(s->above);
    delete s;
}

MAP(jboolean, showOn)(JNIEnv *env, jobject, jlong handle, jobject surface) {
    Shown *s = shown(handle);
    ANativeWindow *window = surface == nullptr ? nullptr : ANativeWindow_fromSurface(env, surface);
    const bool done = kante_map_show_on(s->map, window);
    if (s->window != nullptr) ANativeWindow_release(s->window);
    s->window = window;
    return done;
}

MAP(jboolean, showAbove)(JNIEnv *env, jobject, jlong handle, jobject surface) {
    Shown *s = shown(handle);
    ANativeWindow *window = surface == nullptr ? nullptr : ANativeWindow_fromSurface(env, surface);
    const bool done = kante_map_show_above(s->map, window);
    if (s->above != nullptr) ANativeWindow_release(s->above);
    s->above = window;
    return done;
}

MAP(void, resize)(JNIEnv *, jobject, jlong handle, jdouble width, jdouble height, jdouble ratio) {
    kante_map_resize(shown(handle)->map, width, height, ratio);
}

MAP(jboolean, style)(JNIEnv *env, jobject, jlong handle, jstring style) {
    const char *text = env->GetStringUTFChars(style, nullptr);
    if (text == nullptr) return false;
    const bool done = kante_map_style(shown(handle)->map, text);
    env->ReleaseStringUTFChars(style, text);
    return done;
}

// JNI strings use modified UTF-8. Pass layer data (including non-BMP names) as standard UTF-8.
MAP(jboolean, update)(JNIEnv *env, jobject, jlong handle, jstring channel, jbyteArray json) {
    std::string data(static_cast<size_t>(env->GetArrayLength(json)), '\0');
    env->GetByteArrayRegion(json, 0, static_cast<jsize>(data.size()), reinterpret_cast<jbyte *>(data.data()));
    const char *name = env->GetStringUTFChars(channel, nullptr);
    if (!name) return false;
    bool ok = kante_map_update(shown(handle)->map, name, data.c_str());
    env->ReleaseStringUTFChars(channel, name);
    return ok;
}

MAP(jbyteArray, hit)(JNIEnv *env, jobject, jlong handle, jstring channel, jdouble x, jdouble y) {
    const char *name = env->GetStringUTFChars(channel, nullptr);
    if (!name) return nullptr;
    const char *hit = kante_map_hit(shown(handle)->map, name, x, y);
    env->ReleaseStringUTFChars(channel, name);
    if (!hit) return nullptr;
    const jsize size = static_cast<jsize>(std::strlen(hit));
    jbyteArray out = env->NewByteArray(size);
    if (out) env->SetByteArrayRegion(out, 0, size, reinterpret_cast<const jbyte *>(hit));
    return out;
}

MAP(jboolean, frame)(JNIEnv *, jobject, jlong handle, jdouble now) { return kante_map_frame(shown(handle)->map, now); }

MAP(void, trim)(JNIEnv *, jobject, jlong handle) { kante_map_trim(shown(handle)->map); }

MAP(jboolean, groundChanged)(JNIEnv *, jobject, jlong handle) { return kante_map_ground_changed(shown(handle)->map); }

// `what[0]`: 0 nothing more, 1 to be fetched for `what[1]`, 2 nobody waits for that.
MAP(jstring, ask)(JNIEnv *env, jobject, jlong handle, jintArray what) {
    uint32_t id = 0;
    const char *address = nullptr;
    const jint said[2] = {kante_map_ask(shown(handle)->map, &id, &address), static_cast<jint>(id)};
    env->SetIntArrayRegion(what, 0, 2, said);
    return address == nullptr ? nullptr : env->NewStringUTF(address);
}

MAP(void, answer)(JNIEnv *env, jobject, jlong handle, jint id, jbyteArray file, jboolean failed) {
    KanteMap *map = shown(handle)->map;
    if (file == nullptr) return kante_map_answer(map, static_cast<uint32_t>(id), nullptr, 0, failed);
    jbyte *bytes = env->GetByteArrayElements(file, nullptr);
    if (bytes == nullptr) return;
    kante_map_answer(map, static_cast<uint32_t>(id), reinterpret_cast<const uint8_t *>(bytes), static_cast<size_t>(env->GetArrayLength(file)), failed);
    env->ReleaseByteArrayElements(file, bytes, JNI_ABORT);
}

MAP(void, finger)(JNIEnv *, jobject, jlong handle, jint what, jlong id, jdouble x, jdouble y, jdouble now) {
    kante_map_finger(shown(handle)->map, what, id, x, y, now);
}

MAP(void, wheel)(JNIEnv *, jobject, jlong handle, jdouble x, jdouble y, jdouble dx, jdouble dy, jdouble now) {
    kante_map_wheel(shown(handle)->map, x, y, dx, dy, false, now);
}

MAP(jint, event)(JNIEnv *env, jobject, jlong handle, jdoubleArray at) {
    jdouble place[2] = {};
    const jint what = kante_map_event(shown(handle)->map, &place[0], &place[1]);
    if (what == 1 || what == 2) env->SetDoubleArrayRegion(at, 0, 2, place);
    return what;
}

MAP(void, now)(JNIEnv *env, jobject, jlong handle, jdoubleArray to) {
    const KanteMapNow now = kante_map_now(shown(handle)->map);
    env->SetDoubleArrayRegion(to, 0, kNow, reinterpret_cast<const jdouble *>(&now));
}

MAP(jstring, error)(JNIEnv *env, jobject, jlong handle) { return env->NewStringUTF(kante_map_error(shown(handle)->map)); }

MAP(jdouble, travel)(JNIEnv *env, jobject, jlong handle, jdoubleArray to, jdoubleArray covered, jint how, jdouble seconds) {
    const std::vector<double> edges = numbers(env, covered);
    return kante_map_travel(shown(handle)->map, view(env, to), four(edges), how, seconds);
}

MAP(void, follow)(JNIEnv *env, jobject, jlong handle, jdouble lon, jdouble lat, jdouble zoom, jdoubleArray covered, jdouble takes) {
    const std::vector<double> edges = numbers(env, covered);
    kante_map_follow(shown(handle)->map, lon, lat, zoom, NAN, four(edges), takes);
}

MAP(void, recentre)(JNIEnv *env, jobject, jlong handle, jdoubleArray covered) {
    const std::vector<double> edges = numbers(env, covered);
    kante_map_recentre(shown(handle)->map, four(edges));
}

MAP(void, pan)(JNIEnv *, jobject, jlong handle, jdouble dx, jdouble dy, jdouble takes) { kante_map_pan(shown(handle)->map, dx, dy, takes); }

MAP(void, zoom)(JNIEnv *, jobject, jlong handle, jdouble steps, jdouble x, jdouble y, jdouble takes, jdouble now) {
    kante_map_zoom(shown(handle)->map, steps, x, y, takes, now);
}

MAP(void, tilt)(JNIEnv *, jobject, jlong handle, jboolean on) { kante_map_tilt(shown(handle)->map, on); }

MAP(void, calm)(JNIEnv *, jobject, jlong handle, jboolean on) { kante_map_calm(shown(handle)->map, on); }

// ---- Without a map, on any thread ----

MAP(jboolean, nowSpot)(JNIEnv *env, jobject, jdoubleArray now, jdouble lon, jdouble lat, jdoubleArray to) {
    const KanteMapNow n = now_of(env, now);
    jdouble at[2] = {};
    if (!kante_now_spot(&n, lon, lat, &at[0], &at[1])) return false;
    env->SetDoubleArrayRegion(to, 0, 2, at);
    return true;
}

MAP(jboolean, nowPlace)(JNIEnv *env, jobject, jdoubleArray now, jdouble x, jdouble y, jdoubleArray to) {
    const KanteMapNow n = now_of(env, now);
    jdouble at[2] = {};
    if (!kante_now_place(&n, x, y, &at[0], &at[1])) return false;
    env->SetDoubleArrayRegion(to, 0, 2, at);
    return true;
}

MAP(void, nowBounds)(JNIEnv *env, jobject, jdoubleArray now, jdoubleArray to) {
    const KanteMapNow n = now_of(env, now);
    jdouble bounds[4] = {};
    kante_now_bounds(&n, bounds);
    env->SetDoubleArrayRegion(to, 0, 4, bounds);
}

MAP(jboolean, nowMisses)(JNIEnv *env, jobject, jdoubleArray now, jdoubleArray places, jdoubleArray edges) {
    const KanteMapNow n = now_of(env, now);
    const std::vector<double> all = numbers(env, places), free = numbers(env, edges);
    return kante_now_misses(&n, all.data(), all.size() / 2, four(free));
}

MAP(jboolean, nowFit)(JNIEnv *env, jobject, jdoubleArray now, jdoubleArray places, jdoubleArray edges, jdouble nearest, jdouble bearing, jdoubleArray to) {
    const KanteMapNow n = now_of(env, now);
    const std::vector<double> all = numbers(env, places), free = numbers(env, edges);
    KanteMapView v = {};
    if (!kante_now_fit(&n, all.data(), all.size() / 2, four(free), nearest, bearing, &v)) return false;
    const jdouble out[5] = {v.lon, v.lat, v.zoom, v.bearing, v.pitch};
    env->SetDoubleArrayRegion(to, 0, 5, out);
    return true;
}
