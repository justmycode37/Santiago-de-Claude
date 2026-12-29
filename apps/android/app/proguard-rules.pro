-keepattributes Signature,*Annotation*,InnerClasses,EnclosingMethod

# Names looked up by the notification service or native libraries.
-keepnames class app.omniroute.santiago.MainActivity
-keep class ai.onnxruntime.** { *; }
-keepclassmembers class * extends com.google.protobuf.GeneratedMessageLite { <fields>; }
# The native custom layer host calls these by name (src/main/cpp/map_layer_host.cpp).
-keepclassmembers class app.omniroute.santiago.rendering.MapLayerBridge {
    void onInitialize(); void onPrepare(double[]); void onRender(double[]);
    void onContextLost(); void onDeinitialize();
}

# Drop verbose/debug log calls in release builds while keeping warnings and errors.
-assumenosideeffects class android.util.Log {
    public static int v(...);
    public static int d(...);
}
