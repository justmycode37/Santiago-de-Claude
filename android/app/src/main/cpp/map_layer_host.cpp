// A MapLibre custom layer whose callbacks run in Kotlin (rendering/MapLayerBridge.kt).
//
// MapLibre Android has no custom layer interface for Kotlin: CustomLayer(id, host) takes a pointer
// to a C++ mln::style::CustomLayerHost and owns it from then on. This host forwards each callback
// through JNI. MapLibre calls them on its render thread, which is a Java thread on Android, with
// its GL context current, so the Kotlin side draws with android.opengl inside the map's own frame.

#include <jni.h>

#include <EGL/egl.h>
#include <android/log.h>
#include <mln/style/layers/custom_layer_host.hpp>

namespace {

constexpr const char* kTag = "SantiagoMapLayer";
constexpr const char* kBridgeClass = "app/omniroute/santiago/rendering/MapLayerBridge";
// width, height, latitude, longitude, zoom, bearing, pitch, field of view, then two 4x4 matrices.
constexpr jsize kFrameDoubles = 40;

JavaVM* g_vm = nullptr;
jmethodID g_initialize = nullptr;
jmethodID g_prepare = nullptr;
jmethodID g_render = nullptr;
jmethodID g_contextLost = nullptr;
jmethodID g_deinitialize = nullptr;

// The calling thread's JNIEnv. A host can be destroyed on a thread Java does not know yet.
class ThreadEnv {
public:
    ThreadEnv() {
        if (g_vm == nullptr) return;
        const jint state = g_vm->GetEnv(reinterpret_cast<void**>(&env_), JNI_VERSION_1_6);
        if (state == JNI_EDETACHED) {
            attached_ = g_vm->AttachCurrentThread(&env_, nullptr) == JNI_OK;
            if (!attached_) env_ = nullptr;
        } else if (state != JNI_OK) {
            env_ = nullptr;
        }
    }
    ~ThreadEnv() {
        if (attached_) g_vm->DetachCurrentThread();
    }
    ThreadEnv(const ThreadEnv&) = delete;
    ThreadEnv& operator=(const ThreadEnv&) = delete;
    JNIEnv* get() const { return env_; }

private:
    JNIEnv* env_ = nullptr;
    bool attached_ = false;
};

// MapLibre's native frames are above this call. An exception left pending would abort the process
// at the next JNI call, so it is logged and dropped here. The Kotlin side catches its own errors.
void dropException(JNIEnv* env) {
    if (env->ExceptionCheck()) {
        env->ExceptionDescribe();
        env->ExceptionClear();
    }
}

class KotlinLayerHost final : public mln::style::CustomLayerHost {
public:
    KotlinLayerHost(JNIEnv* env, jobject bridge) : bridge_(env->NewGlobalRef(bridge)) {
        if (jdoubleArray frame = env->NewDoubleArray(kFrameDoubles)) {
            frame_ = static_cast<jdoubleArray>(env->NewGlobalRef(frame));
            env->DeleteLocalRef(frame);
        }
    }

    ~KotlinLayerHost() override {
        ThreadEnv scope;
        JNIEnv* env = scope.get();
        if (env == nullptr) return;
        if (bridge_ != nullptr) env->DeleteGlobalRef(bridge_);
        if (frame_ != nullptr) env->DeleteGlobalRef(frame_);
    }

    bool valid() const { return bridge_ != nullptr && frame_ != nullptr; }

    void initialize(const mln::style::CustomLayerInitParameters&) override {
        initialized_ = true;
        call(g_initialize);
    }

    void preRender(const mln::gfx::Context&, const mln::style::CustomLayerRenderParameters& parameters) override {
        frame(g_prepare, parameters);
    }

    void render(const mln::style::CustomLayerRenderParameters& parameters) override {
        frame(g_render, parameters);
    }

    // MapLibre may let go of a host it never initialized. The Kotlin side counts live hosts.
    void contextLost() override {
        if (!initialized_) return;
        initialized_ = false;
        call(g_contextLost);
    }

    void deinitialize() override {
        if (!initialized_) return;
        initialized_ = false;
        call(g_deinitialize);
    }

private:
    void call(jmethodID method) {
        ThreadEnv scope;
        JNIEnv* env = scope.get();
        if (env == nullptr || method == nullptr) return;
        env->CallVoidMethod(bridge_, method);
        dropException(env);
    }

    void frame(jmethodID method, const mln::style::CustomLayerRenderParameters& p) {
        ThreadEnv scope;
        JNIEnv* env = scope.get();
        if (env == nullptr || method == nullptr) return;
        jdouble values[kFrameDoubles];
        values[0] = p.width;
        values[1] = p.height;
        values[2] = p.latitude;
        values[3] = p.longitude;
        values[4] = p.zoom;
        values[5] = p.bearing;
        values[6] = p.pitch;
        values[7] = p.fieldOfView;
        for (int i = 0; i < 16; i++) {
            values[8 + i] = p.projectionMatrix[i];
            values[24 + i] = p.nearClippedProjectionMatrix[i];
        }
        env->SetDoubleArrayRegion(frame_, 0, kFrameDoubles, values);
        env->CallVoidMethod(bridge_, method, frame_);
        dropException(env);
    }

    jobject bridge_ = nullptr;
    jdoubleArray frame_ = nullptr;
    bool initialized_ = false;
};

jlong createHost(JNIEnv* env, jobject bridge) {
    auto* host = new KotlinLayerHost(env, bridge);
    if (!host->valid()) {
        delete host;
        return 0;
    }
    return reinterpret_cast<jlong>(static_cast<mln::style::CustomLayerHost*>(host));
}

// A host no style layer took. One that a CustomLayer was made from belongs to MapLibre.
void destroyHost(JNIEnv*, jobject, jlong handle) {
    delete reinterpret_cast<mln::style::CustomLayerHost*>(handle);
}

using FramebufferTexture2DMultisample = void (*)(unsigned, unsigned, unsigned, unsigned, int, int);
using RenderbufferStorageMultisample = void (*)(unsigned, int, unsigned, int, int);

template <typename Function>
Function extension(const char* ext, const char* img) {
    auto found = reinterpret_cast<Function>(eglGetProcAddress(ext));
    return found != nullptr ? found : reinterpret_cast<Function>(eglGetProcAddress(img));
}

// EXT_multisampled_render_to_texture has no android.opengl binding. On a tiled GPU it resolves
// in place, without the sample storage and the copy that a multisampled renderbuffer costs.
jboolean framebufferTexture2DMultisample(JNIEnv*, jclass, jint target, jint attachment, jint textarget,
                                         jint texture, jint level, jint samples) {
    static const auto function = extension<FramebufferTexture2DMultisample>(
        "glFramebufferTexture2DMultisampleEXT", "glFramebufferTexture2DMultisampleIMG");
    if (function == nullptr) return JNI_FALSE;
    function(static_cast<unsigned>(target), static_cast<unsigned>(attachment), static_cast<unsigned>(textarget),
             static_cast<unsigned>(texture), level, samples);
    return JNI_TRUE;
}

jboolean renderbufferStorageMultisample(JNIEnv*, jclass, jint target, jint samples, jint format, jint width,
                                        jint height) {
    static const auto function = extension<RenderbufferStorageMultisample>(
        "glRenderbufferStorageMultisampleEXT", "glRenderbufferStorageMultisampleIMG");
    if (function == nullptr) return JNI_FALSE;
    function(static_cast<unsigned>(target), samples, static_cast<unsigned>(format), width, height);
    return JNI_TRUE;
}

} // namespace

extern "C" JNIEXPORT jint JNICALL JNI_OnLoad(JavaVM* vm, void*) {
    JNIEnv* env = nullptr;
    if (vm->GetEnv(reinterpret_cast<void**>(&env), JNI_VERSION_1_6) != JNI_OK) return JNI_ERR;
    jclass bridge = env->FindClass(kBridgeClass);
    if (bridge == nullptr) return JNI_ERR;
    g_initialize = env->GetMethodID(bridge, "onInitialize", "()V");
    g_prepare = env->GetMethodID(bridge, "onPrepare", "([D)V");
    g_render = env->GetMethodID(bridge, "onRender", "([D)V");
    g_contextLost = env->GetMethodID(bridge, "onContextLost", "()V");
    g_deinitialize = env->GetMethodID(bridge, "onDeinitialize", "()V");
    if (g_initialize == nullptr || g_prepare == nullptr || g_render == nullptr || g_contextLost == nullptr ||
        g_deinitialize == nullptr) {
        __android_log_print(ANDROID_LOG_ERROR, kTag, "MapLayerBridge callbacks are missing");
        return JNI_ERR;
    }
    static const JNINativeMethod methods[] = {
        {"nativeCreateHost", "()J", reinterpret_cast<void*>(createHost)},
        {"nativeDestroyHost", "(J)V", reinterpret_cast<void*>(destroyHost)},
        {"nativeFramebufferTexture2DMultisample", "(IIIIII)Z",
         reinterpret_cast<void*>(framebufferTexture2DMultisample)},
        {"nativeRenderbufferStorageMultisample", "(IIIII)Z", reinterpret_cast<void*>(renderbufferStorageMultisample)},
    };
    if (env->RegisterNatives(bridge, methods, sizeof(methods) / sizeof(methods[0])) != JNI_OK) return JNI_ERR;
    g_vm = vm;
    return JNI_VERSION_1_6;
}
