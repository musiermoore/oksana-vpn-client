import java.net.URI
import java.security.MessageDigest
import java.util.zip.ZipFile

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("dev.flutter.flutter-gradle-plugin")
}

val xrayVersion = "26.11.9"
val xrayAssets = layout.buildDirectory.dir("generated/oksana-vpn/assets")
val xrayLibrary = layout.buildDirectory.file("generated/oksana-vpn/libXray.aar")
val downloadCache = rootProject.layout.buildDirectory.dir("android-xray-download")

val prepareXray by tasks.registering {
    val artifacts = mapOf(
        "libxray-android.zip" to (
            "https://github.com/XTLS/libXray/releases/download/v$xrayVersion/libxray-android.zip" to
                "1b1aa12124a7112af983a6cea74c77f27aadc6b650acf3c5a57019619ba9fa48"
        ),
        "Xray-android-arm64-v8a.zip" to (
            "https://github.com/XTLS/Xray-core/releases/download/v$xrayVersion/Xray-android-arm64-v8a.zip" to
                "edcefc25b9b3195b11e18624c8269a969d6aabc39c6298a9a5ab29de15d46f3b"
        ),
    )
    inputs.property("artifacts", artifacts.toString())
    outputs.file(xrayLibrary)
    outputs.dir(xrayAssets)

    doLast {
        val cache = downloadCache.get().asFile.apply { mkdirs() }
        fun hash(file: File): String {
            val digest = MessageDigest.getInstance("SHA-256")
            file.inputStream().use { input ->
                val buffer = ByteArray(64 * 1024)
                while (true) {
                    val count = input.read(buffer)
                    if (count < 0) break
                    digest.update(buffer, 0, count)
                }
            }
            return digest.digest().joinToString("") { "%02x".format(it) }
        }

        artifacts.forEach { (name, source) ->
            val (url, expected) = source
            val archive = File(cache, name)
            if (!archive.exists() || hash(archive) != expected) {
                val partial = File.createTempFile("xray-", ".download", cache)
                try {
                    val connection = URI.create(url).toURL().openConnection().apply {
                        connectTimeout = 30_000
                        readTimeout = 60_000
                    }
                    connection.getInputStream().use { input ->
                        partial.outputStream().use { output -> input.copyTo(output) }
                    }
                    check(hash(partial) == expected) { "SHA-256 mismatch for $name" }
                    partial.copyTo(archive, overwrite = true)
                } finally {
                    partial.delete()
                }
            }
        }

        fun extract(archive: String, entry: String, destination: File) {
            destination.parentFile.mkdirs()
            ZipFile(File(cache, archive)).use { zip ->
                val member = checkNotNull(zip.getEntry(entry)) { "Missing $entry in $archive" }
                zip.getInputStream(member).use { input ->
                    destination.outputStream().use { output -> input.copyTo(output) }
                }
            }
        }

        extract("libxray-android.zip", "libxray-android/libXray.aar", xrayLibrary.get().asFile)
        val assets = xrayAssets.get().asFile
        for (name in listOf("geoip.dat", "geosite.dat", "LICENSE")) {
            extract("Xray-android-arm64-v8a.zip", name, File(assets, "xray/$name"))
        }
    }
}

android {
    namespace = "ru.oksana1984.oksana_vpn_desktop"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "ru.oksana1984.oksanavpn"
        minSdk = maxOf(26, flutter.minSdkVersion)
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // Stable distribution signer is required for in-place APK updates. Keep
    // private keystore material and passwords out of the repository.
    val keyStorePath = System.getenv("OKSANA_ANDROID_KEYSTORE")
    val keyStorePassword = System.getenv("OKSANA_ANDROID_KEYSTORE_PASSWORD")
    val distributionAlias = System.getenv("OKSANA_ANDROID_KEY_ALIAS")
    val distributionKeyPassword = System.getenv("OKSANA_ANDROID_KEY_PASSWORD")
    val signingValues = listOf(keyStorePath, keyStorePassword, distributionAlias, distributionKeyPassword)
    if (signingValues.any { !it.isNullOrBlank() }) {
        check(signingValues.all { !it.isNullOrBlank() }) { "Incomplete Android distribution signing configuration" }
        val distribution = signingConfigs.create("distribution") {
            storeFile = file(checkNotNull(keyStorePath))
            storePassword = keyStorePassword
            keyAlias = distributionAlias
            keyPassword = distributionKeyPassword
        }
        buildTypes.getByName("release").signingConfig = distribution
    }

    sourceSets.getByName("main").assets.srcDir(xrayAssets.get().asFile)
}

tasks.named("preBuild") {
    dependsOn(prepareXray)
}

dependencies {
    testImplementation("junit:junit:4.13.2")
    implementation(files(xrayLibrary).builtBy(prepareXray))
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
