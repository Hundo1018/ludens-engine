# R8 rules for the release build (build.gradle.kts). The native side (shell/native/w2c_android*.c) calls these
# classes' methods and native methods by name through JNI; GameActivity's own rules come with its AAR.
-keep class dev.ludens.shell.** { *; }
-keepclasseswithmembernames class * { native <methods>; }
