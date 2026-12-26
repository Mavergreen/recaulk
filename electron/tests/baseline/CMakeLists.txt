# spec: build/build-electron-probes.sh -- the upstream suites' baseline host, built from electron/upstream unedited,
#       and electron-runtime-host, built from electron/runtime with the same flags so that only the sources differ;
#       both with the target and frameworks of Drydock's runner-check/CMakeLists.txt (bcf7d20)
cmake_minimum_required(VERSION 3.16)
project(ElectronBaseline LANGUAGES OBJC)
include("${CMAKE_CURRENT_SOURCE_DIR}/../content-library.cmake")
foreach(host electron-webkit-host:upstream/runtime/host electron-runtime-host:runtime/host)
  string(REPLACE ":" ";" host "${host}")
  list(GET host 0 name)
  list(GET host 1 dir)
  file(GLOB host_sources CONFIGURE_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/../../${dir}/*.m")
  # WKWebView's engine needs electron/sdk to build, and this host never makes one: electron/tests/unit/CMakeLists.txt
  list(FILTER host_sources EXCLUDE REGEX "/EHWK(Bridge|Engine|Schemes|Store|View)[.]m$")
  add_executable(${name} ${host_sources})
  target_compile_options(${name} PRIVATE -fblocks)
  if(name STREQUAL electron-runtime-host)
    target_sources(${name} PRIVATE $<TARGET_OBJECTS:content>)
    target_include_directories(${name} PRIVATE ${content_includes})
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
