cmake_minimum_required(VERSION 3.22.1)
project(santiago_maplayer LANGUAGES CXX)

# MapLibre ships its custom layer interface as a header-only prefab module.
find_package(MapLibreAndroid REQUIRED CONFIG)

add_library(santiagomaplayer SHARED map_layer_host.cpp)
target_compile_features(santiagomaplayer PRIVATE cxx_std_17)
target_compile_options(santiagomaplayer PRIVATE -Wall -Wextra -fno-exceptions -fvisibility=hidden)
target_link_options(santiagomaplayer PRIVATE -Wl,--gc-sections)
target_link_libraries(santiagomaplayer PRIVATE MapLibreAndroid::maplibre EGL log)
