cmake_minimum_required(VERSION 3.24)
project(NOCTURNEVideo VERSION 0.1.0 LANGUAGES CXX OBJCXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_OBJCXX_STANDARD 20)
set(CMAKE_OBJCXX_STANDARD_REQUIRED ON)

if(NOT APPLE)
  message(FATAL_ERROR "NOCTURNE Video currently targets macOS only.")
endif()

set(CMAKE_OSX_DEPLOYMENT_TARGET "13.0" CACHE STRING "Minimum supported macOS version")
if(NOT CMAKE_OSX_ARCHITECTURES)
  set(CMAKE_OSX_ARCHITECTURES "x86_64" CACHE STRING "Target architecture" FORCE)
endif()

add_executable(NOCTURNEVideo MACOSX_BUNDLE
  src/main.mm
  src/EditorAppDelegate.mm
  src/TimelineEngine.cpp
  src/AudioMixerView.mm
)
target_include_directories(NOCTURNEVideo PRIVATE src)
target_compile_options(NOCTURNEVideo PRIVATE -Wall -Wextra -fobjc-arc)
target_link_libraries(NOCTURNEVideo PRIVATE
  "-framework AppKit" "-framework AVKit" "-framework AVFoundation" "-framework AVFAudio"
  "-framework CoreMedia" "-framework CoreVideo" "-framework VideoToolbox"
  "-framework Metal" "-framework QuartzCore"
)
set_target_properties(NOCTURNEVideo PROPERTIES
  OUTPUT_NAME "NOCTURNE Video"
  MACOSX_BUNDLE_GUI_IDENTIFIER "com.nocturnefx.video"
  MACOSX_BUNDLE_BUNDLE_NAME "NOCTURNE Video"
  MACOSX_BUNDLE_BUNDLE_VERSION "${PROJECT_VERSION}"
  MACOSX_BUNDLE_SHORT_VERSION_STRING "${PROJECT_VERSION}"
  XCODE_ATTRIBUTE_CODE_SIGNING_ALLOWED "NO"
)
