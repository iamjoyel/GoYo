import java.util.Properties
import java.io.FileInputStream

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
    // Push: turns google-services.json into the Firebase config resources.
    // That file is committed on purpose -- it names the Firebase project and
    // holds no secret (the key is restricted to this app), and CI builds need
    // it. Sign-in is unaffected: auth_config.dart passes its client ids
    // explicitly, so the default_web_client_id this generates is never read.
    id("com.google.gms.google-services")
}

// Release signing credentials live in android/key.properties, which is
// gitignored — the keystore and its passwords must never be committed. When
// the file is absent (CI, a fresh clone, any contributor) the release build
// falls back to debug signing so `flutter build apk --debug` and local
// release testing still work; only a machine holding key.properties can
// produce an upload-signed artifact.
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
val hasReleaseSigning = keystorePropertiesFile.exists()
if (hasReleaseSigning) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

android {
    namespace = "com.goyonders.goyo"
    // Pinned above flutter.compileSdkVersion (36) because flutter_secure_storage
    // compiles against 37; building it against a lower SDK than it targets is
    // what the Gradle warning is about, and risks missing-API crashes at
    // runtime. compileSdk only affects what we compile against — targetSdk
    // (36, in defaultConfig) is what governs runtime behaviour on device.
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        // Store identity — permanent once published to Google Play. Must match
        // the package name on the Android OAuth client in Google Cloud Console.
        applicationId = "com.goyonders.goyo"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
                storeFile = file(keystoreProperties["storeFile"] as String)
                storePassword = keystoreProperties["storePassword"] as String
            }
        }
    }

    buildTypes {
        release {
            // Google Play rejects debug-signed uploads. With key.properties
            // present this is the real upload key; without it, debug signing
            // keeps local release builds runnable (they just can't be shipped).
            signingConfig = if (hasReleaseSigning) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }
}

flutter {
    source = "../.."
}
