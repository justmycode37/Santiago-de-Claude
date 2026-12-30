// The map's engine (engine/rust/crates/map, behind the C interface the iPhone app uses too) for map/MapEngineLibrary.kt.
#include <android/native_window_jni.h>
#include <cstdint>
#include <jni.h>
#include <cstring>
#include <string>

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

} // namespace

MAP(jlong, open)(JNIEnv *env, jobject, jobject surface, jdouble width, jdouble height, jdouble ratio, jstring style, jdoubleArray at) {
    ANativeWindow *window = ANativeWindow_fromSurface(env, surface);
    if (window == nullptr) return 0;
    const char *text = env->GetStringUTFChars(style, nullptr);
    KanteMap *map = text == nullptr ? nullptr : kante_map_new(window, width, height, ratio, text, view(env, at));
    if (text != nullptr) env->ReleaseStringUTFChars(style, text);
    if (map == nullptr) {
        ANativeWindow_release(window);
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

MAP(jint, event)(JNIEnv *env, jobject, jlong handle, jdoubleArray at) {
    jdouble place[2] = {};
    const jint what = kante_map_event(shown(handle)->map, &place[0], &place[1]);
    if (what == 1) env->SetDoubleArrayRegion(at, 0, 2, place);
    return what;
}

MAP(void, view)(JNIEnv *env, jobject, jlong handle, jdoubleArray to) {
    const KanteMapView v = kante_map_view(shown(handle)->map);
    const jdouble all[5] = {v.lon, v.lat, v.zoom, v.bearing, v.pitch};
    env->SetDoubleArrayRegion(to, 0, 5, all);
}

MAP(void, go)(JNIEnv *env, jobject, jlong handle, jdoubleArray to, jdouble takes) {
    kante_map_go(shown(handle)->map, view(env, to), takes);
}

MAP(void, tilt)(JNIEnv *, jobject, jlong handle, jboolean on) { kante_map_tilt(shown(handle)->map, on); }

MAP(void, calm)(JNIEnv *, jobject, jlong handle, jboolean on) { kante_map_calm(shown(handle)->map, on); }
