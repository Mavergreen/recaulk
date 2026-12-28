# spec: electron/runtime/host/EHAcceptance.h -- what it asks: the content library with the committed content, and the writer of
#       observations. Whoever builds the host links the object library "content" and adds content_includes. It is built as the
#       host's language, so that one compiler and its flags build all of it
# spec: tests/electron/loader.sh -- the same files, made by the same scripts
set(content_runtime "${CMAKE_CURRENT_LIST_DIR}/../runtime")
set(content_schemas "${CMAKE_CURRENT_LIST_DIR}/../content/schemas")
set(content_committed "${CMAKE_CURRENT_LIST_DIR}/../content/I1-C0")
set(content_includes "${content_runtime}/content" "${content_runtime}/loader")
file(GLOB content_sources "${content_runtime}/content/*.c")
file(GLOB content_inputs "${content_runtime}/content/*.py" "${content_runtime}/content/*.json" "${content_schemas}/*.json" "${content_committed}/*")
set(content_made)
foreach(made embed-content embed-names embed-schema)
  list(APPEND content_made "${CMAKE_CURRENT_BINARY_DIR}/${made}.c")
endforeach()
add_custom_command(OUTPUT ${content_made} DEPENDS ${content_inputs} VERBATIM
  COMMAND python3 -B "${content_runtime}/content/embed-content.py" "${content_committed}" embed-content.c
  COMMAND python3 -B "${content_runtime}/content/embed-names.py" "${content_schemas}/hfs-names.json" "${content_runtime}/content/nfc-names.json" embed-names.c
  COMMAND python3 -B "${content_runtime}/content/embed-schema.py" embed-schema.c "receipt=${content_schemas}/receipt-schema.json"
    "requirements=${content_schemas}/requirements-schema.json" "vocabulary=${content_schemas}/vocabulary-schema.json"
    "observation=${content_schemas}/observation-schema.json"
  WORKING_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}")
list(APPEND content_sources ${content_made} "${content_runtime}/loader/EHObserve.c")
set_source_files_properties(${content_sources} PROPERTIES LANGUAGE OBJC)
add_library(content OBJECT ${content_sources})
target_include_directories(content PRIVATE ${content_includes})
