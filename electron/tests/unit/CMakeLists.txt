# spec: run-unit.sh -- programs that test one part of the Electron host each, from the host's own sources, with no
#       window. Configured as build/build-electron-probes.sh configures electron/tests/baseline.
cmake_minimum_required(VERSION 3.16)
project(ElectronUnit LANGUAGES OBJC)
set(host "${CMAKE_CURRENT_SOURCE_DIR}/../../runtime/host")
file(GLOB host_sources "${host}/*.m")
# nothing of the host calls it yet, and it needs the C library: tests/electron/acceptance.sh builds it
list(FILTER host_sources EXCLUDE REGEX "/EHAcceptance[.]m$")
list(REMOVE_ITEM host_sources "${host}/main.m")
foreach(program download_race window_race main_process engine)
  add_executable(${program} ${program}.m fake_node.m ${host_sources})
  target_include_directories(${program} PRIVATE "${host}")
  target_compile_options(${program} PRIVATE -fblocks)
  foreach(f Cocoa WebKit Security IOKit Carbon QuartzCore ApplicationServices CoreServices)
    target_link_libraries(${program} PRIVATE "-framework ${f}")
  endforeach()
endforeach()

# main_process compares the host's frames with those of electron/upstream's EHChannel, which it links under another name
set(upstream_channel "${CMAKE_CURRENT_SOURCE_DIR}/../../upstream/runtime/host/EHChannel.m")
set_source_files_properties("${upstream_channel}" PROPERTIES
  COMPILE_DEFINITIONS "EHChannel=UpstreamChannel;EHChannelDelegate=UpstreamChannelDelegate")
target_sources(main_process PRIVATE "${upstream_channel}")
