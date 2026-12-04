# R8 rules to fix missing classes in billingclient
-dontwarn com.android.billingclient.api.QueryPurchaseHistoryParams$Builder
-dontwarn com.android.billingclient.api.QueryPurchaseHistoryParams

# Flutter embedding references Play Core (deferred components) classes that
# are not bundled — prevents "Missing class com.google.android.play.core..."
# R8 errors when minify is enabled.
-dontwarn com.google.android.play.core.**

# Custom native ad factories are referenced from Kotlin by class; keep their
# layouts' view ids and the factories themselves intact.
-keep class com.example.chart.CustomNativeAdFactory { *; }
-keep class com.example.chart.CustomNativeAdFactoryLightText { *; }

# Keep line numbers so Crashlytics / Play vitals stack traces stay readable
# (deobfuscated with the uploaded mapping file).
-keepattributes SourceFile,LineNumberTable
-renamesourcefileattribute SourceFile
