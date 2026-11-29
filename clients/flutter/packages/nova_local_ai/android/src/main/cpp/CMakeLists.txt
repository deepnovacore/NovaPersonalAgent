# The on-device LLM for Android: llama.cpp with multimodal input (mtmd), at the release the desktop app pins
# (LLAMA_CPP_RELEASE in clients/desktop/src/main/local-models/llama-server.mjs).
#
# ggml backends are loadable modules (GGML_BACKEND_DL) found in the app's native library directory:
#  - one CPU module per Arm feature level; ggml picks the best one this phone runs, so no phone gets an instruction
#    it lacks;
#  - the OpenCL module for MiniCPM-V's vision encoder on Adreno GPUs. It needs the phone's own libOpenCL.so, which the
#    app declares in its manifest (uses-native-library, not required). Phones without it run on the CPU.
# libOpenCL.so is built here only to link against and is never packaged: the phone's driver is used.
cmake_minimum_required(VERSION 3.22)
project(nova_llm C CXX)

include(FetchContent)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(BUILD_SHARED_LIBS ON CACHE BOOL "" FORCE)

# Sources are fetched by URL and checked by digest; FETCHCONTENT_SOURCE_DIR_<NAME> points a build at a local copy.
FetchContent_Declare(opencl_headers
    URL https://github.com/KhronosGroup/OpenCL-Headers/archive/refs/tags/v2025.07.22.tar.gz
    URL_HASH SHA256=98f0a3ea26b4aec051e533cb1750db2998ab8e82eda97269ed6efe66ec94a240)
FetchContent_Declare(opencl_icd_loader
    URL https://github.com/KhronosGroup/OpenCL-ICD-Loader/archive/refs/tags/v2025.07.22.tar.gz
    URL_HASH SHA256=dff7a0b11ad5b63a669358e3476e3dc889a4a361674e5b69b267b944d0794142)
FetchContent_Declare(llama_cpp
    URL https://github.com/ggml-org/llama.cpp/archive/refs/tags/b12400.tar.gz
    URL_HASH SHA256=b980871f203e1901805a34966987af8d3167decb3c08fef6c0b2fa7f79632059)

FetchContent_GetProperties(opencl_headers)
if (NOT opencl_headers_POPULATED)
    FetchContent_Populate(opencl_headers)
endif ()
FetchContent_GetProperties(opencl_icd_loader)
if (NOT opencl_icd_loader_POPULATED)
    FetchContent_Populate(opencl_icd_loader)
endif ()

# The ICD loader is configured and built now, outside this project, so that it is not one of the libraries the
# Android Gradle plugin packages; ggml-opencl links against it and resolves libOpenCL.so on the phone.
set(NOVA_OPENCL_STUB_DIR ${CMAKE_BINARY_DIR}/opencl-stub)
if (NOT EXISTS ${NOVA_OPENCL_STUB_DIR}/libOpenCL.so)
    execute_process(
        COMMAND ${CMAKE_COMMAND}
            -S ${opencl_icd_loader_SOURCE_DIR} -B ${NOVA_OPENCL_STUB_DIR}
            -G ${CMAKE_GENERATOR} -DCMAKE_MAKE_PROGRAM=${CMAKE_MAKE_PROGRAM}
            -DCMAKE_TOOLCHAIN_FILE=${CMAKE_TOOLCHAIN_FILE}
            -DANDROID_ABI=${ANDROID_ABI} -DANDROID_PLATFORM=${ANDROID_PLATFORM}
            -DCMAKE_BUILD_TYPE=Release
            -DOPENCL_ICD_LOADER_HEADERS_DIR=${opencl_headers_SOURCE_DIR}
            -DOPENCL_ICD_LOADER_BUILD_TESTING=OFF -DBUILD_TESTING=OFF -DENABLE_OPENCL_LAYERINFO=OFF
        RESULT_VARIABLE nova_icd_configure)
    if (NOT nova_icd_configure EQUAL 0)
        message(FATAL_ERROR "Could not configure the OpenCL ICD loader")
    endif ()
    execute_process(COMMAND ${CMAKE_COMMAND} --build ${NOVA_OPENCL_STUB_DIR} --target OpenCL
        RESULT_VARIABLE nova_icd_build)
    if (NOT nova_icd_build EQUAL 0)
        message(FATAL_ERROR "Could not build the OpenCL ICD loader")
    endif ()
endif ()
set(OpenCL_INCLUDE_DIR ${opencl_headers_SOURCE_DIR} CACHE PATH "" FORCE)
set(OpenCL_LIBRARY ${NOVA_OPENCL_STUB_DIR}/libOpenCL.so CACHE FILEPATH "" FORCE)

set(GGML_BACKEND_DL ON CACHE BOOL "" FORCE)
set(GGML_CPU_ALL_VARIANTS ON CACHE BOOL "" FORCE)
set(GGML_NATIVE OFF CACHE BOOL "" FORCE)
set(GGML_OPENMP OFF CACHE BOOL "" FORCE)
set(GGML_LLAMAFILE OFF CACHE BOOL "" FORCE)
set(GGML_OPENCL ON CACHE BOOL "" FORCE)
set(GGML_OPENCL_EMBED_KERNELS ON CACHE BOOL "" FORCE)
set(GGML_OPENCL_USE_ADRENO_KERNELS ON CACHE BOOL "" FORCE)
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
