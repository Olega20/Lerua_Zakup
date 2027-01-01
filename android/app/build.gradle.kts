plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.olega20.leruazakup"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.olega20.leruazakup"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        manifestPlaceholders["appLabel"] = "Lerua Zakup"
    }

    buildTypes {
        debug {
            applicationIdSuffix = if (flutter.versionName.endsWith("-voicebg")) ".voicebg" else ".debug"
            manifestPlaceholders["appLabel"] = if (flutter.versionName.endsWith("-voicebg")) "Lerua Voice BG" else "Lerua Zakup — Тестовая"
        }
        release {
            signingConfig = signingConfigs.getByName("debug")
            manifestPlaceholders["appLabel"] = "Lerua Zakup"
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
