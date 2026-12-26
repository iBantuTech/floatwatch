import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Debug builds only: the owner's second phone, as a test EcoCash sender.
// The number lives only in the git-ignored android/local.properties.
val floatwatchTestSender: String = run {
    val props = Properties()
    val file = rootProject.file("local.properties")
    if (file.exists()) file.inputStream().use { props.load(it) }
    val value = props.getProperty("floatwatch.testSender")?.trim().orEmpty()
    if (value.isEmpty() || Regex("""^\+?[0-9]{6,15}$""").matches(value)) {
        value
    } else {
        logger.warn("floatwatch.testSender is not + and digits; it is ignored")
        ""
    }
}

android {
    namespace = "tech.ibantu.floatwatch.agent"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "tech.ibantu.floatwatch.agent"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildFeatures {
        buildConfig = true
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
        }
        // Only the debug build accepts the test sender. Release and profile
        // (which Flutter copies from debug) get an empty value.
        configureEach {
            val sender = if (name == "debug") floatwatchTestSender else ""
            buildConfigField("String", "TEST_SENDER", "\"$sender\"")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    implementation("androidx.work:work-runtime:2.12.0")
    // Tests only (never in the app): the ArrivalMatcher unit tests.
    testImplementation("junit:junit:4.13.2")
}
