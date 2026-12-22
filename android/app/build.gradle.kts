import org.jetbrains.kotlin.gradle.dsl.JvmTarget
import java.awt.image.BufferedImage
import java.awt.RenderingHints
import javax.imageio.ImageIO

// L'app Android (Jetpack Compose), au-dessus du cœur partagé avec l'iPhone (:core, port de LigneCore).
plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
    id("org.jetbrains.kotlin.plugin.serialization")
}

/** Réglage de compilation : variable d'environnement (CI), sinon propriété Gradle, sinon vide (mode démo). */
fun setting(name: String): String =
    (System.getenv(name) ?: (findProperty(name) as String?) ?: "").trim()

fun quoted(value: String) = "\"" + value.replace("\\", "\\\\").replace("\"", "\\\"") + "\""

android {
    namespace = "com.anthoff.ligne"
    compileSdk = 36

    defaultConfig {
        applicationId = "com.anthoff.ligne"
        minSdk = 26
        targetSdk = 36
        versionCode = setting("LIGNE_VERSION_CODE").toIntOrNull() ?: 1
        versionName = setting("LIGNE_VERSION_NAME").ifEmpty { "1.4.1" }
        buildConfigField("boolean", "PASS_PREVIEW", "false")

        // Les mêmes réglages que l'app iPhone (Config/*.xcconfig) : relais PRIM, serveur de l'app, carte.
        buildConfigField("String", "PROXY_HOST", quoted(setting("LIGNE_PROXY_HOST")))
        buildConfigField("String", "PROXY_TOKEN", quoted(setting("LIGNE_PROXY_TOKEN")))
        buildConfigField("String", "ACCOUNT_HOST", quoted(setting("LIGNE_ACCOUNT_HOST")))
        buildConfigField("String", "MAPBOX_TOKEN", quoted(setting("LIGNE_MAPBOX_TOKEN")))

        // La carte (bibliothèque native) : les téléphones ARM et l'émulateur 64 bits, pas le x86 32 bits.
        ndk { abiFilters += listOf("arm64-v8a", "armeabi-v7a", "x86_64") }
    }

    // Signature : un fichier de clés hors du dépôt (chemin et mots de passe en variables d'environnement). Sans lui,
    // l'APK de version sort non signé, à signer à part (apksigner).
    signingConfigs {
        val keystore = setting("LIGNE_KEYSTORE")
        if (keystore.isNotEmpty() && file(keystore).isFile) {
            create("ligne") {
                storeFile = file(keystore)
                storePassword = setting("LIGNE_KEYSTORE_PASSWORD")
                keyAlias = setting("LIGNE_KEY_ALIAS").ifEmpty { "ligne" }
                keyPassword = setting("LIGNE_KEY_PASSWORD").ifEmpty { setting("LIGNE_KEYSTORE_PASSWORD") }
            }
        }
    }

    buildTypes {
        debug {
            buildConfigField("boolean", "PASS_PREVIEW", "true")
        }
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            signingConfigs.findByName("ligne")?.let { signingConfig = it }
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
        create("prive") {
            initWith(getByName("release"))
            matchingFallbacks += "release"
            buildConfigField("boolean", "PASS_PREVIEW", "true")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    // Les trente modèles (jour, nuit et livrée) sont partagés avec la carte iPhone.
    sourceSets["main"].assets.srcDir("../../Ligne/Map/Modeles")

    packaging {
        resources.excludes += setOf("/META-INF/{AL2.0,LGPL2.1}", "/META-INF/versions/9/previous-compilation-data.bin")
    }

    lint {
        abortOnError = true
    }
}

kotlin {
    compilerOptions { jvmTarget.set(JvmTarget.JVM_17) }
}

/**
 * Les textes de l'app iPhone (Ligne/<langue>.lproj/Localizable.strings), copiés tels quels dans les assets : une
 * seule traduction pour les deux apps. La clé est le texte français.
 */
abstract class CopyAppStrings : DefaultTask() {
    @get:InputDirectory
    @get:PathSensitive(PathSensitivity.RELATIVE)
    abstract val source: DirectoryProperty

    @get:OutputDirectory
    abstract val output: DirectoryProperty

    @TaskAction
    fun copy() {
        val out = output.get().asFile
        out.deleteRecursively()
        source.get().asFile.listFiles { f -> f.isDirectory && f.name.endsWith(".lproj") }?.forEach { dir ->
            val strings = dir.resolve("Localizable.strings")
            if (strings.isFile) strings.copyTo(out.resolve("lproj/${dir.name.removeSuffix(".lproj")}/Localizable.strings"), true)
        }
    }
}

val copyAppStrings = tasks.register<CopyAppStrings>("copyAppStrings") {
    source.set(rootProject.layout.projectDirectory.dir("../Ligne"))
    output.set(layout.buildDirectory.dir("generated/lproj"))
}

/** Les originaux restent dans le catalogue partagé. Seule la taille du lanceur entre dans l'APK. */
abstract class CopyPassIcons : DefaultTask() {
    @get:InputFiles
    @get:PathSensitive(PathSensitivity.RELATIVE)
    abstract val icons: ConfigurableFileCollection
    @get:OutputDirectory
    abstract val output: DirectoryProperty

    @TaskAction
    fun generate() {
        val folder = output.get().asFile.resolve("mipmap-nodpi")
        folder.mkdirs()
        check(icons.files.size == 30) { "Collection du Pass incomplète" }
        for (file in icons.files) {
            val bitmap = BufferedImage(216, 216, BufferedImage.TYPE_INT_ARGB)
            val image = ImageIO.read(file)
            val draw = bitmap.createGraphics()
            draw.setRenderingHint(RenderingHints.KEY_INTERPOLATION, RenderingHints.VALUE_INTERPOLATION_BICUBIC)
            draw.drawImage(image, 0, 0, 216, 216, null)
            draw.dispose()
            ImageIO.write(bitmap, "png", folder.resolve(file.name.lowercase()))
        }
    }
}

val copyPassIcons = tasks.register<CopyPassIcons>("copyPassIcons") {
    icons.from(fileTree("../../Ligne/Assets.xcassets") { include("Pass*.appiconset/*.png") })
    output.set(layout.buildDirectory.dir("generated/launchers"))
}

androidComponents {
    onVariants { variant ->
        variant.sources.res?.addGeneratedSourceDirectory(copyPassIcons, CopyPassIcons::output)
        variant.sources.assets?.addGeneratedSourceDirectory(copyAppStrings, CopyAppStrings::output)
    }
}

dependencies {
    implementation(project(":core"))

    val composeBom = platform("androidx.compose:compose-bom:2025.10.01")
    implementation(composeBom)
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.activity:activity-compose:1.11.0")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.9.4")
    implementation("androidx.lifecycle:lifecycle-process:2.9.4")
    implementation("androidx.core:core-ktx:1.17.0")
    implementation("com.google.android.gms:play-services-location:21.3.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.2")
    // La carte en direct, comme sur iPhone (Mapbox, même version) ; variante NDK 27 : pages mémoire de 16 Ko.
    implementation("com.mapbox.maps:android-ndk27:11.26.0")
    debugImplementation("androidx.compose.ui:ui-tooling")
    implementation("androidx.compose.ui:ui-tooling-preview")
}
