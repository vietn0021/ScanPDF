import java.io.FileInputStream
import java.net.URI
import java.security.MessageDigest
import java.util.HexFormat
import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val releasePropertiesFile = rootProject.file("key.properties")
val releaseProperties = Properties()
if (releasePropertiesFile.isFile) {
    FileInputStream(releasePropertiesFile).use { releaseProperties.load(it) }
}

// Bundle the pinned PDFium binaries during the build. Gradle extracts regular
// files so Windows builds do not require symbolic-link privileges.
val pdfiumBuild = "8138"
val targetPlatforms = providers.gradleProperty("target-platform")
    .orElse("android-arm,android-arm64,android-x64").get().split(",").toSet()
val abiTargets = mapOf(
    "armeabi-v7a" to "android-arm",
    "arm64-v8a" to "android-arm64",
    "x86_64" to "android-x64",
)
val pdfiumArchives = mapOf(
    "armeabi-v7a" to ("arm" to "ee004a2ced1b321b7d9875f71ef9470692d00155b86262312b8c4c1b787c2124"),
    "arm64-v8a" to ("arm64" to "fc73c8020d7204e52f7a9d8153489b3cac2e9c5dc5d70d3a37a976a7398c1a86"),
    "x86_64" to ("x64" to "cf71ceb527d72a64b3e8bf36e9b15b326984f56d33bb8b74350a92ab8706ba87"),
).filterKeys { abiTargets.getValue(it) in targetPlatforms }
check(pdfiumArchives.isNotEmpty()) { "No supported Android ABI selected for PDFium" }
val pdfiumVariant = pdfiumArchives.keys.joinToString("-")
val pdfiumLibraries = layout.buildDirectory.dir("generated/pdfium/$pdfiumVariant/jniLibs")
val pdfiumLicenses = layout.buildDirectory.dir("generated/pdfium/$pdfiumVariant/assets")
val preparePdfium by tasks.registering {
    inputs.property("release", pdfiumBuild)
    inputs.property("archives", pdfiumArchives.mapValues { it.value.second })
    outputs.dirs(pdfiumLibraries, pdfiumLicenses)
    doLast {
        for ((abi, artifact) in pdfiumArchives) {
            val (suffix, hash) = artifact
            val archive = temporaryDir.resolve("pdfium-$pdfiumBuild-$suffix.tgz")
            fun matchesHash(): Boolean {
                if (!archive.isFile) return false
                val digest = MessageDigest.getInstance("SHA-256")
                archive.inputStream().use { input ->
                    val buffer = ByteArray(8192)
                    while (true) {
                        val size = input.read(buffer)
                        if (size < 0) break
                        digest.update(buffer, 0, size)
                    }
                }
                return HexFormat.of().formatHex(digest.digest()) == hash
            }
            if (!matchesHash()) {
                val base = "https://github.com/bblanchon/pdfium-binaries/releases/download"
                val connection = URI("$base/chromium%2F$pdfiumBuild/pdfium-android-$suffix.tgz")
                    .toURL().openConnection().apply {
                        connectTimeout = 30_000
                        readTimeout = 30_000
                    }
                connection.getInputStream().use { input ->
                    archive.outputStream().use { output -> input.copyTo(output) }
                }
                check(matchesHash()) { "PDFium archive checksum mismatch for $abi" }
            }
            val files = tarTree(resources.gzip(archive))
            copy {
                from(files)
                include("lib/libpdfium.so")
                into(pdfiumLibraries)
                eachFile { path = "$abi/libpdfium.so" }
                includeEmptyDirs = false
            }
            if (abi == pdfiumArchives.keys.first()) {
                copy {
                    from(files)
                    include("LICENSE*", "licenses/**")
                    into(pdfiumLicenses.map { it.dir("pdfium") })
                }
            }
            check(pdfiumLibraries.get().file("$abi/libpdfium.so").asFile.isFile)
        }
    }
}
tasks.matching { it.name == "preBuild" }.configureEach { dependsOn(preparePdfium) }

android {
    sourceSets.named("main") {
        jniLibs.srcDir(pdfiumLibraries)
        assets.srcDir(pdfiumLicenses)
    }
    namespace = "vn.scanpdf.scanpdf"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = "27.2.12479018"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_11.toString()
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "vn.scanpdf.scanpdf"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = maxOf(24, flutter.minSdkVersion)
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (releasePropertiesFile.isFile) {
            create("release") {
                keyAlias = releaseProperties.getProperty("keyAlias")
                keyPassword = releaseProperties.getProperty("keyPassword")
                storeFile = rootProject.file(requireNotNull(releaseProperties.getProperty("storeFile")))
                storePassword = releaseProperties.getProperty("storePassword")
            }
        }
    }

    buildTypes {
        release {
            // The debug key is only for internal builds.
            signingConfig = signingConfigs.findByName("release") ?: signingConfigs.getByName("debug")
        }
    }
}

dependencies {
    implementation("com.google.mlkit:text-recognition:16.0.1")
}

flutter {
    source = "../.."
}
