# R8 rules for release builds (android/app/build.gradle.kts, buildTypes.release).
#
# Native libraries that look Java classes, fields and methods up BY NAME from
# C (JNI FindClass/GetMethodID) break when R8 renames or strips those classes,
# and neither library ships consumer rules of its own. Profile builds are not
# shrunk, which is why this never showed in the profile builds scanned on.
#
# ONNX Runtime (homr_flutter's scan models, via flutter_onnxruntime): the
# first OrtSession.run aborted the app with "JNI DETECTED ERROR: java_class
# == null in call to GetMethodID" from convertToTensorInfo (PaperT,
# 2026-12-15, release build).
-keep class ai.onnxruntime.** { *; }

# QuickJS (flutter_js, ABC import): the same pattern, kept pre-emptively.
-keep class io.abner.fastdev.** { *; }
