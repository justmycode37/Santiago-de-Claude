# Capacitor registers the compatibility plugins and their methods by reflection.
-keepattributes Signature,*Annotation*,InnerClasses,EnclosingMethod
-keep @com.getcapacitor.annotation.CapacitorPlugin class * { *; }
-keepclassmembers class * extends com.getcapacitor.Plugin { @com.getcapacitor.PluginMethod public *; }
-keep class com.getcapacitor.** { *; }
-keep class org.apache.cordova.** { *; }

# Names looked up by the notification service or native libraries.
-keepnames class app.omniroute.santiago.NativeActivity
-keep class ai.onnxruntime.** { *; }
-keepclassmembers class * extends com.google.protobuf.GeneratedMessageLite { <fields>; }
