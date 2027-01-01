-keepattributes Signature,*Annotation*,InnerClasses,EnclosingMethod

# Names looked up by the notification service or native libraries.
-keepnames class app.omniroute.santiago.MainActivity
-keep class ai.onnxruntime.** { *; }
-keepclassmembers class * extends com.google.protobuf.GeneratedMessageLite { <fields>; }
# Drop verbose/debug log calls in release builds while keeping warnings and errors.
-assumenosideeffects class android.util.Log {
    public static int v(...);
    public static int d(...);
}
