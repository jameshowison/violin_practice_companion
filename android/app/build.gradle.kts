plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "name.howison.violinPracticeCompanion"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // The Play package name, for good: Play never lets it change after the
        // first upload. Reversed stringlings.app. It differs from `namespace`
        // (the Kotlin package, where MainActivity lives) and from the iOS
        // bundle id, which keep the old name (2026-11-30, before any upload).
        applicationId = "app.stringlings"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // Two apps from one codebase (docs/family/mandolin-app.md): the Dart side
    // reads the flavor through `appFlavor`. `default-flavor` in pubspec.yaml
    // makes a plain `flutter run` build stringlings.
    // The F-Droid build (docs/fdroid.md): scripts/fdroid_prepare.sh sets
    // stringlings.fdroid=true in gradle.properties. It gets its own package id,
    // so it installs beside the Play app rather than clashing with its
    // signature, and arm64-v8a only (the engraver has no 32-bit library, and
    // each ABI carries the ~165 MB of models). Filtering here rather than with
    // --split-per-abi keeps versionCode equal to pubspec's build number, which
    // is what F-Droid names the changelogs by.
    val fdroid = (project.findProperty("stringlings.fdroid") as String?) == "true"
    if (fdroid) {
        // Not ndk.abiFilters: Flutter's Gradle plugin clears those and puts
        // back all three of its ABIs (FlutterPlugin.configureAbiWithoutSplits),
        // so drop the other ABIs' libraries (plugins' AARs carry them) here.
        packaging.jniLibs.excludes += listOf("lib/armeabi-v7a/**", "lib/x86_64/**", "lib/x86/**")
        // Its launcher icon: the green, antennaed stringlings
        // (scripts/gen_app_icons.sh), over main's icons of the same names.
        sourceSets.maybeCreate("stringlings").res.srcDir("src/fdroid/res")
        // Drops Media3's ACCESS_NETWORK_STATE (see the manifest's comment).
        sourceSets.maybeCreate("stringlings").manifest.srcFile("src/fdroid/AndroidManifest.xml")
    }

    flavorDimensions += "edition"
    productFlavors {
        create("stringlings") {
            dimension = "edition"
            if (fdroid) applicationIdSuffix = ".fdroid"
            manifestPlaceholders["appName"] = "Stringlings"
        }
        create("mandolin") {
            dimension = "edition"
            applicationIdSuffix = ".mandolin"
            manifestPlaceholders["appName"] = "Mandolings"
        }
        create("windlings") {
            dimension = "edition"
            applicationIdSuffix = ".windlings"
            manifestPlaceholders["appName"] = "Windlings"
        }
    }

    // The Play upload key (docs/google-play.md). scripts/play_build.sh reads
    // it out of 1Password into a temp file and passes it in through these
    // variables; nothing about it is ever on disk in the repo. Without them
    // a release build is signed with the debug key, which is what sideloaded
    // builds (PaperT) have always had, and which Play refuses at upload.
    val uploadKeystore = System.getenv("PLAY_UPLOAD_KEYSTORE")
    if (uploadKeystore != null) {
        signingConfigs {
            create("upload") {
                storeFile = file(uploadKeystore)
                storePassword = System.getenv("PLAY_UPLOAD_PASSWORD")
                keyAlias = System.getenv("PLAY_UPLOAD_ALIAS") ?: "upload"
                keyPassword = System.getenv("PLAY_UPLOAD_PASSWORD")
            }
        }
    }

    // The app's own native code: SoundTouch, which slows recordings
    // (src/main/cpp/soundtouch/README.md).
    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
            version = "3.22.1"
        }
    }

    buildTypes {
        release {
            // Flutter's plugin turns R8 on for release; these keep the
            // classes native libraries find by name (see the file).
            proguardFiles("proguard-rules.pro")
            // Each assignment on its own line, with no spaces after `=`: F-Droid's
            // build server deletes such lines (fdroidserver remove_signing_keys,
            // regex `signingConfig\s*[= ]\s*[^ ]*$`), leaving empty branches and
            // an unsigned release for F-Droid to sign. A wrapped call left its
            // continuation line behind as a syntax error.
            if (uploadKeystore != null) {
                signingConfig = signingConfigs.getByName("upload")
            } else {
                signingConfig = signingConfigs.getByName("debug")
            }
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
    // Shrinking imported video (VideoShrinker.kt). Pinned to the media3
    // version video_player_android already pulls in, so there is one copy of
    // media3-common in the APK rather than two that disagree.
    implementation("androidx.media3:media3-transformer:1.9.2")
    implementation("androidx.media3:media3-effect:1.9.2")
    implementation("androidx.media3:media3-common:1.9.2")
    // A recording's picture on a second screen (SecondScreenPlugin.kt).
    implementation("androidx.media3:media3-exoplayer:1.9.2")
    implementation("androidx.media3:media3-ui:1.9.2")
}
