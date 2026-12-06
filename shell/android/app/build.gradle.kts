plugins {
    id("com.android.application")
}

// Set by scripts/android_apk.py: the wasm2c output, its runtime, the headers, and wgpu-native per ABI.
fun prop(name: String): String = providers.gradleProperty(name).get()

android {
    namespace = "dev.ludens.shell"
    compileSdk = 36
    ndkVersion = prop("ludens.ndkVersion")
    defaultConfig {
        applicationId = "dev.ludens.shell"
        minSdk = 26
        targetSdk = 36
        versionCode = 1
        versionName = "0.1"
        ndk { abiFilters += listOf("arm64-v8a", "x86_64") }
        externalNativeBuild {
            cmake {
                arguments += listOf(
                    "-DANDROID_STL=c++_static",
                    "-DLUDENS_W2C=${prop("ludens.w2c")}",
                    "-DLUDENS_WABT=${prop("ludens.wabt")}",
                    "-DLUDENS_NATIVE=${prop("ludens.native")}",
                    "-DLUDENS_WGPU_INCLUDE=${prop("ludens.wgpuInclude")}",
                    "-DLUDENS_WGPU_LIBS=${prop("ludens.wgpuLibs")}",
                )
            }
        }
    }
    externalNativeBuild {
        cmake { path = file("src/main/cpp/CMakeLists.txt") }
    }
    sourceSets["main"].jniLibs.directories.add(prop("ludens.wgpuLibs"))
    buildFeatures { prefab = true }
}

dependencies {
    implementation("androidx.games:games-activity:4.4.2")
    implementation("androidx.appcompat:appcompat:1.7.1")
}
