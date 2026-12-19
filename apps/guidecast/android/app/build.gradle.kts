plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.kieranmchall.guidecast"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    defaultConfig {
        applicationId = "com.kieranmchall.guidecast"
        minSdk = 25
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }
    // Reject unguarded platform calls above the TV minimum in release builds.
    lint {
        fatal += "NewApi"
    }
    // Every variant is unsigned. No developer or CI signing identity.
    buildTypes.configureEach {
        signingConfig = null
    }
}

flutter {
    source = "../.."
    target = "lib/main_android.dart"
}
