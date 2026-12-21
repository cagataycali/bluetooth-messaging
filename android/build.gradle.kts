// The versions of the plugins come from settings.gradle.kts of the build that includes this module.
plugins {
    id("com.android.library")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "technology.tiny.bluetoothmessaging"
    compileSdk = 35
    defaultConfig {
        minSdk = 29
        consumerProguardFiles("consumer-rules.pro")
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        ndk { abiFilters += listOf("arm64-v8a", "armeabi-v7a", "x86_64") }
    }
    // -PskipNative: the unit tests below do not need the NDK.
    if (!project.hasProperty("skipNative")) {
        ndkVersion = "28.2.13676358"
        externalNativeBuild { ndkBuild { path = file("src/main/jni/Android.mk") } }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
    // Otherwise the tests on a phone would target SDK 29, where scanning needs the location permission.
    testOptions { targetSdk = 35 }
}

dependencies {
    api("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")
    testImplementation("junit:junit:4.13.2")
    androidTestImplementation("androidx.test:runner:1.6.2")
    androidTestImplementation("junit:junit:4.13.2")
}

// Unit tests run on this computer against the same C code, built with the system compiler.
val hostLibrary = layout.buildDirectory.dir("host")
val buildHostLibrary by tasks.registering(Exec::class) {
    val core = file("../core/src")
    val sources = fileTree(core) { include("btm*.c", "monocypher/*.c") }
    val glue = file("src/main/jni/btm_jni.c")
    val mac = System.getProperty("os.name").startsWith("Mac")
    val out = hostLibrary.get().file(System.mapLibraryName("btm_jni")).asFile
    val jdk = File(System.getProperty("java.home"), "include")
    inputs.files(sources, glue, "../core/include/btm.h")
    outputs.file(out)
    doFirst { out.parentFile.mkdirs() }
    commandLine(listOf("cc", "-std=gnu99", "-O2", "-fPIC", "-shared", "-I$jdk", "-I$jdk/${if (mac) "darwin" else "linux"}",
        "-o", out.path, glue.path) + sources.files.map { it.path } + "-lm")
}
tasks.withType<Test>().configureEach {
    dependsOn(buildHostLibrary)
    systemProperty("java.library.path", hostLibrary.get().asFile.path)
    inputs.dir(hostLibrary) // so that a change in the C code runs the tests again
}
