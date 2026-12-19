allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val output = rootProject.layout.projectDirectory.dir("../build")
rootProject.layout.buildDirectory.value(output)
subprojects {
    project.layout.buildDirectory.value(output.dir(project.name))
}
subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
