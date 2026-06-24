cmake_minimum_required(VERSION 3.10)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED True)

project(cpu_riscv)

include_directories("./include/systemc/")
include_directories("./RTL/cpu_riscv_obj_dir/")
include_directories("./include/verilator")

link_directories("./libs/systemc/")
link_directories("./RTL/cpu_riscv_obj_dir/")

add_executable(${PROJECT_NAME} 
    #${CMAKE_SOURCE_DIR}/sc_main.cpp
    ${CMAKE_SOURCE_DIR}/sim_main.cpp
)

target_link_libraries(${PROJECT_NAME}
    # 1. 硬件顶层模块
    debug libVcpu_top.a          optimized libVcpu_top.a
    
    # 2. Verilator 基础仿真核心
    debug libverilated.a         optimized libverilated.a
    
    # 3. SystemC 核心框架
    debug libsystemc_debug.a     optimized libsystemc.a
    
    # 4. Linux 线程依赖（SystemC 内部的 sc_thread 强依赖 pthread，必须加上）
    pthread
)