-keepattributes Signature,*Annotation*,InnerClasses,EnclosingMethod

-keepnames class app.omniroute.santiago.MainActivity
-keepnames class app.omniroute.santiago.live.FollowService
-keepclassmembers class * extends com.google.protobuf.GeneratedMessageLite { <fields>; }

# Keep kotlinx.serialization generated serializers and serializable models.
-keepattributes RuntimeVisibleAnnotations,AnnotationDefault
-keepclassmembers class kotlinx.serialization.json.** { *** Companion; }
-keepclasseswithmembers class kotlinx.serialization.json.** {
    kotlinx.serialization.KSerializer serializer(...);
}
-keep,includedescriptorclasses class app.omniroute.santiago.**$$serializer { *; }
-keepclassmembers class app.omniroute.santiago.** {
    *** Companion;
}
-keepclasseswithmembers class app.omniroute.santiago.** {
    kotlinx.serialization.KSerializer serializer(...);
}

# Drop verbose/debug log calls in release builds while keeping warnings and errors.
-assumenosideeffects class android.util.Log {
    public static int v(...);
    public static int d(...);
}
