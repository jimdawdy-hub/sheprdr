cmake_minimum_required(VERSION 3.20)
project(sheprdr_media_bridge LANGUAGES C)

find_package(Threads REQUIRED)
include(CTest)

add_library(sheprdr_media STATIC media.c)
target_include_directories(sheprdr_media PUBLIC include)
target_compile_features(sheprdr_media PUBLIC c_std_11)
target_link_libraries(sheprdr_media PRIVATE Threads::Threads)

if(BUILD_TESTING)
    add_executable(sheprdr_media_test tests/media_test.c)
    target_link_libraries(sheprdr_media_test PRIVATE sheprdr_media Threads::Threads)
    add_test(NAME sheprdr_media_test COMMAND sheprdr_media_test)
    set_tests_properties(sheprdr_media_test PROPERTIES TIMEOUT 10)
endif()
