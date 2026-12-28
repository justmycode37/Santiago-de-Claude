// The team's engine (engine/rust/crates/client, behind the C interface the iPhone app uses too) for
// kante/EngineLibrary.kt. An answer goes back as its bytes; what kind it is, and its code, go into `said`.
#include <jni.h>

extern "C" {
#include "kante_engine.h"
}

namespace {

jbyteArray answer(JNIEnv *env, KanteReply reply, jintArray said) {
    const jint kind[2] = {reply.kind, reply.code};
    env->SetIntArrayRegion(said, 0, 2, kind);
    jbyteArray data = env->NewByteArray(static_cast<jsize>(reply.len)); // (null: out of memory, which is thrown)
    if (data != nullptr) env->SetByteArrayRegion(data, 0, static_cast<jsize>(reply.len), reinterpret_cast<const jbyte *>(reply.data));
    kante_reply_free(reply);
    return data;
}

// The bytes of an array for as long as one call takes.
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

KanteHandle *engine(jlong handle) { return reinterpret_cast<KanteHandle *>(handle); }

} // namespace

#define KANTE(type, name) extern "C" JNIEXPORT type JNICALL Java_app_omniroute_santiago_kante_KanteNative_##name

KANTE(jint, format)(JNIEnv *, jobject) { return static_cast<jint>(kante_format()); }

KANTE(jbyteArray, open)
(JNIEnv *env, jobject, jstring folder, jstring release, jbyteArray base, jint threads, jint ways, jlongArray out, jintArray said) {
    KanteHandle *made = nullptr;
    KanteReply reply;
    {
        // (each looked at before the next: with something thrown nothing more may be asked of Java)
        Text place(env, folder);
        if (place.failed()) return nullptr;
        Text name(env, release);
        if (name.failed()) return nullptr;
        Bytes file(env, base);
        if (file.failed()) return nullptr;
        reply = kante_open(place.chars(), name.chars(), file.data(), file.size(), static_cast<size_t>(threads), static_cast<size_t>(ways), &made);
    }
    const jlong handle = reinterpret_cast<jlong>(made);
    env->SetLongArrayRegion(out, 0, 1, &handle);
    jbyteArray data = answer(env, reply, said);
    // (thrown: nobody takes it)
    if (data == nullptr && made != nullptr) kante_free(made);
    return data;
}

KANTE(void, free)(JNIEnv *, jobject, jlong handle) { kante_free(engine(handle)); }

KANTE(jbyteArray, ask)(JNIEnv *env, jobject, jlong handle, jstring method, jbyteArray request, jintArray said) {
    Text name(env, method);
    if (name.failed()) return nullptr;
    Bytes data(env, request);
    if (data.failed()) return nullptr;
    return answer(env, kante_ask(engine(handle), name.chars(), data.data(), data.size()), said);
}

KANTE(jbyteArray, add)(JNIEnv *env, jobject, jlong handle, jstring file, jbyteArray content, jintArray said) {
    Text name(env, file);
    if (name.failed()) return nullptr;
    Bytes data(env, content);
    if (data.failed()) return nullptr;
    return answer(env, kante_add(engine(handle), name.chars(), data.data(), data.size()), said);
}

KANTE(jbyteArray, live)(JNIEnv *env, jobject, jlong handle, jbyteArray content, jlong now, jintArray said) {
    Bytes data(env, content);
    if (data.failed()) return nullptr;
    return answer(env, kante_live(engine(handle), data.data(), data.size(), now), said);
}

KANTE(jbyteArray, rest)(JNIEnv *env, jobject, jlong handle, jintArray said) {
    return answer(env, kante_rest(engine(handle)), said);
}

KANTE(void, giveUp)(JNIEnv *, jobject, jlong handle) { kante_give_up(engine(handle)); }
