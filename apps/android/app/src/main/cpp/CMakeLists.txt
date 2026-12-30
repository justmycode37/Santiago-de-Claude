cmake_minimum_required(VERSION 3.22.1)
project(santiago_maplayer LANGUAGES CXX)

# MapLibre ships its custom layer interface as a header-only prefab module.
find_package(MapLibreAndroid REQUIRED CONFIG)

add_library(santiagomaplayer SHARED map_layer_host.cpp)
target_compile_features(santiagomaplayer PRIVATE cxx_std_17)
target_compile_options(santiagomaplayer PRIVATE -Wall -Wextra -fno-exceptions -fvisibility=hidden)
target_link_options(santiagomaplayer PRIVATE -Wl,--gc-sections)
target_link_libraries(santiagomaplayer PRIVATE MapLibreAndroid::maplibre EGL log)

# JVM tests run a host executable. Every APK links the native client.
if(NOT EXISTS "${KANTE_ENGINE}/${ANDROID_ABI}/libkante_client.a")
    message(FATAL_ERROR "Build the Rust client with apps/android/tools/build-engine.sh ${ANDROID_ABI}")
endif()
add_library(kante_client STATIC IMPORTED)
set_target_properties(kante_client PROPERTIES IMPORTED_LOCATION "${KANTE_ENGINE}/${ANDROID_ABI}/libkante_client.a")
add_library(kanteengine SHARED kante_engine_jni.cpp kante_map_jni.cpp)
target_include_directories(kanteengine PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/../../../../../ios/KanteEngine/include")
target_compile_features(kanteengine PRIVATE cxx_std_17)
target_compile_options(kanteengine PRIVATE -Wall -Wextra -fno-exceptions -fvisibility=hidden)
# (only the JNI functions are seen from outside, so that what nobody calls falls away)
target_link_options(kanteengine PRIVATE -Wl,--gc-sections -Wl,--exclude-libs,ALL)
target_link_libraries(kanteengine PRIVATE kante_client android log dl m)
