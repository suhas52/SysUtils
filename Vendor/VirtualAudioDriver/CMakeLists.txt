cmake_minimum_required(VERSION 3.16)
project(SysUtilitiesAudio CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

# Compile-time identity. VIRTUAL_AUDIO_TEAM_ID is empty for unsigned local builds and
# set from the signing identity for distributable builds.
set(VIRTUAL_AUDIO_TEAM_ID "" CACHE STRING "Signing Team ID baked into the bridge auth check")
set(VIRTUAL_AUDIO_BUNDLE_ID "com.suhas.SysUtilities" CACHE STRING "Authorized app bundle id")

include(FetchContent)
FetchContent_Declare(libASPL
  GIT_REPOSITORY https://github.com/gavv/libASPL.git
  GIT_TAG v3.1.2)
FetchContent_MakeAvailable(libASPL)

add_library(SysUtilitiesAudio MODULE Driver.cpp auth.cpp)
set_target_properties(SysUtilitiesAudio PROPERTIES PREFIX "" SUFFIX "" OUTPUT_NAME "SysUtilitiesAudio")
target_compile_definitions(SysUtilitiesAudio PRIVATE
  VIRTUAL_AUDIO_TEAM_ID="${VIRTUAL_AUDIO_TEAM_ID}"
  VIRTUAL_AUDIO_BUNDLE_ID="${VIRTUAL_AUDIO_BUNDLE_ID}")
target_link_libraries(SysUtilitiesAudio PRIVATE libASPL)

find_library(LIB_CoreFoundation CoreFoundation REQUIRED)
find_library(LIB_CoreAudio CoreAudio REQUIRED)
find_library(LIB_Security Security REQUIRED)
target_link_libraries(SysUtilitiesAudio PRIVATE ${LIB_CoreFoundation} ${LIB_CoreAudio} ${LIB_Security})

# Assemble the .driver bundle directory.
set(BUNDLE "${CMAKE_BINARY_DIR}/SysUtilitiesAudio.driver")
add_custom_command(TARGET SysUtilitiesAudio POST_BUILD
  COMMAND ${CMAKE_COMMAND} -E make_directory "${BUNDLE}/Contents/MacOS"
  COMMAND ${CMAKE_COMMAND} -E make_directory "${BUNDLE}/Contents/Resources"
  COMMAND ${CMAKE_COMMAND} -E copy $<TARGET_FILE:SysUtilitiesAudio> "${BUNDLE}/Contents/MacOS/SysUtilitiesAudio"
  COMMAND ${CMAKE_COMMAND} -E copy "${CMAKE_CURRENT_SOURCE_DIR}/Info.plist" "${BUNDLE}/Contents/Info.plist"
  COMMENT "Assembling SysUtilitiesAudio.driver bundle")
add_test(NAME auth COMMAND auth_test)
