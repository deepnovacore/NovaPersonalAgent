group = "com.nova.nova_local_ai"
version = "0.1.0"
plugins {
    id("com.android.library")
    id("org.jetbrains.kotlin.android")
}
android {
    namespace = "com.nova.nova_local_ai"
    compileSdk = 36
    // The on-device LLM (src/main/cpp): llama.cpp for 64-bit Arm phones only, as the app ships.
    ndkVersion = "28.2.13676358"
    defaultConfig {
        minSdk = 24
        ndk { abiFilters += "arm64-v8a" }
        consumerProguardFiles("consumer-rules.pro")
        externalNativeBuild {
            cmake {
                arguments += listOf("-DANDROID_STL=c++_shared", "-DCMAKE_BUILD_TYPE=Release")
                // A local llama.cpp checkout instead of the pinned download (same release), for offline builds.
                providers.gradleProperty("novaLlamaCppSource").orNull?.let { arguments += "-DFETCHCONTENT_SOURCE_DIR_LLAMA_CPP=$it" }
            }
        }
    }
    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
            version = "3.22.1"
            // The CMake/Ninja staging directory (default `.cxx` in this checkout); give each concurrent build its
            // own, outside the checkout, so they never share objects or Ninja state.
            providers.gradleProperty("novaNativeBuildDir").orNull?.let { buildStagingDirectory = file(it) }
        }
    }
    // ggml-opencl links against a libOpenCL.so built only for linking; the phone's own driver library
    // (declared in the manifest) must be the one loaded, so the stub is never packaged.
    packaging {
        jniLibs {
            excludes += "**/libOpenCL.so"
        }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    sourceSets {
        getByName("main").java.srcDirs("src/main/kotlin")
        getByName("test").java.srcDirs("src/test/kotlin")
    }
}
kotlin { compilerOptions { jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17 } }
dependencies {
    // Streaming bzip2 + tar (ustar, GNU long names, pax) for sherpa-onnx model archives.
    implementation("org.apache.commons:commons-compress:1.28.0")
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20250107")
}
tasks.withType<Test>().configureEach {
    val testHome = layout.buildDirectory.dir("test-home").get().asFile
    systemProperty("user.home", testHome.absolutePath)
    doFirst { testHome.mkdirs() }
}
