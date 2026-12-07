# R8 rules for the release build (build.gradle.kts). The native side (shell/native/w2c_android*.c) calls these
# classes' methods and native methods by name through JNI; GameActivity's own rules come with its AAR.
-keep class dev.ludens.shell.** { *; }
-keepclasseswithmembernames class * { native <methods>; }
# Room makes a database by reflection on its generated <Name>_Impl's no-argument constructor. Room 2.2.5 (pulled by
# WorkManager, which the ads SDK starts at launch) keeps only the class, and R8 full mode (the AGP 9 default) then
# drops the constructor: the release build crashed at launch with "Failed to create an instance of
# androidx.work.impl.WorkDatabase" (CI, #230).
-keep class * extends androidx.room.RoomDatabase { <init>(); }
