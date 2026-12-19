cmake_minimum_required(VERSION 3.21)
project(guidecast_windows_tests LANGUAGES C CXX)
add_executable(windows_power power_lifecycle_test.cpp)
target_compile_features(windows_power PRIVATE cxx_std_17)
add_executable(windows_envelope
  "../../../../packages/shared/vault/vault_platform/test/windows_envelope.c")
target_link_libraries(windows_envelope PRIVATE advapi32 crypt32 ole32)
