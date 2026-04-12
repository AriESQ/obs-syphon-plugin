cmake_minimum_required(VERSION 3.28)

project(obs-syphon VERSION 1.0.0 LANGUAGES C OBJC)

# ── macOS only ──────────────────────────────────────────────────────
if(NOT APPLE)
  message(FATAL_ERROR "obs-syphon is a macOS-only plugin (Syphon is macOS-only)")
endif()

set(CMAKE_OSX_DEPLOYMENT_TARGET "12.0" CACHE STRING "Minimum macOS version")

# Universal binary (Apple Silicon + Intel)
if(NOT CMAKE_OSX_ARCHITECTURES)
  set(CMAKE_OSX_ARCHITECTURES "arm64;x86_64" CACHE STRING "Build architectures")
endif()

# ── OBS SDK ─────────────────────────────────────────────────────────
# Two modes:
#   1) find_package(libobs) — works when the OBS SDK is installed via cmake
#   2) Fallback: use local obs-studio source (deps/obs-studio-src) for
#      headers and the installed OBS.app for the dynamic libraries.

set(OBS_USE_LOCAL_DEPS OFF)

if(DEFINED OBS_DIR)
  list(APPEND CMAKE_PREFIX_PATH "${OBS_DIR}")
endif()

find_package(libobs QUIET)
find_package(obs-frontend-api QUIET)

if(TARGET OBS::libobs AND TARGET OBS::obs-frontend-api)
  message(STATUS "Using OBS SDK via find_package")
else()
  message(STATUS "OBS SDK not found via cmake — using local deps fallback")
  set(OBS_USE_LOCAL_DEPS ON)

  # Verify local source headers exist
  set(OBS_SRC_DIR "${CMAKE_SOURCE_DIR}/deps/obs-studio-src")
  if(NOT EXISTS "${OBS_SRC_DIR}/libobs/obs-module.h")
    message(FATAL_ERROR
      "OBS source headers not found at ${OBS_SRC_DIR}.\n"
      "Run: cd deps && git clone --depth 1 --branch 32.1.1 "
      "https://github.com/obsproject/obs-studio.git obs-studio-src"
    )
  endif()

  # Find the OBS.app dynamic libraries
  set(OBS_APP "/Applications/OBS.app")
  set(OBS_FRAMEWORKS "${OBS_APP}/Contents/Frameworks")

  find_library(LIBOBS_LIBRARY obs PATHS "${OBS_FRAMEWORKS}" NO_DEFAULT_PATH)
  if(NOT LIBOBS_LIBRARY)
    # libobs might be a framework
    if(EXISTS "${OBS_FRAMEWORKS}/libobs.framework")
      set(LIBOBS_LIBRARY "${OBS_FRAMEWORKS}/libobs.framework")
    else()
      message(FATAL_ERROR
        "libobs not found in ${OBS_FRAMEWORKS}.\n"
        "Make sure OBS Studio is installed at /Applications/OBS.app"
      )
    endif()
  endif()

  # obs-frontend-api can be a dylib or symlinked
  find_library(OBS_FRONTEND_LIBRARY obs-frontend-api
    PATHS "${OBS_FRAMEWORKS}" NO_DEFAULT_PATH)
  if(NOT OBS_FRONTEND_LIBRARY)
    # Try the versioned name
    find_library(OBS_FRONTEND_LIBRARY obs-frontend-api.1
      PATHS "${OBS_FRAMEWORKS}" NO_DEFAULT_PATH)
  endif()
  if(NOT OBS_FRONTEND_LIBRARY)
    # Try direct path
    if(EXISTS "${OBS_FRAMEWORKS}/obs-frontend-api.dylib")
      set(OBS_FRONTEND_LIBRARY "${OBS_FRAMEWORKS}/obs-frontend-api.dylib")
    elseif(EXISTS "${OBS_FRAMEWORKS}/libobs-frontend-api.1.dylib")
      set(OBS_FRONTEND_LIBRARY "${OBS_FRAMEWORKS}/libobs-frontend-api.1.dylib")
    else()
      message(FATAL_ERROR "obs-frontend-api not found in ${OBS_FRAMEWORKS}")
    endif()
  endif()

  message(STATUS "Using OBS headers from: ${OBS_SRC_DIR}")
  message(STATUS "Using libobs from: ${LIBOBS_LIBRARY}")
  message(STATUS "Using obs-frontend-api from: ${OBS_FRONTEND_LIBRARY}")

  # Create imported targets to match the find_package interface
  add_library(OBS::libobs SHARED IMPORTED)
  set_target_properties(OBS::libobs PROPERTIES
    IMPORTED_LOCATION "${LIBOBS_LIBRARY}"
    INTERFACE_INCLUDE_DIRECTORIES "${OBS_SRC_DIR}/libobs;${OBS_SRC_DIR}/libobs/util"
  )
  # Handle libobs.framework vs plain dylib
  if(LIBOBS_LIBRARY MATCHES "\\.framework$")
    set_target_properties(OBS::libobs PROPERTIES
      IMPORTED_LOCATION "${LIBOBS_LIBRARY}/libobs"
    )
  endif()

  add_library(OBS::obs-frontend-api SHARED IMPORTED)
  set_target_properties(OBS::obs-frontend-api PROPERTIES
    IMPORTED_LOCATION "${OBS_FRONTEND_LIBRARY}"
    INTERFACE_INCLUDE_DIRECTORIES "${OBS_SRC_DIR}/frontend/api"
  )
endif()

# ── Find Syphon.framework ──────────────────────────────────────────
set(SYPHON_SEARCH_PATHS
  "${CMAKE_SOURCE_DIR}/deps"
  "/Applications/OBS.app/Contents/Frameworks"
  "/Library/Frameworks"
  "$ENV{HOME}/Library/Frameworks"
)

find_library(SYPHON_FRAMEWORK Syphon PATHS ${SYPHON_SEARCH_PATHS} NO_DEFAULT_PATH)
if(NOT SYPHON_FRAMEWORK)
  find_library(SYPHON_FRAMEWORK Syphon)
endif()

if(NOT SYPHON_FRAMEWORK)
  message(FATAL_ERROR
    "Syphon.framework not found. Place it in deps/ or set SYPHON_FRAMEWORK.\n"
    "Build from source: https://github.com/Syphon/Syphon-Framework\n"
    "Or copy from OBS.app: /Applications/OBS.app/Contents/Frameworks/Syphon.framework"
  )
endif()

message(STATUS "Found Syphon.framework: ${SYPHON_FRAMEWORK}")

# ── Find system frameworks ──────────────────────────────────────────
find_library(COCOA Cocoa REQUIRED)
find_library(IOSURFACE IOSurface REQUIRED)

# ── Plugin target ───────────────────────────────────────────────────
add_library(${PROJECT_NAME} MODULE
  src/plugin-main.m
  src/syphon-obs-server.m
  src/syphon-output.m
  src/syphon-filter.m
  src/syphon-settings.m
)

# Find simde (needed by OBS headers for ARM SIMD compatibility)
find_path(SIMDE_INCLUDE_DIR simde/x86/sse2.h
  PATHS /opt/homebrew/opt/simde/include /usr/local/include
  NO_DEFAULT_PATH
)
if(NOT SIMDE_INCLUDE_DIR)
  find_path(SIMDE_INCLUDE_DIR simde/x86/sse2.h)
endif()

target_include_directories(${PROJECT_NAME} PRIVATE
  "${CMAKE_SOURCE_DIR}/src"
  "${SYPHON_FRAMEWORK}/Headers"
  ${SIMDE_INCLUDE_DIR}
)

target_link_libraries(${PROJECT_NAME} PRIVATE
  OBS::libobs
  OBS::obs-frontend-api
  "${SYPHON_FRAMEWORK}"
  ${COCOA}
  ${IOSURFACE}
)

# Objective-C ARC + suppress OpenGL deprecation warnings
target_compile_options(${PROJECT_NAME} PRIVATE
  -fobjc-arc
  -Wno-deprecated-declarations
)

# ── Bundle configuration ────────────────────────────────────────────
set_target_properties(${PROJECT_NAME} PROPERTIES
  BUNDLE TRUE
  BUNDLE_EXTENSION "plugin"
  OUTPUT_NAME "obs-syphon"
  MACOSX_BUNDLE_IDENTIFIER "com.ryanrotella.obs-syphon"
  MACOSX_BUNDLE_INFO_STRING "OBS Syphon Plugin ${PROJECT_VERSION}"
  MACOSX_BUNDLE_SHORT_VERSION_STRING "${PROJECT_VERSION}"
  MACOSX_BUNDLE_BUNDLE_VERSION "${PROJECT_VERSION}"
  XCODE_ATTRIBUTE_PRODUCT_BUNDLE_IDENTIFIER "com.ryanrotella.obs-syphon"
)

# ── Post-build: copy Syphon.framework into plugin bundle ────────────
add_custom_command(TARGET ${PROJECT_NAME} POST_BUILD
  COMMAND ${CMAKE_COMMAND} -E make_directory
    "$<TARGET_BUNDLE_DIR:${PROJECT_NAME}>/Contents/Frameworks"
  COMMAND ${CMAKE_COMMAND} -E copy_directory
    "${SYPHON_FRAMEWORK}"
    "$<TARGET_BUNDLE_DIR:${PROJECT_NAME}>/Contents/Frameworks/Syphon.framework"
  COMMENT "Bundling Syphon.framework into plugin"
)

# ── Post-build: copy locale data into plugin bundle ──────────────────
add_custom_command(TARGET ${PROJECT_NAME} POST_BUILD
  COMMAND ${CMAKE_COMMAND} -E make_directory
    "$<TARGET_BUNDLE_DIR:${PROJECT_NAME}>/Contents/Resources/data/locale"
  COMMAND ${CMAKE_COMMAND} -E copy_directory
    "${CMAKE_SOURCE_DIR}/data/locale"
    "$<TARGET_BUNDLE_DIR:${PROJECT_NAME}>/Contents/Resources/data/locale"
  COMMENT "Copying locale data into plugin bundle"
)

# ── Install ─────────────────────────────────────────────────────────
set(OBS_PLUGIN_DIR "$ENV{HOME}/Library/Application Support/obs-studio/plugins"
  CACHE PATH "OBS Studio plugins directory")

install(DIRECTORY "$<TARGET_BUNDLE_DIR:${PROJECT_NAME}>"
  DESTINATION "${OBS_PLUGIN_DIR}"
)

message(STATUS "obs-syphon ${PROJECT_VERSION} configured for macOS ${CMAKE_OSX_DEPLOYMENT_TARGET}")
message(STATUS "Install target: ${OBS_PLUGIN_DIR}")
