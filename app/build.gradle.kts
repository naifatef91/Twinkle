import java.io.File
import java.security.MessageDigest
import java.util.Properties

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.kotlin.serialization)
}

// Upload key for Play: keystore/keystore.properties (never committed; see docs/play-listing.md).
val keystoreProps = Properties().apply {
    val f = rootProject.file("keystore/keystore.properties")
    if (f.exists()) f.inputStream().use { load(it) }
}
val hasUploadKey = keystoreProps.getProperty("storeFile") != null

// Where the website build is published. Override with -PupdateSite=https://… if the site moves.
val updateSite = (project.findProperty("updateSite") ?: "https://twinkle.msnit-international.com").toString().trimEnd('/')

android {
    namespace = "app.twinkle"
    compileSdk = 36

    defaultConfig {
        applicationId = "app.twinkle"
        minSdk = 29
        targetSdk = 36
        versionCode = 4
        versionName = "1.2.0"
        // Ships the phone-to-phone cable and multi-receiver broadcast to everyone when true. Override with -PshipExperimental=true.
        buildConfigField("boolean", "EXPERIMENTAL_DEFAULT", (project.findProperty("shipExperimental") ?: "false").toString())
    }

    // play:   the Google Play build (app.twinkle). Upload with ./gradlew :app:bundlePlayRelease
    // direct: an APK shared outside Play (website, Drive, Telegram). Its own package, app.twinkle.direct, so it
    //         never collides with the Play install's signature or updates; no Google Play libraries are linked.
    //         Build with ./gradlew :app:assembleDirectRelease
    flavorDimensions += "store"
    productFlavors {
        create("play") {
            dimension = "store"
            buildConfigField("boolean", "PLAY_UPDATES", "true")
            buildConfigField("String", "UPDATE_MANIFEST_URL", "\"\"")
        }
        create("direct") {
            dimension = "store"
            applicationIdSuffix = ".direct"
            versionNameSuffix = "-direct"
            buildConfigField("boolean", "PLAY_UPDATES", "false")
            // The website build looks here for new versions (see UpdateManifest); upload version.json there.
            buildConfigField("String", "UPDATE_MANIFEST_URL", "\"$updateSite/version.json\"")
        }
    }

    signingConfigs {
        if (hasUploadKey) {
            create("upload") {
                storeFile = rootProject.file(keystoreProps.getProperty("storeFile"))
                storePassword = keystoreProps.getProperty("storePassword")
                keyAlias = keystoreProps.getProperty("keyAlias")
                keyPassword = keystoreProps.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            if (hasUploadKey) signingConfig = signingConfigs.getByName("upload")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = "17"
    }

    testOptions {
        unitTests.isReturnDefaultValues = true
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    packaging {
        resources.excludes += "/META-INF/{AL2.0,LGPL2.1}"
    }
}

dependencies {
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.activity.compose)
    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.compose.ui.tooling.preview)
    implementation(libs.androidx.compose.material3)
    implementation(libs.androidx.navigation.compose)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(libs.androidx.lifecycle.service)
    implementation(libs.kotlinx.coroutines.android)
    implementation(libs.kotlinx.serialization.json)
    implementation(libs.zxing.core)
    implementation(libs.zxing.embedded)
    "playImplementation"(libs.play.app.update)
    debugImplementation(libs.androidx.compose.ui.tooling)
    testImplementation(libs.junit)
}

// Website release: builds the direct APK, names it Twinkle-<version>-direct.apk in dist/, and writes dist/version.json
// with its SHA-256. Upload both: version.json to $updateSite/version.json, the APK to $updateSite/downloads/.
// Release notes come from release-notes.json at the project root ({"ar": "…", "en": "…"}, UTF-8): text passed on
// the Windows command line loses Arabic marks. -PupdateNotesAr / -PupdateNotesEn still override it.
val directVersionName = android.defaultConfig.versionName!!
val directVersionCode = android.defaultConfig.versionCode!!
val notesFile = rootProject.layout.projectDirectory.file("release-notes.json").asFile
@Suppress("UNCHECKED_CAST")
val notesFromFile: Map<String, String> =
    if (notesFile.isFile) (groovy.json.JsonSlurper().parse(notesFile, "UTF-8") as Map<String, Any?>).mapValues { it.value?.toString() ?: "" } else emptyMap()
val updateNotesAr = (project.findProperty("updateNotesAr") ?: notesFromFile["ar"] ?: "").toString()
val updateNotesEn = (project.findProperty("updateNotesEn") ?: notesFromFile["en"] ?: "").toString()
val updateNotesFr = (project.findProperty("updateNotesFr") ?: notesFromFile["fr"] ?: "").toString()
tasks.register("directUpdateManifest") {
    group = "distribution"
    description = "Builds the website APK and writes dist/version.json for the in-app update check."
    dependsOn("assembleDirectRelease")
    val outDir = rootProject.layout.projectDirectory.dir("dist").asFile
    val apkDir = layout.buildDirectory.dir("outputs/apk/direct/release")
    doLast {
        val apk = apkDir.get().asFile.listFiles { f -> f.name.endsWith(".apk") }?.singleOrNull()
            ?: error("expected one APK in ${apkDir.get().asFile}")
        val name = "Twinkle-$directVersionName-direct.apk"
        outDir.mkdirs()
        val target = File(outDir, name)
        apk.copyTo(target, overwrite = true)
        val sha = MessageDigest.getInstance("SHA-256").digest(target.readBytes()).joinToString("") { "%02x".format(it) }
        val manifest = linkedMapOf(
            "versionCode" to directVersionCode,
            "versionName" to directVersionName,
            "apk" to "$updateSite/downloads/$name",
            "sha256" to sha,
            "page" to "$updateSite/ar/download",
            "notes" to linkedMapOf("ar" to updateNotesAr, "en" to updateNotesEn, "fr" to updateNotesFr),
        )
        // Arabic written as is (not \u escapes), so the file stays readable and editable.
        val gen = groovy.json.JsonGenerator.Options().disableUnicodeEscaping().build()
        fun obj(m: Map<String, Any?>, indent: String): String = m.entries.joinToString(",\n", "{\n", "\n$indent}") { (k, v) ->
            "$indent  ${gen.toJson(k)}: " + (if (v is Map<*, *>) @Suppress("UNCHECKED_CAST") obj(v as Map<String, Any?>, "$indent  ") else gen.toJson(v))
        }
        File(outDir, "version.json").writeText(obj(manifest, "") + "\n", Charsets.UTF_8)
        logger.lifecycle("Wrote ${target.name} and version.json to $outDir")
    }
}
