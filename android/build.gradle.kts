plugins {
    // AGP 9 compiles Kotlin itself (Kotlin 2.2.10). The Compose plugin must use the same Kotlin version.
    id("com.android.application") version "9.1.1" apply false
    id("org.jetbrains.kotlin.plugin.compose") version "2.2.10" apply false
}
