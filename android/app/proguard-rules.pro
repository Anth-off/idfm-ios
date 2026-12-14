# Le code de l'app et du cœur reste entier (sérialisation, noms des énumérations lus dans le JSON) ;
# R8 ne retire que ce qui n'est pas utilisé dans les bibliothèques (les icônes surtout).
-keep class com.anthoff.ligne.** { *; }
-keepattributes *Annotation*, InnerClasses, Signature, EnclosingMethod, RuntimeVisibleAnnotations
-keepclassmembers class kotlinx.serialization.json.** { *** Companion; }
-keepclasseswithmembers class ** { kotlinx.serialization.KSerializer serializer(...); }
-dontwarn org.conscrypt.**
-dontwarn org.bouncycastle.**
-dontwarn org.openjsse.**
