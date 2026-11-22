import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
}

android {
    namespace = "com.publikhq.ghost"
    compileSdk = 36

    defaultConfig {
        applicationId = "com.publikhq.ghost"
        minSdk = 31 // Android 12: the first version with the glass blur of the panels.
        targetSdk = 36
        versionCode = 1
        versionName = "1.0"
    }

    // The upload key is in android/keys/, which git ignores. Without it, release builds are not signed.
    val keyFile = rootProject.file("keys/keystore.properties")
    val keys = Properties().apply { if (keyFile.exists()) keyFile.inputStream().use { load(it) } }
    signingConfigs {
        if (keyFile.exists()) {
            create("release") {
                storeFile = rootProject.file(keys.getProperty("storeFile"))
                storePassword = keys.getProperty("storePassword")
                keyAlias = keys.getProperty("keyAlias")
                keyPassword = keys.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            signingConfig = signingConfigs.findByName("release")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        compose = true
    }
}

dependencies {
    // Compose 1.11. Compose 1.12 needs compileSdk 37, which AGP 9.1 does not support.
    implementation(platform("androidx.compose:compose-bom:2026.06.01"))
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.activity:activity-compose:1.13.0")
    implementation("androidx.core:core-ktx:1.17.0")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.10.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.2")
    // MapLibre Native (BSD-2). The OpenGL ES build runs on every device and on the emulator.
    implementation("org.maplibre.gl:android-sdk-opengl:13.7.1")
    // Haze (Apache 2.0): the glass blur of the panels over the map.
    implementation("dev.chrisbanes.haze:haze:1.6.10")

    testImplementation("junit:junit:4.13.2")
    // Android's org.json is a stub in JVM tests. This is the real one (public domain).
    testImplementation("org.json:json:20250517")
}
