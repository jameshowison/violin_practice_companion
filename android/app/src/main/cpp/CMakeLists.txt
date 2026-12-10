# Native code of the app itself (plugins build their own). Today: SoundTouch,
# the time-stretch behind slowed recordings (soundtouch/README.md).
cmake_minimum_required(VERSION 3.22.1)
project(vpc_native CXX)

add_library(vpc_soundtouch SHARED
    soundtouch_jni.cpp
    soundtouch/source/AAFilter.cpp
    soundtouch/source/FIFOSampleBuffer.cpp
    soundtouch/source/FIRFilter.cpp
    soundtouch/source/InterpolateCubic.cpp
    soundtouch/source/InterpolateLinear.cpp
    soundtouch/source/InterpolateShannon.cpp
    soundtouch/source/RateTransposer.cpp
    soundtouch/source/SoundTouch.cpp
    soundtouch/source/TDStretch.cpp
    # x86 only (the emulator image); both compile to nothing on ARM.
    soundtouch/source/cpu_detect_x86.cpp
    soundtouch/source/sse_optimized.cpp
)
target_include_directories(vpc_soundtouch PRIVATE soundtouch/include)
# Float samples (STTypes.h's default); upstream's Android build flags.
target_compile_options(vpc_soundtouch PRIVATE
    -O2 -fexceptions -ffast-math -fvisibility=hidden -fdata-sections -ffunction-sections)
target_link_options(vpc_soundtouch PRIVATE
    -Wl,--gc-sections
    # 16 KB pages (Android 15+, required on Play); newer NDKs do this anyway.
    -Wl,-z,max-page-size=16384)
