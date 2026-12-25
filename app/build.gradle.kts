import java.io.File
import java.net.URI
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
// with its SHA-256. Publish the APK from the website's admin panel (Releases): the site reads the version from the APK and
// serves its own version.json, so dist/version.json is only a local record. Load release-notes.json there too.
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
// Release-notes check, run before every website release (and on its own: ./gradlew :app:checkReleaseNotes).
// Users read these notes in the app and on the site, so a typo ships to everyone. The check fails when:
//  - ar, en or fr is missing or empty, or is written in the wrong script;
//  - a language is over 500 characters (Google Play's "What's new" limit);
//  - a word appears that the app has never used before (a likely typo): check its spelling, then add it to
//    release/approved-words.txt so the check accepts it from then on;
//  - versionCode is not higher than the one the website serves now (skipped with a warning when offline).
val approvedWordsFile = rootProject.layout.projectDirectory.file("release/approved-words.txt").asFile
tasks.register("checkReleaseNotes") {
    group = "verification"
    description = "Checks release-notes.json before a website release: languages, length, unknown words, versionCode."
    inputs.files(notesFile, approvedWordsFile).optional()
    doLast {
        val problems = mutableListOf<String>()
        val notes = mapOf("ar" to updateNotesAr, "en" to updateNotesEn, "fr" to updateNotesFr)
        val arabic = Regex("[\\u0600-\\u06FF]")

        if (!notesFile.isFile) problems += "release-notes.json is missing at the project root"
        for ((lang, text) in notes) {
            when {
                text.isBlank() -> problems += "$lang: notes are empty"
                lang == "ar" && !arabic.containsMatchIn(text) -> problems += "ar: notes contain no Arabic"
                lang != "ar" && arabic.containsMatchIn(text) -> problems += "$lang: notes contain Arabic letters"
            }
            if (text.length > 500) problems += "$lang: ${text.length} characters, Google Play allows 500"
        }

        // Words the app already uses: every string resource, the docs (spec, store listing, policy), and words approved before.
        fun normalize(w: String): String = w.lowercase()
            .replace(Regex("[\\u064B-\\u065F\\u0670\\u0640]"), "") // Arabic marks and tatweel
            .replace(Regex("[أإآ]"), "ا").replace('ى', 'ي').replace('ة', 'ه')
        val arPrefixes = listOf("وبال", "وال", "بال", "فال", "كال", "لل", "ال", "و", "ف", "ب", "ل", "ك", "س")
        val latinSuffixes = listOf("ements", "ement", "ments", "ment", "ings", "ing", "ies", "ied", "ées", "és", "ée", "es", "ed", "ly", "er", "ez", "ent", "s", "x", "e", "é")
        val arSuffixes = listOf("هما", "كما", "ها", "هم", "كم", "نا", "ات", "ون", "ين", "ان", "ه", "ي", "ك", "ا")
        fun forms(word: String): Set<String> {
            val w = normalize(word)
            if (!arabic.containsMatchIn(w)) {
                // English and French: also try the word without a common ending (plural, tense, -ly …).
                val out = mutableSetOf(w)
                for (s in latinSuffixes) if (w.endsWith(s) && w.length - s.length >= 3) out += w.removeSuffix(s)
                return out
            }
            val out = mutableSetOf(w)
            for (p in arPrefixes) if (w.startsWith(p) && w.length - p.length >= 2) out += w.removePrefix(p)
            for (base in out.toList()) for (s in arSuffixes) if (base.endsWith(s) && base.length - s.length >= 2) out += base.removeSuffix(s)
            return out
        }
        val wordRegex = Regex("[\\p{L}\\u064B-\\u065F\\u0670\\u0640]+")
        fun words(text: String) = wordRegex.findAll(text).map { it.value }.filter { it.length >= 2 }
        val sources = fileTree("src") { include("*/res/values*/strings*.xml") }.files +
            rootProject.fileTree("docs") { include("**/*.md", "**/*.html", "**/*.txt") }.files +
            listOfNotNull(approvedWordsFile.takeIf { it.isFile })
        val known = sources.flatMap { f ->
            // Skip comment lines in the approved list; drop XML tags and escapes so "\n" or "<b>" never count as words.
            val text = f.readLines(Charsets.UTF_8).filterNot { f == approvedWordsFile && it.trimStart().startsWith("#") }.joinToString("\n")
            words(text.replace(Regex("<[^>]+>"), " ").replace(Regex("\\\\[nt'\"]"), " ")).toList()
        }.flatMap { forms(it) }.toSet()
        for ((lang, text) in notes) {
            val unknown = words(text).filter { w -> forms(w).none { it in known } }.distinct().toList()
            if (unknown.isNotEmpty()) problems += "$lang: words never used in the app before, check their spelling: " +
                unknown.joinToString("، ") + "\n    If they are correct, add them to release/approved-words.txt (one per line)."
        }

        // versionCode must go up, or the app on users' phones never sees the update.
        try {
            val conn = URI("$updateSite/version.json").toURL().openConnection()
            conn.connectTimeout = 5000
            conn.readTimeout = 5000
            val live = (groovy.json.JsonSlurper().parse(conn.getInputStream(), "UTF-8") as Map<*, *>)["versionCode"]?.toString()?.toIntOrNull()
            if (live != null && directVersionCode <= live) problems += "versionCode is $directVersionCode, but the website already serves $live: raise versionCode in app/build.gradle.kts"
            else logger.lifecycle("versionCode $directVersionCode is newer than the website's ${live ?: "(none)"}")
        } catch (e: Exception) {
            logger.warn("Could not read $updateSite/version.json (${e.javaClass.simpleName}); versionCode was not compared")
        }

        if (problems.isNotEmpty()) throw GradleException("Release notes are not ready:\n  - " + problems.joinToString("\n  - "))
        for ((lang, text) in notes) logger.lifecycle("[$lang] $text")
        logger.lifecycle("Release notes OK. Read them once more above before publishing.")
    }
}

tasks.register("directUpdateManifest") {
    group = "distribution"
    description = "Builds the website APK and writes dist/version.json for the in-app update check."
    dependsOn("checkReleaseNotes", "assembleDirectRelease")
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
