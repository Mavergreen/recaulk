# spec: run-unit.sh -- programs that test one part of the Electron host each, from the host's own sources, with no
#       window. Configured as build/build-electron-probes.sh configures electron/tests/baseline.
cmake_minimum_required(VERSION 3.16)
project(ElectronUnit LANGUAGES OBJC)
set(host "${CMAKE_CURRENT_SOURCE_DIR}/../../runtime/host")
file(GLOB host_sources "${host}/*.m")
list(REMOVE_ITEM host_sources "${host}/main.m")
include("${CMAKE_CURRENT_SOURCE_DIR}/../content-library.cmake")
# WKWebView's engine, which only its own tests make. It links WebKit as core.dylib will: electron/runtime/host/EHWKImports.h
set(wk_sources "${host}/EHWKBridge.m" "${host}/EHWKDownload.m" "${host}/EHWKEngine.m" "${host}/EHWKPanels.m"
    "${host}/EHWKPreferences.m" "${host}/EHWKSchemes.m" "${host}/EHWKStore.m" "${host}/EHWKView.m" "${host}/EHEngineChoice.m")
list(REMOVE_ITEM host_sources ${wk_sources})
foreach(program download_race window_race main_process engine wk_bridge wk_loads wk_panels host store_identifier)
  add_executable(${program} ${program}.m outside.m fake_node.m ${host_sources} $<TARGET_OBJECTS:content>)
  target_include_directories(${program} PRIVATE "${host}" ${content_includes})
  target_compile_options(${program} PRIVATE -fblocks)
  target_compile_definitions(${program} PRIVATE EH_TEST_HOST)
  foreach(f Cocoa WebKit Security IOKit Carbon QuartzCore ApplicationServices CoreServices)
    target_link_libraries(${program} PRIVATE "-framework ${f}")
  endforeach()
endforeach()

target_sources(host PRIVATE stand_in_engine.m)
target_sources(engine PRIVATE engine_host.m engine_shared.m engine_webkit1.m engine_wk.m)
target_sources(wk_bridge PRIVATE engine_host.m ../probes/report.m)
target_sources(wk_loads PRIVATE engine_host.m)
target_sources(wk_panels PRIVATE engine_host.m)
# The scripts that the engines give a page. The programs carry them, since they also run where this tree isn't
set(js "${CMAKE_CURRENT_SOURCE_DIR}/../../runtime/js")
target_link_libraries(engine PRIVATE "-Wl,-sectcreate,__TEXT,__renderer,${js}/renderer.js")
set(carried "${js}/renderer.js")
foreach(script clone:clone.js common:world-common.js page:world-page.js preload:world-preload.js private:world-private.js surface:sandbox-surface.json)
  string(REPLACE ":" ";" script "${script}")
  list(GET script 0 section)
  list(GET script 1 file)
  list(APPEND carried "${js}/${file}")
  foreach(program engine wk_bridge wk_loads wk_panels)
    target_link_libraries(${program} PRIVATE "-Wl,-sectcreate,__SCRIPTS,__${section},${js}/${file}")
  endforeach()
endforeach()
# wk_bridge holds the engine's joined text to that of the scripts' own tests
set(worlds_env "${CMAKE_CURRENT_SOURCE_DIR}/../js/worlds-env.js")
list(APPEND carried "${worlds_env}")
target_link_libraries(wk_bridge PRIVATE "-Wl,-sectcreate,__SCRIPTS,__env,${worlds_env}")
# spec: electron/runtime/host/EHWKPreferences.h EHWKRefusal -- the SDK that the launcher must name too; nothing of it is used
foreach(program engine wk_bridge wk_loads wk_panels)
  target_link_libraries(${program} PRIVATE "-Wl,-platform_version,macos,10.9,10.11")
  target_sources(${program} PRIVATE wk_scripts.m ${wk_sources})
  target_include_directories(${program} PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/../../sdk/include")
  target_link_libraries(${program} PRIVATE "-weak_library ${CMAKE_CURRENT_SOURCE_DIR}/../../sdk/WebKit.tbd")
  set_target_properties(${program} PROPERTIES LINK_DEPENDS "${carried}")
endforeach()

# main_process compares the host's frames with those of electron/upstream's EHChannel, which it links under another name
set(upstream_channel "${CMAKE_CURRENT_SOURCE_DIR}/../../upstream/runtime/host/EHChannel.m")
set_source_files_properties("${upstream_channel}" PROPERTIES
  COMPILE_DEFINITIONS "EHChannel=UpstreamChannel;EHChannelDelegate=UpstreamChannelDelegate")
target_sources(main_process PRIVATE "${upstream_channel}")
