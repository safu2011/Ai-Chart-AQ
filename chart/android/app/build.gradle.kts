plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
    id("com.google.gms.google-services")
    id("com.google.firebase.crashlytics")
}

android {
    namespace = "com.example.chart"
    compileSdk = 37
    ndkVersion = "28.2.13676358"

    compileOptions {
        // Required by flutter_local_notifications (and any lib using java.time APIs)
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.aq.aichartanalyzer.cryptosignals"
        minSdk = flutter.minSdkVersion
        targetSdk = 37
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("debug")
            // R8: shrink, optimise and obfuscate (Play vitals recommendation —
            // lower memory use and smaller download). Upload the generated
            // build/app/outputs/mapping/release/mapping.txt to Play Console
            // (App bundle explorer → Downloads → ReTrace mapping file) — Play
            // picks it up automatically from the .aab when built with AGP.
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
    }
}

flutter {
    source = "../.."
}


kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}
0

dependencies {
    // Core library desugaring (flutter_local_notifications)
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")


    // CardView for custom native ad layout
    implementation("androidx.cardview:cardview:1.0.0")
}
