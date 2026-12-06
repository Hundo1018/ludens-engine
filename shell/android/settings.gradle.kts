// Android shell (docs/native-shell.md): GameActivity + the wasm2c host. Built by scripts/android_apk.py, which writes
// the C (build/w2c/gpu), fetches the SDK, Gradle and wgpu-native, and passes their paths as Gradle properties.
pluginManagement {
    repositories {
        google()
        mavenCentral()
    }
}
dependencyResolutionManagement {
    repositories {
        google()
        mavenCentral()
    }
}
rootProject.name = "ludens"
include(":app")
