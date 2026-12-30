# Builds easyaudio, the program Stems cleans its stems with. prepare.sh runs this.
cmake_minimum_required(VERSION 3.22)
project(EasyAudioForStems VERSION 1.0.4 LANGUAGES C CXX OBJC OBJCXX)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
add_subdirectory(${JUCE_DIR} juce EXCLUDE_FROM_ALL)

juce_add_console_app(easyaudio PRODUCT_NAME "easyaudio")
file(GLOB SOURCES ${CMAKE_CURRENT_SOURCE_DIR}/EasyAudio/Source/*.cpp ${CMAKE_CURRENT_SOURCE_DIR}/EasyAudio/Source/mmc/*.cpp)
target_sources(easyaudio PRIVATE main.cpp ${SOURCES})
target_include_directories(easyaudio PRIVATE EasyAudio/Source)
target_compile_definitions(easyaudio PRIVATE JUCE_WEB_BROWSER=0 JUCE_USE_CURL=0 JucePlugin_VersionString="${PROJECT_VERSION}"
    JucePlugin_Name="EasyAudio" JUCE_STANDALONE_APPLICATION=1)
target_link_libraries(easyaudio PRIVATE juce::juce_audio_utils juce::juce_dsp juce::juce_recommended_config_flags)
