# spec: run-unit.sh -- programs that test one part of the Electron host each, from the host's own sources, with no
#       window. Configured as build/build-electron-probes.sh configures electron/tests/baseline.
cmake_minimum_required(VERSION 3.16)
project(ElectronUnit LANGUAGES OBJC)
set(host "${CMAKE_CURRENT_SOURCE_DIR}/../../runtime/host")
file(GLOB host_sources "${host}/*.m")
list(REMOVE_ITEM host_sources "${host}/main.m")
add_executable(download_race download_race.m ${host_sources})
target_include_directories(download_race PRIVATE "${host}")
target_compile_options(download_race PRIVATE -fblocks)
foreach(f Cocoa WebKit Security IOKit Carbon QuartzCore ApplicationServices CoreServices)
  target_link_libraries(download_race PRIVATE "-framework ${f}")
endforeach()
