# Bundled FongMi QuickJS runtime

`upstream-lock.json` pins the TV host adapter, Java/JNI wrapper, QuickJS-NG engine,
and Chicory interpreter. The Java and native binaries are compiled from the
vendored source by Gradle/CMake. No upstream runtime APK or precompiled JNI AAR is
used. Only arm64-v8a is built for the managed Apple Silicon emulator.

Build requirements are JDK 17, Android SDK 37.0, NDK 29.0.14206865, CMake 3.22.1,
and the SHA-256-locked Gradle wrapper. `generateQuickJSHeaders` generates JNI
declarations from the same Java sources used in the APK. `web.js` is upstream's
generated Web API bundle; its recipe, dependency lock, and notices are retained.
The exact complete upstream archives are included in SourceRelease.

Local adaptations:

- The Java 21 record patterns in the TV adapter use equivalent Java 17 patterns.
- RuntimeModule registers the host-built runtime, loads its own packaged JNI
  library, and reads its assets from `runtimes/quickjs`. External module validation
  retains upstream's signature, compatibility, and payload checks.
- Host.storageScope carries the configuration/site/artifact namespace for Local
  and Net storage. The public site key is preserved for provider and proxy APIs.
- C++ is linked statically and ELF load segments use 16 KB alignment.
- JNI compile paths are mapped to stable source/NDK prefixes; the app pins the
  same NDK so Release packaging strips debug sections rather than silently
  shipping a build-path-bearing library. The APK verifier rejects debug sections.

The legacy native macOS JS adapter remains a separate runtime. New CatVod modules
must be selected before execution; a failed invocation must not be replayed in
another engine after it may have produced side effects.

Validation: `FongMiQuickJSRuntimeTest` exercises the real Android JNI engine,
timeouts, cancellation, Local isolation, and streaming proxy bodies.
`-PcompatibilityFixture=true` gives Debug test APKs a separate application ID.
This option does not change the Release delivery identity.
