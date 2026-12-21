import java.util.Properties

plugins {
    id("com.android.application")
    id("com.android.library") apply false
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
    id("org.jetbrains.kotlin.plugin.serialization")
}

// The key of the published app is not in the repository. Without it, the app is signed with the debug key of your computer.
val signing = File(System.getenv("MESH_SIGNING") ?: "${System.getProperty("user.home")}/.mesh-release/signing.properties")

android {
    namespace = "technology.tiny.mesh"
    compileSdk = 35
    ndkVersion = "28.2.13676358" // only to strip debug symbols; the library module compiles the C code
    defaultConfig {
        applicationId = "technology.tiny.mesh"
        minSdk = 29
        targetSdk = 35
        versionCode = 3
        versionName = "0.2.0"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        ndk { abiFilters += listOf("arm64-v8a", "armeabi-v7a", "x86_64") }
    }
    if (signing.exists() && !project.hasProperty("debugKey")) signingConfigs.create("published") {
        val p = Properties().apply { signing.inputStream().use(::load) }
        storeFile = File(signing.parentFile, p.getProperty("file"))
        storePassword = p.getProperty("password")
        keyAlias = p.getProperty("alias")
        keyPassword = p.getProperty("password")
    }
    buildTypes {
        if (project.hasProperty("smallDebug")) debug {
            isMinifyEnabled = true
            proguardFiles("small-debug.pro")
            testProguardFiles("small-debug.pro")
            packaging { dex { useLegacyPackaging = true } } // compressed
        }
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"))
            signingConfig = signingConfigs.findByName("published") ?: signingConfigs.getByName("debug")
        }
    }
    buildFeatures { compose = true; buildConfig = true }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
    packaging { resources.excludes += "/META-INF/{AL2.0,LGPL2.1}" }
}

dependencies {
    implementation(project(":bluetooth-messaging"))
    implementation(platform("androidx.compose:compose-bom:2024.12.01"))
    implementation("androidx.core:core-ktx:1.15.0")
    implementation("androidx.activity:activity-compose:1.10.1")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.8.7")
    implementation("androidx.camera:camera-camera2:1.5.0") // scanning codes, live video
    implementation("androidx.camera:camera-lifecycle:1.5.0")
    implementation("androidx.camera:camera-view:1.5.0")
    implementation("androidx.media3:media3-transformer:1.4.1") // makes videos small before sending
    implementation("androidx.media3:media3-effect:1.4.1")
    implementation("com.google.zxing:core:3.5.3") // QR codes
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.7.3")
    implementation("org.commonmark:commonmark:0.24.0")
    implementation("org.commonmark:commonmark-ext-gfm-tables:0.24.0")
    implementation("org.commonmark:commonmark-ext-gfm-strikethrough:0.24.0")
    testImplementation("junit:junit:4.13.2")
    androidTestImplementation("androidx.test:runner:1.6.2")
    androidTestImplementation("junit:junit:4.13.2")
}

// Decoding saved help calls uses the same native position codec as the library tests.
tasks.withType<Test>().configureEach {
    val hostLibrary = project(":bluetooth-messaging").layout.buildDirectory.dir("host")
    dependsOn(":bluetooth-messaging:buildHostLibrary")
    systemProperty("java.library.path", hostLibrary.get().asFile.path)
    inputs.dir(hostLibrary)
}
