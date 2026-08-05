cmake_minimum_required(VERSION 3.10)

project(soc_top_systemc)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED True)

find_program(VERILATOR_EXECUTABLE verilator REQUIRED)
execute_process(
    COMMAND ${VERILATOR_EXECUTABLE} -getenv VERILATOR_ROOT
    OUTPUT_VARIABLE VERILATOR_ROOT_DIR
    OUTPUT_STRIP_TRAILING_WHITESPACE
)
if(NOT EXISTS "${VERILATOR_ROOT_DIR}/include/verilated.h")
    message(FATAL_ERROR "Cannot locate Verilator headers via ${VERILATOR_EXECUTABLE}")
endif()

# Select the matching Verilator model directory after running:
#   RTL/verilator_compile.sh flat
# or
#   RTL/verilator_compile.sh hierarchical
set(VERILATOR_MODE "flat" CACHE STRING "flat or hierarchical")
set_property(CACHE VERILATOR_MODE PROPERTY STRINGS flat hierarchical)
if(VERILATOR_MODE STREQUAL "flat")
    set(VERILATED_MODEL_DIR "${CMAKE_SOURCE_DIR}/RTL/soc_top_flat_obj_dir")
elseif(VERILATOR_MODE STREQUAL "hierarchical")
    set(VERILATED_MODEL_DIR "${CMAKE_SOURCE_DIR}/RTL/soc_top_hierarchical_obj_dir")
else()
    message(FATAL_ERROR "VERILATOR_MODE must be flat or hierarchical")
endif()

if(NOT EXISTS "${VERILATED_MODEL_DIR}/libVsoc_top.a")
    message(FATAL_ERROR
        "Missing ${VERILATED_MODEL_DIR}/libVsoc_top.a. Run RTL/verilator_compile.sh ${VERILATOR_MODE} first.")
endif()

add_executable(${PROJECT_NAME} ${CMAKE_SOURCE_DIR}/sc_main.cpp)
target_include_directories(${PROJECT_NAME} PRIVATE
    ${CMAKE_SOURCE_DIR}/include/systemc
    ${VERILATOR_ROOT_DIR}/include
    ${VERILATOR_ROOT_DIR}/include/vltstd
    ${VERILATED_MODEL_DIR}
)
target_link_directories(${PROJECT_NAME} PRIVATE
    ${CMAKE_SOURCE_DIR}/libs/systemc
    ${VERILATED_MODEL_DIR}
)
target_link_libraries(${PROJECT_NAME} PRIVATE
    $<$<CONFIG:Debug>:libsystemc_debug.a>
    $<$<NOT:$<CONFIG:Debug>>:libsystemc.a>
    libVsoc_top.a
    libverilated.a
)
