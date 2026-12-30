cmake_minimum_required(VERSION 3.22)
project(Sheprdr LANGUAGES C CXX)
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
include(CTest)
find_package(Qt6 6.5 REQUIRED COMPONENTS Widgets Network DBus)
if(NOT TARGET Qt6::GuiPrivate)
    find_package(Qt6 REQUIRED COMPONENTS GuiPrivate)
endif()
find_package(PkgConfig REQUIRED)
pkg_check_modules(SECRET REQUIRED IMPORTED_TARGET libsecret-1)
pkg_check_modules(PULSE REQUIRED IMPORTED_TARGET libpulse)
pkg_check_modules(AV REQUIRED IMPORTED_TARGET libavcodec libavutil libswscale)
pkg_check_modules(WAYLAND REQUIRED IMPORTED_TARGET wayland-client)
pkg_get_variable(protocols wayland-protocols pkgdatadir)
find_program(WAYLAND_SCANNER wayland-scanner REQUIRED)
set(inhibit_xml "${protocols}/unstable/keyboard-shortcuts-inhibit/keyboard-shortcuts-inhibit-unstable-v1.xml")
add_custom_command(OUTPUT shortcuts-inhibit.c shortcuts-inhibit.h
    COMMAND "${WAYLAND_SCANNER}" client-header "${inhibit_xml}" shortcuts-inhibit.h
    COMMAND "${WAYLAND_SCANNER}" private-code "${inhibit_xml}" shortcuts-inhibit.c
    DEPENDS "${inhibit_xml}" VERBATIM)
# Unmodified hyprwm/hyprland-protocols at 825b71324c8b1b49ef138d2e059e60c87bbe758c.
set(lock_xml "${CMAKE_CURRENT_SOURCE_DIR}/protocols/hyprland-lock-notify-v1.xml")
add_custom_command(OUTPUT lock-notify.c lock-notify.h
    COMMAND "${WAYLAND_SCANNER}" client-header "${lock_xml}" lock-notify.h
    COMMAND "${WAYLAND_SCANNER}" private-code "${lock_xml}" lock-notify.c
    DEPENDS "${lock_xml}" VERBATIM)

set(prefix "${CMAKE_CURRENT_SOURCE_DIR}/../vendor/build/freerdp-prefix")
if(NOT EXISTS "${prefix}/include/freerdp3/freerdp/version.h")
    message(FATAL_ERROR "Run make native-deps in the repository root first.")
endif()
list(PREPEND CMAKE_PREFIX_PATH "${prefix}")
find_package(FreeRDP 3.33.1 EXACT CONFIG REQUIRED NO_DEFAULT_PATH PATHS "${prefix}")
function(add_bridges)
    set(BUILD_TESTING OFF)
    add_subdirectory(../bridges/freerdp-bridge rdp)
    add_subdirectory(../bridges/moonlight-bridge moonlight)
endfunction()
add_bridges()

# Single-header toml++ 3.4.0, including its MIT license.
file(DOWNLOAD
    https://raw.githubusercontent.com/marzer/tomlplusplus/30172438cee64926dc41fdd9c11fb3ba5b2ba9de/toml.hpp
    "${CMAKE_CURRENT_BINARY_DIR}/deps/toml.hpp"
    EXPECTED_HASH SHA256=6b5172ad4dd6519aec67b919181fa7a38a2234131e5b2afa232dfe444819783e TLS_VERIFY ON)

set(CMAKE_AUTOMOC ON)
add_library(video STATIC src/linux/video.cpp)
target_include_directories(video PUBLIC src)
target_compile_options(video PRIVATE -Wall -Wextra -Wpedantic)
target_link_libraries(video PUBLIC Qt6::Gui PRIVATE PkgConfig::AV)
add_library(tiles STATIC src/profile.cpp src/linux/keys.cpp src/session.cpp src/rdp.cpp src/tile.cpp src/workspace.cpp
    src/broadcast.cpp
    src/clipboard.cpp src/rdp_clipboard.cpp src/sunshine_clipboard.cpp
    src/sunshine.cpp src/sunshine_http.cpp src/stream.cpp src/host.cpp
    src/linux/shortcuts.cpp shortcuts-inhibit.c shortcuts-inhibit.h)
target_sources(tiles PRIVATE src/recovery.cpp src/sharing.cpp)
target_link_libraries(tiles PRIVATE Qt6::DBus)
target_include_directories(tiles PUBLIC src PRIVATE "${CMAKE_CURRENT_BINARY_DIR}/deps" "${CMAKE_CURRENT_BINARY_DIR}")
target_sources(tiles PRIVATE src/views.cpp src/palette.cpp)
target_compile_options(tiles PRIVATE -Wall -Wextra -Wpedantic)
target_sources(tiles PRIVATE src/audio.cpp src/linux/microphone.cpp src/linux/camera.cpp
    src/linux/media_privacy.cpp lock-notify.c lock-notify.h)
target_link_libraries(tiles PRIVATE PkgConfig::PULSE PkgConfig::AV)
target_link_libraries(tiles PUBLIC Qt6::Widgets Qt6::Network sheprdr_media PRIVATE sheprdr_rdp freerdp winpr
    sheprdr_moonlight video Qt6::GuiPrivate PkgConfig::WAYLAND)
target_sources(tiles PRIVATE src/settings_io.cpp src/preferences.cpp src/document.cpp
    src/launcher.cpp src/setup.cpp src/discovery.cpp src/roster.cpp src/roster_stream.cpp src/roster_watch.cpp)
set(starter_dir "${CMAKE_CURRENT_SOURCE_DIR}/../app/Sheprdr/Config")
qt_add_resources(tiles starter PREFIX / BASE "${starter_dir}" FILES "${starter_dir}/starter.toml")
add_executable(sheprdr src/main.cpp src/linux/credentials.cpp)
target_link_libraries(tiles PRIVATE Qt6::DBus)
target_link_libraries(sheprdr PRIVATE tiles PkgConfig::SECRET)
set(icons "${CMAKE_CURRENT_SOURCE_DIR}/../assets/icon")
qt_add_resources(sheprdr icon PREFIX / BASE "${icons}" FILES "${icons}/sheprdr-256.png")
# The menu entry starts this build from the repository root, where config.toml lives.
get_filename_component(repository "${CMAKE_CURRENT_SOURCE_DIR}/.." ABSOLUTE)
configure_file(sheprdr.desktop.in sheprdr.desktop @ONLY)
install(FILES "${CMAKE_CURRENT_BINARY_DIR}/sheprdr.desktop" DESTINATION share/applications COMPONENT menu)
install(FILES "${icons}/sheprdr.svg" DESTINATION share/icons/hicolor/scalable/apps COMPONENT menu)
install(FILES "${icons}/sheprdr-256.png" RENAME sheprdr.png
    DESTINATION share/icons/hicolor/256x256/apps COMPONENT menu)
set_target_properties(sheprdr-moonlight-helper PROPERTIES RUNTIME_OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}")
find_program(GO go REQUIRED)
add_custom_target(clipboard_helper
    COMMAND "${GO}" build -o "${CMAKE_CURRENT_BINARY_DIR}/cliphub-desktop" ./cmd/cliphub-desktop
    WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/../cliphub" VERBATIM)
add_dependencies(sheprdr sheprdr-moonlight-helper clipboard_helper)

if(BUILD_TESTING)
    find_package(Qt6 REQUIRED COMPONENTS Test)
    function(desktop_test name)
        add_executable(${name} tests/${name}.cpp)
        target_link_libraries(${name} PRIVATE tiles Qt6::Test)
        add_test(NAME ${name} COMMAND ${name})
        set_tests_properties(${name} PROPERTIES TIMEOUT 30 ENVIRONMENT "QT_QPA_PLATFORM=offscreen")
    endfunction()
    desktop_test(host_test)
    desktop_test(profile_test)
    desktop_test(settings_io_test)
    desktop_test(preferences_test)
    desktop_test(roster_test)
    desktop_test(setup_test)
    target_sources(setup_test PRIVATE tests/rdp_peer.cpp)
    target_link_libraries(setup_test PRIVATE freerdp winpr)
    desktop_test(keyring_test)
    target_sources(keyring_test PRIVATE src/linux/credentials.cpp)
    target_link_libraries(keyring_test PRIVATE PkgConfig::SECRET)
    target_link_options(keyring_test PRIVATE -Wl,--wrap=secret_password_lookup_sync -Wl,--wrap=secret_password_search_sync)
    desktop_test(palette_test)
    desktop_test(layout_test)
    target_sources(layout_test PRIVATE tests/rdp_peer.cpp)
    target_link_libraries(layout_test PRIVATE freerdp winpr)
    desktop_test(sunshine_test)
    desktop_test(audio_test)
    target_link_libraries(audio_test PRIVATE PkgConfig::PULSE)
    desktop_test(input_session_test)
    target_sources(input_session_test PRIVATE tests/rdp_peer.cpp)
    target_link_libraries(input_session_test PRIVATE sheprdr_rdp freerdp winpr)
    target_link_options(input_session_test PRIVATE -Wl,--wrap=sheprdr_rdp_start_tile -Wl,--wrap=sheprdr_rdp_start)
    desktop_test(microphone_test)
    target_link_libraries(microphone_test PRIVATE PkgConfig::PULSE)
    desktop_test(camera_test)
    target_link_libraries(camera_test PRIVATE PkgConfig::AV)
    desktop_test(media_privacy_test)
    pkg_check_modules(WAYLAND_SERVER REQUIRED IMPORTED_TARGET wayland-server)
    add_custom_command(OUTPUT lock-notify-server.h
        COMMAND "${WAYLAND_SCANNER}" server-header "${lock_xml}" lock-notify-server.h
        DEPENDS "${lock_xml}" VERBATIM)
    target_sources(media_privacy_test PRIVATE lock-notify-server.h)
    target_include_directories(media_privacy_test PRIVATE "${CMAKE_CURRENT_BINARY_DIR}")
    target_link_libraries(media_privacy_test PRIVATE Qt6::DBus PkgConfig::WAYLAND PkgConfig::WAYLAND_SERVER)
    desktop_test(sharing_test)
    target_sources(sharing_test PRIVATE tests/rdp_peer.cpp)
    target_link_libraries(sharing_test PRIVATE sheprdr_rdp freerdp winpr)
    desktop_test(http_test)
    desktop_test(recovery_test)
    desktop_test(initial_test)
    desktop_test(rdp_test)
    target_sources(rdp_test PRIVATE tests/rdp_peer.cpp)
    target_link_libraries(rdp_test PRIVATE freerdp winpr)

    add_executable(decoder_smoke tests/decoder_smoke.cpp)
    target_link_libraries(decoder_smoke PRIVATE video PkgConfig::AV)
    target_link_options(decoder_smoke PRIVATE -Wl,--wrap=av_hwframe_transfer_data)
    add_executable(pattern tests/pattern.cpp)
    target_link_libraries(pattern PRIVATE Qt6::Widgets)
    add_executable(rdp_source tests/rdp_source.cpp tests/rdp_peer.cpp)
    target_link_libraries(rdp_source PRIVATE tiles freerdp winpr)
    add_executable(wayland_test tests/wayland_test.cpp tests/rdp_peer.cpp)
    target_link_libraries(wayland_test PRIVATE tiles Qt6::Test freerdp winpr)
    add_dependencies(wayland_test pattern)
    add_executable(live_test tests/live_test.cpp tests/rdp_peer.cpp)
    target_link_libraries(live_test PRIVATE sheprdr_rdp)
    target_link_options(live_test PRIVATE -Wl,--wrap=sheprdr_moonlight_set_audio
        -Wl,--wrap=sheprdr_rdp_start_tile -Wl,--wrap=sheprdr_rdp_start)
    target_link_libraries(live_test PRIVATE tiles Qt6::Test sheprdr_moonlight freerdp winpr)
    target_link_options(live_test PRIVATE -Wl,--wrap=sheprdr_moonlight_text -Wl,--wrap=sheprdr_moonlight_key -Wl,--wrap=sheprdr_moonlight_pointer
        -Wl,--wrap=sheprdr_moonlight_button -Wl,--wrap=sheprdr_moonlight_scroll)
    add_custom_target(guest_fixture
        COMMAND "${GO}" build -o "${CMAKE_CURRENT_BINARY_DIR}/cliphub-linux" ./cmd/cliphub-linux
        WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/../cliphub" VERBATIM)
    add_dependencies(guest_fixture clipboard_helper)
    add_dependencies(live_test pattern rdp_source sheprdr-moonlight-helper guest_fixture)
endif()

if(SHEPRDR_ARCH)
    include(arch/install.cmake)
endif()
