# ./gradlew assembleDebug -PsmallDebug: 10,000 unused icons make up most of the debug app. Leave out only those.
-dontobfuscate
-dontoptimize
-dontwarn **
-keepattributes *
-keep class !androidx.compose.material.icons.**,** { *; }
