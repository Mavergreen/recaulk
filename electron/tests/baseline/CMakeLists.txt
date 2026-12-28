# spec: build/build-electron-probes.sh -- the upstream suites' baseline host, built from electron/upstream unedited,
#       and electron-test-host, built from electron/runtime with the same flags so that only the sources differ;
#       both with the target and frameworks of Drydock's runner-check/CMakeLists.txt (bcf7d20)
cmake_minimum_required(VERSION 3.16)
project(ElectronBaseline LANGUAGES OBJC)
include("${CMAKE_CURRENT_SOURCE_DIR}/../content-library.cmake")
foreach(host electron-webkit-host:upstream/runtime/host electron-test-host:runtime/host)
  string(REPLACE ":" ";" host "${host}")
  list(GET host 0 name)
  list(GET host 1 dir)
  file(GLOB host_sources CONFIGURE_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/../../${dir}/*.m")
  add_executable(${name} ${host_sources})
  target_compile_options(${name} PRIVATE -fblocks)
  if(name STREQUAL electron-test-host)
    target_sources(${name} PRIVATE $<TARGET_OBJECTS:content>)
    # Both engines, by RECAULK_ENGINE. It links WebKit as core.dylib does: electron/runtime/host/EHWKImports.h
    target_compile_definitions(${name} PRIVATE EH_TEST_HOST)
    target_include_directories(${name} PRIVATE ${content_includes} "${CMAKE_CURRENT_SOURCE_DIR}/../../sdk/include")
    target_link_libraries(${name} PRIVATE "-weak_library ${CMAKE_CURRENT_SOURCE_DIR}/../../sdk/WebKit.tbd")
  endif()
  foreach(f Cocoa WebKit Security IOKit Carbon QuartzCore ApplicationServices CoreServices)
    target_link_libraries(${name} PRIVATE "-framework ${f}")
  endforeach()
endforeach()

# spec: electron/tests/trace/trace.m -- inserted into either host, and by inheritance into Node, so it links as little
#       as it can
add_library(electron-trace SHARED "${CMAKE_CURRENT_SOURCE_DIR}/../trace/trace.m")
target_compile_options(electron-trace PRIVATE -Wall -Wextra -Werror)
target_link_libraries(electron-trace PRIVATE "-framework CoreFoundation" objc)

# spec: electron/tests/trace/trace_hooks.py -- the stand-in host it runs the library in, and the same without EHBridge
foreach(name trace-hooks trace-hooks-bare)
  add_executable(${name} "${CMAKE_CURRENT_SOURCE_DIR}/../trace/trace_hooks.m")
  target_compile_options(${name} PRIVATE -Wall -Wextra -Werror)
  target_link_libraries(${name} PRIVATE "-framework Foundation" objc)
endforeach()
target_compile_definitions(trace-hooks-bare PRIVATE BRIDGE=NoBridge)
