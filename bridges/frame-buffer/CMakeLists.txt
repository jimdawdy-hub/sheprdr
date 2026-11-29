cmake_minimum_required(VERSION 3.20)
project(sheprdr_frame_buffer LANGUAGES C)

find_package(Threads REQUIRED)
include(CTest)

add_library(sheprdr_frame STATIC frame_store.c)
target_include_directories(sheprdr_frame PUBLIC include)
target_compile_features(sheprdr_frame PUBLIC c_std_11)
target_link_libraries(sheprdr_frame PUBLIC Threads::Threads)

if(BUILD_TESTING)
    add_executable(sheprdr_frame_test tests/frame_store_test.c)
    target_link_libraries(sheprdr_frame_test PRIVATE sheprdr_frame)
    add_test(NAME sheprdr_frame_test COMMAND sheprdr_frame_test)
endif()
