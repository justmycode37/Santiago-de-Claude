// The team's engine (engine/rust/crates/client, behind the C interface the iPhone app uses too) for
// kante/EngineLibrary.kt.
#include <cstdint>
#include <jni.h>

extern "C" {
#include "kante_engine.h"
}

namespace {

// The bytes of an array for as long as one call takes. (They may be a copy: for what is small.)
class Bytes {
public:
    Bytes(JNIEnv *env, jbyteArray array) : env_(env), array_(array) {
        if (array == nullptr) return;
        size_ = static_cast<size_t>(env->GetArrayLength(array));
        data_ = env->GetByteArrayElements(array, nullptr);
    }
    ~Bytes() {
        if (data_ != nullptr) env_->ReleaseByteArrayElements(array_, data_, JNI_ABORT);
    }
    Bytes(const Bytes &) = delete;
    Bytes &operator=(const Bytes &) = delete;
    // There is an array, but no memory for it: that is thrown when the call returns.
    bool failed() const { return array_ != nullptr && data_ == nullptr; }
    // Null only where there is no array.
    const uint8_t *data() const { return reinterpret_cast<const uint8_t *>(data_); }
    size_t size() const { return size_; }

private:
    JNIEnv *env_;
    jbyteArray array_;
    jbyte *data_ = nullptr;
    size_t size_ = 0;
};

// The array itself, for a file of many MB. Until this ends the garbage collector may have to wait, so what is called
// meanwhile may only take its copy: no JNI, nothing that waits, no long work.
class CriticalBytes {
public:
    CriticalBytes(JNIEnv *env, jbyteArray array) : env_(env), array_(array) {
        if (array == nullptr) return;
        size_ = static_cast<size_t>(env->GetArrayLength(array));
        if (size_ == 0) return;
        data_ = env->GetPrimitiveArrayCritical(array, nullptr);
    }
    ~CriticalBytes() {
        if (data_ != nullptr) env_->ReleasePrimitiveArrayCritical(array_, data_, JNI_ABORT);
    }
    CriticalBytes(const CriticalBytes &) = delete;
    CriticalBytes &operator=(const CriticalBytes &) = delete;
    // There is a non-empty array, but no memory for it: that is thrown when the call returns.
    bool failed() const { return size_ > 0 && data_ == nullptr; }
    // Null only where there is no array or it is empty.
    const uint8_t *data() const { return reinterpret_cast<const uint8_t *>(data_); }
    size_t size() const { return size_; }

private:
    JNIEnv *env_;
    jbyteArray array_;
    void *data_ = nullptr;
    size_t size_ = 0;
};

class Text {
public:
    Text(JNIEnv *env, jstring text) : env_(env), text_(text), chars_(env->GetStringUTFChars(text, nullptr)) {}
    ~Text() {
        if (chars_ != nullptr) env_->ReleaseStringUTFChars(text_, chars_);
    }
    Text(const Text &) = delete;
    Text &operator=(const Text &) = delete;
    bool failed() const { return chars_ == nullptr; }
    const char *chars() const { return chars_; }

private:
    JNIEnv *env_;
    jstring text_;
    const char *chars_;
};

KanteSession *engine(jlong handle) { return reinterpret_cast<KanteSession *>(static_cast<uintptr_t>(handle)); }

// What a task brings, which is freed. (Null: out of memory, which is thrown.)
jbyteArray taken(JNIEnv *env, const KanteTask &task) {
    jbyteArray data = env->NewByteArray(static_cast<jsize>(task.len));
    if (data != nullptr && task.len > 0) {
        env->SetByteArrayRegion(data, 0, static_cast<jsize>(task.len), reinterpret_cast<const jbyte *>(task.data));
    }
    kante_task_free(task);
    return data;
}

} // namespace

#define KANTE(type, name) extern "C" JNIEXPORT type JNICALL Java_app_omniroute_santiago_kante_KanteNative_##name

KANTE(jlong, open)(JNIEnv *env, jobject, jstring folder, jbyteArray noted, jint threads, jint ways, jlong now) {
    // (each looked at before the next: with something thrown nothing more may be asked of Java)
    Text place(env, folder);
    if (place.failed()) return 0;
    Bytes data(env, noted);
    if (data.failed()) return 0;
    KanteSession *session = kante_session_new(
        place.chars(), data.data(), data.size(), static_cast<size_t>(threads), static_cast<size_t>(ways), now);
    return static_cast<jlong>(reinterpret_cast<uintptr_t>(session));
}

KANTE(void, free)(JNIEnv *, jobject, jlong handle) { kante_session_free(engine(handle)); }

KANTE(void, front)(JNIEnv *, jobject, jlong handle, jboolean on, jlong now) { kante_session_front(engine(handle), on, now); }

KANTE(void, woken)(JNIEnv *, jobject, jlong handle, jlong now) { kante_session_woken(engine(handle), now); }

KANTE(void, again)(JNIEnv *, jobject, jlong handle, jboolean online, jlong now) { kante_session_again(engine(handle), online, now); }

KANTE(void, memoryIsShort)(JNIEnv *, jobject, jlong handle, jlong now) { kante_session_memory_is_short(engine(handle), now); }

KANTE(void, ask)(JNIEnv *env, jobject, jlong handle, jlong id, jstring method, jbyteArray request, jboolean alone, jlong now) {
    Text name(env, method);
    if (name.failed()) return;
    Bytes data(env, request);
    if (data.failed()) return;
    kante_session_ask(engine(handle), static_cast<uint64_t>(id), name.chars(), data.data(), data.size(), alone, now);
}

KANTE(void, prepare)(JNIEnv *env, jobject, jlong handle, jbyteArray request, jboolean wakes, jlong now) {
    Bytes data(env, request);
    if (!data.failed()) kante_session_prepare(engine(handle), data.data(), data.size(), wakes, now);
}

KANTE(void, cancel)(JNIEnv *, jobject, jlong handle, jlong id, jlong now) {
    kante_session_cancel(engine(handle), static_cast<uint64_t>(id), now);
}

KANTE(void, room)(JNIEnv *, jobject, jlong handle, jboolean memory, jboolean storage) {
    kante_session_room(engine(handle), memory, storage);
}

KANTE(void, got)
(JNIEnv *env, jobject, jlong handle, jlong id, jint status, jbyteArray content, jstring etag, jlong date, jlong came, jlong now) {
    Text tag(env, etag);
    if (tag.failed()) return;
    CriticalBytes data(env, content);
    if (data.failed()) return;
    kante_session_got(engine(handle), static_cast<uint64_t>(id), static_cast<uint32_t>(status), data.data(), data.size(), tag.chars(), date, came, now);
}

KANTE(jobject, next)(JNIEnv *env, jobject, jlong handle, jlong now, jlongArray said) {
    const KanteTask task = kante_session_next(engine(handle), now);
    if (task.kind == KANTE_SAID && task.len > 0) {
        // Expose large answers directly to protobuf's ByteBuffer parser without copying into the Java heap.
        const jlong what[6] = {
            task.kind,
            task.code,
            static_cast<jlong>(task.id),
            task.ms,
            static_cast<jlong>(reinterpret_cast<uintptr_t>(task.data)),
            static_cast<jlong>(task.len),
        };
        env->SetLongArrayRegion(said, 0, 6, what);
        if (env->ExceptionCheck()) {
            kante_task_free(task);
            return nullptr;
        }
        jobject buffer = env->NewDirectByteBuffer(task.data, static_cast<jlong>(task.len));
        // (thrown, as there is no memory for it: EngineLibrary says that there is no answer)
        if (buffer == nullptr) kante_task_free(task);
        return buffer;
    }
    const jlong what[6] = {task.kind, task.code, static_cast<jlong>(task.id), task.ms, 0, 0};
    env->SetLongArrayRegion(said, 0, 6, what);
    if (env->ExceptionCheck() || task.len == 0) {
        kante_task_free(task);
        return nullptr;
    }
    return taken(env, task);
}

KANTE(void, freeTask)(JNIEnv *, jobject, jlong ptr, jlong len) {
    if (ptr == 0) return;
    KanteTask task = {};
    task.data = reinterpret_cast<uint8_t *>(static_cast<uintptr_t>(ptr));
    task.len = static_cast<size_t>(len);
    kante_task_free(task);
}

KANTE(jbyteArray, rules)(JNIEnv *env, jobject, jbyteArray question) {
    KanteTask task = {};
    {
        Bytes data(env, question);
        if (data.failed()) return nullptr;
        task = kante_rules(data.data(), data.size());
    }
    return taken(env, task);
}
