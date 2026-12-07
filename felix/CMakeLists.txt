# F.E.L.I.X. (Field Exploration and Locomotion Intelligence Experiment) - C++17, standard library + sockets only.
# Builds on Windows (MSVC or MinGW), Linux x86_64, Linux aarch64 (Raspberry Pi) and macOS.
#
#   cmake -S . -B build          (Release by default)
#   cmake --build build -j
#   ctest --test-dir build --output-on-failure
cmake_minimum_required(VERSION 3.13)
project(felix CXX)

if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
  set(CMAKE_BUILD_TYPE Release CACHE STRING "Build type" FORCE)
endif()

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

if(MSVC)
  add_compile_options(/W4 /permissive- /fp:precise)
  add_compile_definitions(_CRT_SECURE_NO_WARNINGS NOMINMAX WIN32_LEAN_AND_MEAN)
else()
  add_compile_options(-Wall -Wextra)
  # No fused multiply-add: keeps network outputs bit-identical between the
  # PC and the Pi (ARM compilers would otherwise fuse a*b+c by default).
  add_compile_options(-ffp-contract=off)
  set(CMAKE_CXX_FLAGS_RELEASE "-O2 -DNDEBUG")  # CMake's default would be -O3
endif()

find_package(Threads REQUIRED)

# Everything except main() goes into one library that the tools and tests share.
add_library(felix_core STATIC
  src/json.cpp
  src/protocol.cpp
  src/net.cpp
  src/mlp.cpp
  src/mock_env.cpp
  src/remote_env.cpp
  src/agents.cpp
  src/episode.cpp
  src/es_trainer.cpp
  src/sweep.cpp
  src/cli.cpp
  src/general_trainer.cpp
  src/imitation.cpp
  src/ppo.cpp
  src/frc.cpp
)
target_include_directories(felix_core PUBLIC include)
target_link_libraries(felix_core PUBLIC Threads::Threads)
if(WIN32)
  target_link_libraries(felix_core PUBLIC ws2_32)
  target_compile_definitions(felix_core PUBLIC _WIN32_WINNT=0x0601)  # Windows 7+ socket API (inet_pton)
endif()

add_executable(felix_agent src/main.cpp)
target_link_libraries(felix_agent PRIVATE felix_core)

add_executable(felix_imitate tools/imitate.cpp)
target_link_libraries(felix_imitate PRIVATE felix_core)

add_executable(felix_driver_ppo tools/driver_ppo.cpp)
target_link_libraries(felix_driver_ppo PRIVATE felix_core Threads::Threads)

add_executable(mock_server tools/mock_server.cpp)
target_link_libraries(mock_server PRIVATE felix_core)

# ---- Tests (no framework; each test is a small program run by ctest) ----
enable_testing()
foreach(t test_mlp test_protocol test_remote_train test_levels test_general test_ppo test_frc)
  add_executable(${t} tests/${t}.cpp)
  target_link_libraries(${t} PRIVATE felix_core)
  add_test(NAME ${t} COMMAND ${t} WORKING_DIRECTORY ${CMAKE_CURRENT_SOURCE_DIR}/tests)
endforeach()
