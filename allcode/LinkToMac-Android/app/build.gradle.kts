import java.io.File
import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("com.google.gms.google-services")
}

// Release signing lives outside version control (keystore/keystore.properties or env vars in CI).
// Falls back to the debug key only when absent so clean checkouts still build.
val keystoreProperties = Properties().apply {
    val f = rootProject.file("keystore/keystore.properties")
    if (f.exists()) load(FileInputStream(f))
}

val envKeystorePath = System.getenv("ANDROID_KEYSTORE_PATH")
val hasReleaseSigning = keystoreProperties.isNotEmpty() || !envKeystorePath.isNullOrBlank()

android {
    namespace = "com.linktomac.android"
    compileSdk = 36

    defaultConfig {
        applicationId = "com.linktomac.android"
        minSdk = 29
        targetSdk = 36
        versionCode = 168
        versionName = "1.65"
    }

    flavorDimensions += "dist"
    productFlavors {
        create("companion") {
            dimension = "dist"
            buildConfigField("boolean", "IS_FULL_FLAVOR", "false")
            buildConfigField("boolean", "ENABLE_ALL_FILES", "false")
            buildConfigField("boolean", "ENABLE_RESTRICTED_SMS_CALL_LOG", "false")
            buildConfigField("String", "FLAVOR_LABEL", "\"companion\"")
        }
        create("full") {
            dimension = "dist"
            buildConfigField("boolean", "IS_FULL_FLAVOR", "true")
            buildConfigField("boolean", "ENABLE_ALL_FILES", "true")
            buildConfigField("boolean", "ENABLE_RESTRICTED_SMS_CALL_LOG", "true")
            buildConfigField("String", "FLAVOR_LABEL", "\"full\"")
        }
    }

    signingConfigs {
        create("release") {
            enableV1Signing = true
            enableV2Signing = true
            enableV3Signing = true
            if (keystoreProperties.isNotEmpty()) {
                val rawPath = keystoreProperties["storeFile"] as String
                val f = File(rawPath)
                storeFile = if (f.isAbsolute) f else rootProject.file(rawPath)
                storePassword = keystoreProperties["storePassword"] as String
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
            } else if (!envKeystorePath.isNullOrBlank()) {
                storeFile = File(envKeystorePath)
                storePassword = System.getenv("ANDROID_KEYSTORE_PASSWORD")
                keyAlias = System.getenv("ANDROID_KEY_ALIAS")
                keyPassword = System.getenv("ANDROID_KEY_PASSWORD")
            }
        }
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }
    buildTypes {
        release {
            isMinifyEnabled = false
            if (!hasReleaseSigning && System.getenv("CI") == "true") {
                throw GradleException("Release signing keystore is required in CI builds.")
            }
            signingConfig = if (hasReleaseSigning)
                signingConfigs.getByName("release")
            else signingConfigs.getByName("debug")
        }
    }
    composeOptions {
        kotlinCompilerExtensionVersion = "1.5.10"
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions {
        jvmTarget = "17"
    }
}

dependencies {
    implementation("androidx.core:core-ktx:1.12.0")
    implementation("androidx.activity:activity-compose:1.8.2")
    implementation(platform("androidx.compose:compose-bom:2024.02.01"))
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.ui:ui-tooling-preview")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.7.3")
    // ZXing QR Scanner for 1-tap QR code pairing
    implementation("com.journeyapps:zxing-android-embedded:4.3.0")

    // Firebase Auth & Cloud Firestore sync for cross-network remote discovery
    implementation("com.google.firebase:firebase-auth-ktx:22.3.0")
    implementation("com.google.firebase:firebase-firestore-ktx:24.10.0")
    implementation("com.google.android.gms:play-services-auth:20.7.0")

    testImplementation("junit:junit:4.13.2")
    testImplementation("org.jetbrains.kotlinx:kotlinx-coroutines-test:1.7.3")
    testImplementation("org.mockito:mockito-core:5.8.0")
    testImplementation("org.mockito.kotlin:mockito-kotlin:5.2.1")
}
