# Native code of the app itself (plugins build their own). Today: Rubber Band,
# the time-stretch behind slowed recordings (rubberband/VENDORED.md).
cmake_minimum_required(VERSION 3.22.1)
project(vpc_native CXX)

add_library(vpc_rubberband SHARED
    rubberband_jni.cpp
    # Upstream's single-file build: built-in FFT and resampler, no threads.
    rubberband/single/RubberBandSingle.cpp
)
target_include_directories(vpc_rubberband PRIVATE rubberband)
target_compile_features(vpc_rubberband PRIVATE cxx_std_14)
target_compile_options(vpc_rubberband PRIVATE
    -O3 -fexceptions -fvisibility=hidden -fdata-sections -ffunction-sections)
target_link_libraries(vpc_rubberband PRIVATE log)
target_link_options(vpc_rubberband PRIVATE
    -Wl,--gc-sections
    # 16 KB pages (Android 15+, required on Play); newer NDKs do this anyway.
    -Wl,-z,max-page-size=16384)
