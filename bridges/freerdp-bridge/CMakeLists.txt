cmake_minimum_required(VERSION 3.20)
project(sheprdr_freerdp_bridge LANGUAGES C)

find_package(FreeRDP 3.33.1 EXACT CONFIG REQUIRED)
find_package(FreeRDP-Client 3.33.1 EXACT CONFIG REQUIRED)
find_package(OpenSSL 3...<4 REQUIRED COMPONENTS Crypto)
find_package(Threads REQUIRED)
include(CTest)
include(GNUInstallDirs)

add_subdirectory(../frame-buffer frame-buffer)
add_library(sheprdr_rdp STATIC rdp_session.c rdp_keyboard.c rdp_clipboard.c)
target_include_directories(sheprdr_rdp PUBLIC include)
if(SHEPRDR_OPENSSL_HEADERS AND IS_DIRECTORY "${SHEPRDR_OPENSSL_HEADERS}/openssl")
    target_include_directories(sheprdr_rdp BEFORE PRIVATE "${SHEPRDR_OPENSSL_HEADERS}")
endif()
target_compile_features(sheprdr_rdp PUBLIC c_std_11)
target_link_libraries(sheprdr_rdp PUBLIC sheprdr_frame
    PRIVATE freerdp freerdp-client winpr OpenSSL::Crypto Threads::Threads)

configure_file(sheprdr-rdp.pc.in sheprdr-rdp.pc @ONLY)
install(TARGETS sheprdr_rdp sheprdr_frame ARCHIVE DESTINATION "${CMAKE_INSTALL_LIBDIR}")
install(FILES include/sheprdr_rdp.h ../frame-buffer/include/sheprdr_frame.h
    DESTINATION "${CMAKE_INSTALL_INCLUDEDIR}")
install(FILES "${CMAKE_CURRENT_BINARY_DIR}/sheprdr-rdp.pc"
    DESTINATION "${CMAKE_INSTALL_LIBDIR}/pkgconfig")

if(BUILD_TESTING)
    add_subdirectory(../media-bridge media-bridge)
    add_executable(sheprdr_rdp_audin_test tests/audin_test.c rdp_audin.c)
    target_link_libraries(sheprdr_rdp_audin_test PRIVATE sheprdr_media freerdp freerdp-client winpr)
    add_test(NAME sheprdr_rdp_audin_test COMMAND sheprdr_rdp_audin_test)
    set_tests_properties(sheprdr_rdp_audin_test PROPERTIES TIMEOUT 10)

    # FreeRDP 3.33.1 keeps the camera HAL private. Use the pinned client in this
    # test only, without linking its platform capture or movie backends.
    set(rdpecam "${CMAKE_CURRENT_SOURCE_DIR}/../../vendor/src/freerdp/channels/rdpecam")
    add_executable(sheprdr_rdp_camera_test tests/camera_test.c rdp_camera.c
        "${rdpecam}/client/camera_device_enum_main.c"
        "${rdpecam}/client/encoding.c")
    target_include_directories(sheprdr_rdp_camera_test PRIVATE "${rdpecam}/client" "${rdpecam}/common")
    target_link_libraries(sheprdr_rdp_camera_test PRIVATE sheprdr_media freerdp freerdp-client winpr)
    add_test(NAME sheprdr_rdp_camera_test COMMAND sheprdr_rdp_camera_test)
    set_tests_properties(sheprdr_rdp_camera_test PROPERTIES TIMEOUT 10)

    add_executable(sheprdr_rdp_clipboard_test tests/clipboard_test.c)
    target_link_libraries(sheprdr_rdp_clipboard_test PRIVATE sheprdr_rdp freerdp-client)
    add_test(NAME sheprdr_rdp_clipboard_test COMMAND sheprdr_rdp_clipboard_test)
    add_executable(sheprdr_rdp_test tests/session_test.c)
    target_link_libraries(sheprdr_rdp_test PRIVATE sheprdr_rdp freerdp-client)
    add_test(NAME sheprdr_rdp_test COMMAND sheprdr_rdp_test)
    set_tests_properties(sheprdr_rdp_test PROPERTIES TIMEOUT 10)
    find_package(Python3 COMPONENTS Interpreter REQUIRED)
    find_program(OPENSSL_TOOL openssl REQUIRED)
    add_test(NAME sheprdr_rdp_certificate_test COMMAND "${Python3_EXECUTABLE}"
        "${CMAKE_CURRENT_SOURCE_DIR}/tests/certificate_peer.py" $<TARGET_FILE:sheprdr_rdp_test> "${OPENSSL_TOOL}")
    set_tests_properties(sheprdr_rdp_certificate_test PROPERTIES TIMEOUT 20)

    foreach(suite IN ITEMS resize connection audio)
        set(target sheprdr_rdp_${suite}_test)
        add_executable(${target} tests/${suite}_test.c)
        target_include_directories(${target} BEFORE PRIVATE $<TARGET_PROPERTY:sheprdr_rdp,INCLUDE_DIRECTORIES>)
        target_link_libraries(${target} PRIVATE sheprdr_rdp freerdp freerdp-client winpr OpenSSL::Crypto)
        add_test(NAME ${target} COMMAND ${target})
        set_tests_properties(${target} PROPERTIES TIMEOUT 10)
    endforeach()

    add_executable(sheprdr_rdp_keyboard_test tests/keyboard_test.c)
    target_link_libraries(sheprdr_rdp_keyboard_test PRIVATE sheprdr_rdp winpr)
    add_test(NAME sheprdr_rdp_keyboard_test COMMAND sheprdr_rdp_keyboard_test)
endif()
