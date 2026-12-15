cmake_minimum_required(VERSION 3.18)

project(verovio_flutter LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

# --- Verovio sources (vendored change, see ../CHANGELOG.md) -----------------
# Upstream builds against a git submodule in ../third_party/verovio, which the
# published package leaves out, and ships the result as prebuilt jniLibs. Here
# Gradle builds this file itself (../android/build.gradle), so the sources
# come from one of, in order:
#   1. VEROVIO_SOURCE_DIR (a CMake variable or an environment variable): an
#      unpacked Verovio tree at the commit below, e.g. an F-Droid srclib;
#   2. ../third_party/verovio, upstream's submodule layout, if present;
#   3. the GitHub archive of the pinned commit, checked against its SHA-256.
# Verovio 6.2.1 = tag version-6.2.1 = the submodule commit of verovio_flutter
# v0.3.1; its 7-character prefix is also what the prebuilt .so reports as
# its version suffix ("-8d42439").
set(VEROVIO_COMMIT 8d42439dc9231f6c87779287b542febcb3d609b3)
set(VEROVIO_ARCHIVE_SHA256
    1bd94114efe9c9c2f112f161d7a1b4e812296fb83c526722c4dbec860fd2195b)

if(NOT VEROVIO_SOURCE_DIR AND DEFINED ENV{VEROVIO_SOURCE_DIR})
  set(VEROVIO_SOURCE_DIR "$ENV{VEROVIO_SOURCE_DIR}")
endif()
if(VEROVIO_SOURCE_DIR)
  set(VRV_ROOT "${VEROVIO_SOURCE_DIR}")
elseif(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/../third_party/verovio/src/vrv.cpp")
  set(VRV_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../third_party/verovio")
else()
  # Sources only: Verovio's own CMakeLists is not used.
  include(FetchContent)
  FetchContent_Populate(verovio
    URL https://github.com/rism-digital/verovio/archive/${VEROVIO_COMMIT}.tar.gz
    URL_HASH SHA256=${VEROVIO_ARCHIVE_SHA256}
    SOURCE_DIR "${CMAKE_CURRENT_BINARY_DIR}/verovio-src"
    SUBBUILD_DIR "${CMAKE_CURRENT_BINARY_DIR}/verovio-subbuild"
    BINARY_DIR "${CMAKE_CURRENT_BINARY_DIR}/verovio-build")
  set(VRV_ROOT "${verovio_SOURCE_DIR}")
endif()
if(NOT EXISTS "${VRV_ROOT}/src/vrv.cpp")
  message(FATAL_ERROR "No Verovio sources at ${VRV_ROOT}")
endif()
message(STATUS "Verovio sources: ${VRV_ROOT}")

# vrv.cpp includes git_commit.h, which upstream writes into the source tree
# with tools/get_git_commit.sh (git describe). Generate it here instead, from
# the pin, so an archive builds the same version string as a git checkout.
string(SUBSTRING "${VEROVIO_COMMIT}" 0 7 VEROVIO_COMMIT_SHORT)
set(VRV_GENERATED "${CMAKE_CURRENT_BINARY_DIR}/generated")
file(WRITE "${VRV_GENERATED}/git_commit.h.tmp"
  "#define GIT_COMMIT \"-${VEROVIO_COMMIT_SHORT}\"\n")
configure_file("${VRV_GENERATED}/git_commit.h.tmp"
  "${VRV_GENERATED}/git_commit.h" COPYONLY)

file(GLOB_RECURSE VEROVIO_SRC
  ${VRV_ROOT}/src/*.cpp
  ${VRV_ROOT}/src/json/*.cc
  ${VRV_ROOT}/libmei/addons/*.cpp
  ${VRV_ROOT}/libmei/dist/*.cpp
  ${VRV_ROOT}/tools/c_wrapper.cpp
)

add_library(verovio_flutter SHARED
  verovio_ffi.cpp
  ${VEROVIO_SRC}
)

target_include_directories(verovio_flutter PRIVATE
  ${VRV_GENERATED}
  ${CMAKE_CURRENT_SOURCE_DIR}
  ${VRV_ROOT}/include
  ${VRV_ROOT}/include/vrv
  ${VRV_ROOT}/include/pugi
  ${VRV_ROOT}/include/midi
  ${VRV_ROOT}/include/crc
  ${VRV_ROOT}/include/hum
  ${VRV_ROOT}/include/json
  ${VRV_ROOT}/include/tuning-library
  ${VRV_ROOT}/include/zip
  ${VRV_ROOT}/libmei/dist
  ${VRV_ROOT}/libmei/addons
)

# Upstream's tool/build_android_so.sh passed these on the command line; here
# they live with the target, so Gradle needs no arguments. The same features
# are left out, and the build is optimised whatever Gradle's build type
# (a debug or profile app would otherwise get an -O0 engraver).
target_compile_definitions(verovio_flutter PRIVATE
  NDEBUG NO_ABC_SUPPORT NO_HUMDRUM_SUPPORT NO_DARMS_SUPPORT NO_RUNTIME)
target_compile_options(verovio_flutter PRIVATE
  -O3 -ffunction-sections -fdata-sections
  -fvisibility=hidden -fvisibility-inlines-hidden -flto=thin)
target_link_options(verovio_flutter PRIVATE
  -O3 -flto=thin -static-libstdc++
  -Wl,--gc-sections -Wl,--icf=all -Wl,--exclude-libs,ALL
  -Wl,-z,max-page-size=0x4000)
target_link_libraries(verovio_flutter PRIVATE log)
