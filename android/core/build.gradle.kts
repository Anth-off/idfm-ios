import org.jetbrains.kotlin.gradle.dsl.JvmTarget

// Le cœur de l'app, sans Android : port Kotlin de Packages/LigneCore (mêmes noms, même comportement, mêmes tests).
plugins {
    id("org.jetbrains.kotlin.jvm")
    id("org.jetbrains.kotlin.plugin.serialization")
}

java {
    sourceCompatibility = JavaVersion.VERSION_17
    targetCompatibility = JavaVersion.VERSION_17
}

kotlin {
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_17)
        freeCompilerArgs.add("-opt-in=kotlinx.serialization.ExperimentalSerializationApi")
    }
}

sourceSets {
    // Les textes anglais et le trajet de démo de LigneCore, sans copie : une seule source pour iOS et Android.
    main { resources.srcDir("../../Packages/LigneCore/Sources/LigneCore/Resources") }
    // Les extraits anonymes des tests Swift, partagés.
    test { resources.srcDir("../../Packages/LigneCore/Tests/LigneCoreTests") }
}

dependencies {
    api("org.jetbrains.kotlinx:kotlinx-serialization-json:1.9.0")
    api("org.jetbrains.kotlinx:kotlinx-coroutines-core:1.10.2")
    api("com.squareup.okhttp3:okhttp:4.12.0")
    testImplementation(kotlin("test"))
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.jetbrains.kotlinx:kotlinx-coroutines-test:1.10.2")
}

tasks.test {
    testLogging { events("failed"); exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL }
}
