# Deal or Force (Godot 4.8-stable .NET + CoreCLR + Release AAB) R8 / ProGuard rules.
# Keeps R8 shrinking, optimization, and obfuscation active (>=25% DEX reduction
# for Google Play #Dex compliance) without stripping Godot runtime classes,
# .NET/CoreCLR/Mono JNI bootstraps, Play Billing classes, or AssetPack lookups.

-optimizationpasses 3
-allowaccessmodification

-keepattributes *Annotation*,Signature,InnerClasses,EnclosingMethod,Exceptions

# 1. Godot Engine Java/Kotlin runtime & plugin bridge
-keep class org.godotengine.** { *; }
-keep interface org.godotengine.** { *; }
-keep class com.godot.** { *; }
-keep interface com.godot.** { *; }
-keep class com.bayterealization.dealorforce.** { *; }
-keep class ** extends org.godotengine.godot.plugin.GodotPlugin { *; }
-keepclassmembers class * {
    @org.godotengine.godot.plugin.UsedByGodot *;
}

# 2. Android component entry points & generated resource tables (used by Godot/AssetPack)
-keep public class * extends android.app.Activity
-keep public class * extends android.app.Application
-keep public class * extends android.app.Service
-keep public class * extends android.content.BroadcastReceiver
-keep public class * extends android.content.ContentProvider
-keep public class * extends androidx.fragment.app.Fragment
-keepclassmembers class **.R$* {
    public static <fields>;
}

# 3. .NET / Mono / CoreCLR Android JNI & cryptography bootstraps
-keep class net.dot.** { *; }
-keep interface net.dot.** { *; }
-keep class mono.** { *; }
-keep class com.xamarin.** { *; }
-keepclasseswithmembernames,includedescriptorclasses class * {
    native <methods>;
}
-dontwarn net.dot.**
-dontwarn mono.**
-dontwarn com.xamarin.**

# 4. Google Play Billing / Play Core / GMS SDK (kept for billing client & store checks)
-keep class com.android.billingclient.** { *; }
-keep interface com.android.billingclient.** { *; }
-keep class com.google.android.play.** { *; }
-keep interface com.google.android.play.** { *; }
-keep class com.google.android.gms.** { *; }
-keep interface com.google.android.gms.** { *; }
-dontwarn com.android.billingclient.**
-dontwarn com.google.android.play.**
-dontwarn com.google.android.gms.**
-dontwarn javax.annotation.**
-dontwarn org.codehaus.mojo.animal_sniffer.**
