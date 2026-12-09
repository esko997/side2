find_package(PkgConfig REQUIRED)
foreach(dep IN ITEMS sdl3 freetype2 harfbuzz luajit fontconfig)
  pkg_check_modules(${dep} REQUIRED IMPORTED_TARGET ${dep})
endforeach()
# Use header-only dependencies without enabling upstream sample projects or tests.
function(side2_source name repo tag digest)
  set(url "https://codeload.github.com/${repo}/tar.gz/refs/tags/${tag}")
  if(EXISTS "${PROJECT_SOURCE_DIR}/.tools/downloads/${name}.tar.gz")
    set(url "${PROJECT_SOURCE_DIR}/.tools/downloads/${name}.tar.gz")
  endif()
  FetchContent_Declare(${name} URL "${url}" URL_HASH SHA256=${digest}
    DOWNLOAD_EXTRACT_TIMESTAMP TRUE SOURCE_SUBDIR unused)
  FetchContent_MakeAvailable(${name})
  set(${name}_SOURCE_DIR "${${name}_SOURCE_DIR}" PARENT_SCOPE)
endfunction()
side2_source(vkheaders KhronosGroup/Vulkan-Headers v1.4.304 5e1a06b3f27e7581b55d1dea176fd97ee0a2f299406db2f437c1d2f297ceba5b)
side2_source(volk zeux/volk vulkan-sdk-1.4.304.0 2a563c9dd926c804d91d7b84c59516678ccb32d039038049fc20eb22547c88fb)
side2_source(vma GPUOpen-LibrariesAndSDKs/VulkanMemoryAllocator v3.2.1 5e7749504cb802427ffb7bec38a0b6a15db46ae253f00560acb3e624d9fe695c)
find_program(GLSLC glslc REQUIRED)
foreach(shader IN ITEMS quad.vert quad.frag)
  string(REPLACE "." "_" symbol ${shader})
  set(header "${CMAKE_CURRENT_BINARY_DIR}/${symbol}.inc")
  add_custom_command(OUTPUT "${header}" COMMAND "${GLSLC}" -mfmt=c
    "${PROJECT_SOURCE_DIR}/shaders/${shader}" -o "${header}"
    DEPENDS "${PROJECT_SOURCE_DIR}/shaders/${shader}" VERBATIM)
  list(APPEND shader_headers "${header}")
endforeach()
add_executable(side2 main.cpp workspace.cpp panes.cpp lua/ui.cpp gfx/font.cpp gfx/backend.cpp
  gfx/allocator.cpp "${volk_SOURCE_DIR}/volk.c" ${shader_headers})
target_include_directories(side2 SYSTEM PRIVATE "${volk_SOURCE_DIR}" "${vma_SOURCE_DIR}/include"
  "${vkheaders_SOURCE_DIR}/include")
target_include_directories(side2 PRIVATE "${CMAKE_CURRENT_BINARY_DIR}")
target_compile_definitions(side2 PRIVATE VK_NO_PROTOTYPES VMA_STATIC_VULKAN_FUNCTIONS=0 VMA_DYNAMIC_VULKAN_FUNCTIONS=1)
target_link_libraries(side2 PRIVATE side2_shared PkgConfig::sdl3 PkgConfig::freetype2 PkgConfig::harfbuzz
  PkgConfig::luajit PkgConfig::fontconfig ${CMAKE_DL_LIBS})
set_target_properties(side2 PROPERTIES RUNTIME_OUTPUT_DIRECTORY "${PROJECT_BINARY_DIR}")
file(MAKE_DIRECTORY "${PROJECT_BINARY_DIR}/lua/ui")
configure_file("${PROJECT_SOURCE_DIR}/lua/ui/init.lua" "${PROJECT_BINARY_DIR}/lua/ui/init.lua" COPYONLY)

if(BUILD_TESTING)
  target_sources(side2_daemon_tests PRIVATE workspace.cpp)
  target_compile_definitions(side2_daemon_tests PRIVATE SIDE2_TEST_DESKTOP)
  add_test(NAME client_input COMMAND side2_daemon_tests client_input $<TARGET_FILE:side2d>)
  set_tests_properties(client_input PROPERTIES TIMEOUT 30)
  add_test(NAME client_hydration COMMAND side2_daemon_tests client_hydration
    $<TARGET_FILE:side2d> $<TARGET_FILE:side2> "${PROJECT_SOURCE_DIR}/lua/ui/init.lua")
  set_tests_properties(client_hydration PROPERTIES TIMEOUT 30)
endif()
