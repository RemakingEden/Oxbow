import java.io.File

plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
}

val releaseKeystorePath = System.getenv("ARTA_RELEASE_KEYSTORE")
val releaseKeyAlias = System.getenv("ARTA_RELEASE_KEY_ALIAS")
val releaseKeyPassword = System.getenv("ARTA_RELEASE_KEY_PASSWORD")
val releaseStorePassword = System.getenv("ARTA_RELEASE_STORE_PASSWORD")
val featureKeystorePath = System.getenv("ARTA_FEATURE_KEYSTORE")
val featureKeyAlias = System.getenv("ARTA_FEATURE_KEY_ALIAS")
val featureKeyPassword = System.getenv("ARTA_FEATURE_KEY_PASSWORD")
val featureStorePassword = System.getenv("ARTA_FEATURE_STORE_PASSWORD")
val featureId = System.getenv("ARTA_FEATURE_ID")
if (featureId != null && !Regex("^(local|pr[1-9][0-9]*(run[1-9][0-9]*attempt[1-9][0-9]*)?)$").matches(featureId)) {
    error("ARTA_FEATURE_ID must be local, prNUMBER, or prNUMBERrunNUMBERattemptNUMBER")
}
val hasReleaseSigning = listOf(
    releaseKeystorePath,
    releaseKeyAlias,
    releaseKeyPassword,
    releaseStorePassword,
).all { !it.isNullOrBlank() }
val hasFeatureSigning = listOf(
    featureKeystorePath,
    featureKeyAlias,
    featureKeyPassword,
    featureStorePassword,
).all { !it.isNullOrBlank() }

if (!hasReleaseSigning && listOf(
        releaseKeystorePath,
        releaseKeyAlias,
        releaseKeyPassword,
        releaseStorePassword,
    ).any { !it.isNullOrBlank() }
) {
    error("Set all four ARTA_RELEASE_* signing variables or none of them")
}
if (!hasFeatureSigning && listOf(
        featureKeystorePath,
        featureKeyAlias,
        featureKeyPassword,
        featureStorePassword,
    ).any { !it.isNullOrBlank() }
) {
    error("Set all four ARTA_FEATURE_* signing variables or none of them")
}

android {
    namespace = "com.oxbowapp.oxbow"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.oxbowapp.oxbow"
        minSdk = 24
        targetSdk = 36
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        manifestPlaceholders["appLabel"] = if (featureId == null) "Oxbow" else "Oxbow feature"
    }

    signingConfigs {
        if (hasFeatureSigning) {
            create("artaFeature") {
                storeFile = File(featureKeystorePath!!)
                storePassword = featureStorePassword
                keyAlias = featureKeyAlias
                keyPassword = featureKeyPassword
            }
        }
        if (hasReleaseSigning) {
            create("artaRelease") {
                storeFile = File(releaseKeystorePath!!)
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }

    buildTypes {
        debug {
            if (featureId != null) {
                applicationIdSuffix = ".feature.$featureId"
            }
        }
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            if (featureId != null) {
                applicationIdSuffix = ".feature.$featureId"
            }
            signingConfig = signingConfigs.getByName(
                when {
                    featureId != null && hasFeatureSigning -> "artaFeature"
                    featureId != null -> "debug"
                    hasReleaseSigning -> "artaRelease"
                    else -> "debug"
                },
            )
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
