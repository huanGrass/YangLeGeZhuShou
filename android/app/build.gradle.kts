import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Keep the keystore and passwords outside the checkout. Other developers
// can build debug APKs without access to the publisher's signing files.
fun readProperties(file: File) = Properties().apply {
    file.reader(Charsets.UTF_8).use { load(it) }
}
// The 1.x key may still be configured on this machine. Never use it for 2.x.
val signingPath = providers.environmentVariable("TILE2_SIGNING_PROPERTIES").orNull
    ?: readProperties(rootProject.file("local.properties")).getProperty("tile2.signingProperties")
val releaseKeys = signingPath?.let { readProperties(rootProject.file(it)) }

android {
    namespace = "dev.huangrass.tile_snapshot"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    externalNativeBuild {
        cmake {
            path = file("../../native/CMakeLists.txt")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "dev.huangrass.yanglegezhushou2"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        releaseKeys?.let { keys ->
            create("release") {
                fun required(name: String): String = keys.getProperty(name)?.takeIf { it.isNotBlank() }
                    ?: error("Missing Android signing property: $name")
                storeFile = rootProject.file(required("storeFile"))
                storePassword = required("storePassword")
                keyAlias = required("keyAlias")
                keyPassword = required("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("release")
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

