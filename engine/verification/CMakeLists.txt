cmake_minimum_required(VERSION 3.19)
project(OrielExtensionEngineVerification LANGUAGES CXX)
find_package(Qt6 REQUIRED COMPONENTS Core Gui Network WebEngineCore Test)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_AUTOMOC ON)
enable_testing()
add_executable(oriel-extension-engine-test extension_engine_test.cpp)
target_link_libraries(oriel-extension-engine-test PRIVATE
    Qt6::Core Qt6::Gui Qt6::Network Qt6::WebEngineCore Qt6::Test)
target_compile_definitions(oriel-extension-engine-test PRIVATE
    ORIEL_EXTENSION_FIXTURE_DIR="${CMAKE_CURRENT_SOURCE_DIR}/extension"
    ORIEL_EXTENSION_CRX_FIXTURE_DIR="${CMAKE_CURRENT_SOURCE_DIR}/fixtures")
add_test(NAME oriel-extension-engine COMMAND oriel-extension-engine-test)
