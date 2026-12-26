# spec: run-unit.sh -- programs that test one part of the Electron host each, from the host's own sources, with no
#       window. Configured as build/build-electron-probes.sh configures electron/tests/baseline.
cmake_minimum_required(VERSION 3.16)
project(ElectronUnit LANGUAGES OBJC)
set(host "${CMAKE_CURRENT_SOURCE_DIR}/../../runtime/host")
file(GLOB host_sources "${host}/*.m")
# nothing of the host calls it yet, and it needs the C library: tests/electron/acceptance.sh builds it
list(FILTER host_sources EXCLUDE REGEX "/EHAcceptance[.]m$")
list(REMOVE_ITEM host_sources "${host}/main.m")
# spec: electron/runtime/host/EHApp.m payloadPathOf: -- it needs nothing else of the content library. As the host's language, so
#       that one compiler and its flags build all of it
set(content "${CMAKE_CURRENT_SOURCE_DIR}/../../runtime/content")
list(APPEND host_sources "${content}/EHDisk.c")
set_source_files_properties("${content}/EHDisk.c" PROPERTIES LANGUAGE OBJC)
foreach(program download_race window_race main_process engine host store_identifier)
  add_executable(${program} ${program}.m fake_node.m ${host_sources})
  target_include_directories(${program} PRIVATE "${host}" "${content}")
  target_compile_options(${program} PRIVATE -fblocks)
  foreach(f Cocoa WebKit Security IOKit Carbon QuartzCore ApplicationServices CoreServices)
    target_link_libraries(${program} PRIVATE "-framework ${f}")
  endforeach()
endforeach()

target_sources(host PRIVATE stand_in_engine.m)
target_sources(engine PRIVATE engine_host.m engine_shared.m engine_webkit1.m engine_wk.m)
# engine_wk.m looks WKWebView's classes up, so it needs their declarations and links nothing more
target_include_directories(engine PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/../../sdk/include")

# engine gives a page the preload that WebKit1's host does, and carries it, since it also runs where this tree isn't
set(renderer "${CMAKE_CURRENT_SOURCE_DIR}/../../runtime/js/renderer.js")
target_link_libraries(engine PRIVATE "-Wl,-sectcreate,__TEXT,__renderer,${renderer}")
set_target_properties(engine PROPERTIES LINK_DEPENDS "${renderer}")

# main_process compares the host's frames with those of electron/upstream's EHChannel, which it links under another name
set(upstream_channel "${CMAKE_CURRENT_SOURCE_DIR}/../../upstream/runtime/host/EHChannel.m")
set_source_files_properties("${upstream_channel}" PROPERTIES
  COMPILE_DEFINITIONS "EHChannel=UpstreamChannel;EHChannelDelegate=UpstreamChannelDelegate")
target_sources(main_process PRIVATE "${upstream_channel}")
