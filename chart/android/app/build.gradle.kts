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
    compileSdk = 36
    ndkVersion = "28.2.13676358"

    compileOptions {
        // Required by flutter_local_notifications (and any lib using java.time APIs)
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        applicationId = "com.aq.aichartanalyzer.cryptosignals"
        minSdk = flutter.minSdkVersion
        targetSdk = 36
        versionCode = 14
        versionName = "1.1.4"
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

dependencies {
    // Core library desugaring (flutter_local_notifications)
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")

    // Firebase BOM — manages all Firebase dependency versions
    implementation(platform("com.google.firebase:firebase-bom:32.7.0"))
    implementation("com.google.firebase:firebase-analytics")
    implementation("com.google.firebase:firebase-crashlytics")

    // CardView for custom native ad layout
    implementation("androidx.cardview:cardview:1.0.0")
}
