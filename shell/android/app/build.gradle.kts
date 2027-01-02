plugins {
    id("com.android.application")
}

// Set by scripts/android_apk.py: the wasm2c output, its runtime, the headers, wgpu-native per ABI, the assets.
fun prop(name: String): String = providers.gradleProperty(name).get()
fun propOr(name: String, default: String): String = providers.gradleProperty(name).getOrElse(default)

// The upload key for a release bundle (scripts/android_apk.py --aab): the keystore path and alias as properties, the
// passwords only from the environment so they stay out of command lines and logs.
val uploadStore = providers.gradleProperty("ludens.uploadStore").orNull
val bundletool: Configuration by configurations.creating

// Run-time permissions the game uses (ludens.permissions, comma-separated; android_apk.py --permissions). A permission
// that is not declared is not asked for: NotifyHost / LocationHost answer `not declared`, and Play's data-safety form
// stays shorter. The manifest is copied with the lines at the `ludens:permissions` marker.
val permissionLines = mapOf(
    "location" to listOf("android.permission.ACCESS_COARSE_LOCATION"),
    "location_precise" to listOf("android.permission.ACCESS_COARSE_LOCATION", "android.permission.ACCESS_FINE_LOCATION"),
    "notifications" to listOf("android.permission.POST_NOTIFICATIONS"),
)
val wantedPermissions = propOr("ludens.permissions", "").split(",").map { it.trim() }.filter { it.isNotEmpty() }
    .flatMap { permissionLines[it] ?: throw GradleException("ludens.permissions: unknown '$it' (${permissionLines.keys})") }
    .distinct()
val generatedManifest = layout.buildDirectory.file("generated/ludens/AndroidManifest.xml").get().asFile
run {
    val src = file("src/main/AndroidManifest.xml").readText()
    val marker = "    <!-- ludens:permissions"
    check(src.contains(marker)) { "AndroidManifest.xml lost its ludens:permissions marker" }
    val lines = wantedPermissions.joinToString("") { "    <uses-permission android:name=\"$it\" />\n" }
    val out = src.replace(marker, lines + marker)
    generatedManifest.parentFile.mkdirs()
    if (!generatedManifest.isFile || generatedManifest.readText() != out) generatedManifest.writeText(out)
}

android {
    namespace = "dev.ludens.shell"
    compileSdk = 36
    ndkVersion = prop("ludens.ndkVersion")
    defaultConfig {
        applicationId = "dev.ludens.shell"
        minSdk = 26
        targetSdk = 36
        versionCode = propOr("ludens.versionCode", "1").toInt()
        versionName = propOr("ludens.versionName", "0.1")
        // AdMob's app id (AdsHost.java). Google's test app id unless the game's own is given.
        manifestPlaceholders["admobAppId"] = propOr("ludens.admobAppId", "ca-app-pub-3940256099942544~3347511713")
        // Play Games Services' project id (Games.java), from the Play Console. Empty: Play Games is not started.
        resValue("string", "game_services_project_id", propOr("ludens.gamesAppId", ""))
        manifestPlaceholders["playGamesEnabled"] = propOr("ludens.gamesAppId", "").isNotEmpty().toString()
        // The telemetry collector (#147, Collector.java): an https URL, or empty for none (the game then never asks for
        // consent). A launch extra ludens_collector takes its place for one run.
        manifestPlaceholders["collectorUrl"] = propOr("ludens.collector", "")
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
                    "-DLUDENS_BUILD_ID=${propOr("ludens.buildId", "unknown")}",
                )
            }
        }
    }
    externalNativeBuild {
        cmake { path = file("src/main/cpp/CMakeLists.txt") }
    }
    signingConfigs {
        if (uploadStore != null) {
            create("upload") {
                storeFile = file(uploadStore)
                storePassword = System.getenv("LUDENS_UPLOAD_STORE_PASSWORD")
                keyAlias = propOr("ludens.uploadAlias", "upload")
                keyPassword = System.getenv("LUDENS_UPLOAD_KEY_PASSWORD") ?: System.getenv("LUDENS_UPLOAD_STORE_PASSWORD")
            }
        }
    }
    buildTypes {
        release {
            // R8 shrinks the Java side; proguard-rules.pro keeps what the native code calls by name.
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            if (uploadStore != null) signingConfig = signingConfigs.getByName("upload")
        }
    }
    sourceSets["main"].manifest.srcFile(generatedManifest) // src/main/AndroidManifest.xml plus ludens.permissions
    sourceSets["main"].jniLibs.directories.add(prop("ludens.wgpuLibs"))
    sourceSets["main"].assets.directories.add(prop("ludens.assets")) // font and sounds, staged by android_apk.py
    // long music is read in pieces while it plays (#142): a compressed entry would be unpacked from its start for each
    androidResources.noCompress += listOf("mp3", "flac")
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    buildFeatures {
        prefab = true
        resValues = true // game_services_project_id (Play Games)
    }
}

dependencies {
    bundletool("com.android.tools.build:bundletool:1.18.3") // the AAB checks and APK sets of android_apk.py --aab
    // bundletool 1.18.3's pom leaves out the Kotlin runtime that its shaded ddmlib needs for install-apks
    // (NoClassDefFoundError kotlin/jvm/internal/Intrinsics as soon as a device is attached).
    bundletool("org.jetbrains.kotlin:kotlin-stdlib:2.2.10")
    implementation("androidx.games:games-activity:4.4.2")
    implementation("androidx.appcompat:appcompat:1.7.1")
    implementation("com.android.billingclient:billing:9.1.0") // Billing.java
    implementation("com.google.android.gms:play-services-ads:25.5.0") // AdsHost.java
    implementation("com.google.android.ump:user-messaging-platform:4.0.0") // consent before ads (AdsHost.java)
    implementation("com.google.android.gms:play-services-games-v2:22.1.0") // Games.java
    implementation("com.google.android.play:review:2.0.2") // ReviewHost.java
}

// `gradle :app:bundletool -Pludens.bundletoolArgs="validate --bundle=..."` (space-separated, no spaces inside an argument).
tasks.register<JavaExec>("bundletool") {
    classpath = bundletool
    mainClass.set("com.android.tools.build.bundletool.BundleToolMain")
    args = propOr("ludens.bundletoolArgs", "version").split(" ")
}

// `gradle :app:ludensDeps -Pludens.depsOut=FILE`: the release runtime classpath as "DEP group:name:version" lines, which
// scripts/third_party.py turns into the APK's THIRD_PARTY_NOTICES.txt (licenses and the notices inside the AARs).
tasks.register("ludensDeps") {
    val cfg = configurations.named("releaseRuntimeClasspath")
    val out = propOr("ludens.depsOut", "")
    doLast {
        val lines = cfg.get().incoming.resolutionResult.allComponents.map { "DEP " + it.moduleVersion }.sorted()
        if (out.isEmpty()) lines.forEach { println(it) } else file(out).writeText(lines.joinToString("\n") + "\n")
    }
}
