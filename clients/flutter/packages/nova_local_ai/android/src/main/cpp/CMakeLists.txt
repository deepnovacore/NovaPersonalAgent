# The on-device LLM for Android: llama.cpp with multimodal input (mtmd), at the release the desktop app pins
# (LLAMA_CPP_RELEASE in clients/desktop/src/main/local-models/llama-server.mjs).
#
# ggml backends are loadable modules (GGML_BACKEND_DL) found in the app's native library directory: one CPU module
# per Arm feature level; ggml picks the best one this phone runs, so no phone gets an instruction it lacks.
cmake_minimum_required(VERSION 3.22)
project(nova_llm C CXX)

include(FetchContent)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(BUILD_SHARED_LIBS ON CACHE BOOL "" FORCE)

# Sources are fetched by URL and checked by digest; FETCHCONTENT_SOURCE_DIR_<NAME> points a build at a local copy.
FetchContent_Declare(llama_cpp
    URL https://github.com/ggml-org/llama.cpp/archive/refs/tags/b12400.tar.gz
    URL_HASH SHA256=b980871f203e1901805a34966987af8d3167decb3c08fef6c0b2fa7f79632059)

set(GGML_BACKEND_DL ON CACHE BOOL "" FORCE)
set(GGML_CPU_ALL_VARIANTS ON CACHE BOOL "" FORCE)
set(GGML_NATIVE OFF CACHE BOOL "" FORCE)
set(GGML_OPENMP OFF CACHE BOOL "" FORCE)
set(GGML_LLAMAFILE OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_COMMON ON CACHE BOOL "" FORCE)
set(LLAMA_BUILD_MTMD ON CACHE BOOL "" FORCE)
set(LLAMA_BUILD_TOOLS OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_TESTS OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_SERVER OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_APP OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_UI OFF CACHE BOOL "" FORCE)
set(LLAMA_CURL OFF CACHE BOOL "" FORCE)
set(LLAMA_OPENSSL OFF CACHE BOOL "" FORCE)
FetchContent_MakeAvailable(llama_cpp)

# mtmd is a tool target in llama.cpp; it is added here when the tools directory is off.
if (NOT TARGET mtmd)
    add_subdirectory(${llama_cpp_SOURCE_DIR}/tools/mtmd ${CMAKE_BINARY_DIR}/mtmd)
endif ()

add_library(nova_llm SHARED nova_llm.cpp)
target_link_libraries(nova_llm PRIVATE llama mtmd llama-common ggml android log)
target_compile_options(nova_llm PRIVATE -Wall -O2)
