plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "com.ghaggai.decideforme"
    compileSdk = 36

    defaultConfig {
        applicationId = "com.ghaggai.decideforme"
        minSdk = 24
        targetSdk = 36
        versionCode = 1
        versionName = "1.0"
        manifestPlaceholders["admobAppId"] = providers.gradleProperty("ADMOB_APP_ID").get()
        buildConfigField("long", "CHECKIN_DELAY_MS", "1800000L")
        buildConfigField("String", "REWARDED_ID", "\"${providers.gradleProperty("ADMOB_REWARDED_ID").get()}\"")
        buildConfigField("String", "BANNER_ID", "\"${providers.gradleProperty("ADMOB_BANNER_ID").get()}\"")
    }

    buildFeatures { buildConfig = true }

    buildTypes {
        // Test builds ask "did you do it?" after 20 seconds so it can be tried quickly.
        debug { buildConfigField("long", "CHECKIN_DELAY_MS", "20000L") }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

kotlin { jvmToolchain(17) }

dependencies {
    implementation("androidx.core:core-ktx:1.16.0")
    implementation("com.google.android.gms:play-services-ads:25.5.0")
    implementation("com.google.android.ump:user-messaging-platform:4.0.0")
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20240303")
}
