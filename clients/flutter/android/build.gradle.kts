allprojects {
    repositories {
        flatDir { dirs(rootProject.file("../packages/nova_audio/Vendor")) }
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
subprojects {
    project.evaluationDependsOn(":app")
}
// tencent_rtc_sdk 13.6.0 compiles against android-31, but its dependencies
// (super_player, ...) require 34 or later. Set after its own android block.
subprojects {
    if (name == "tencent_rtc_sdk") {
        val raise = {
            extensions.configure<com.android.build.gradle.LibraryExtension> {
                compileSdk = 36
            }
        }
        if (state.executed) raise() else afterEvaluate { raise() }
    }
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
