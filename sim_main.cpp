#include <iostream>
#include <systemc.h>            // 引入 SystemC 核心头文件
#include "Vcpu_top.h"            // Verilator 自动生成的 SystemC 模块头文件
#include "Vcpu_top___024root.h"  // 用于穿透访问内部 ram、pc 等寄存器

int sc_main(int argc, char* argv[]) {
    // 1. 初始化 Verilator 命令行参数
    Verilated::commandArgs(argc, argv);

    // 2. 声明 SystemC 信号线，用于连接 CPU 模块端口
    sc_signal<bool> clk;
    sc_signal<bool> rst_n;
    sc_signal<uint32_t> o_led; 

    // 3. 实例化 SystemC 版本的 CPU 顶层模块（传入模块名称解决构造函数报错）
    Vcpu_top top("cpu_top_inst");

    // 4. 进行 SystemC 信号与模块端口的绑定 (Port Binding)
    top.clk(clk);
    top.rst_n(rst_n);
    top.o_led(o_led);

    // 5. 预载入 RISC-V 机器码程序到内部 RAM 中
    top.rootp->cpu_top__DOT__ram[0] = 0x00000093; // addi x1, x0, 0
    top.rootp->cpu_top__DOT__ram[1] = 0x00100113; // addi x2, x0, 1
    top.rootp->cpu_top__DOT__ram[2] = 0x00200193; // addi x3, x0, 2
    top.rootp->cpu_top__DOT__ram[3] = 0x002080b3; // add x1, x1, x2 -> x1=1
    top.rootp->cpu_top__DOT__ram[4] = 0x003080b3; // add x1, x1, x3 -> x1=1+2=3
    top.rootp->cpu_top__DOT__ram[5] = 0x00102023; // sw x1 -> 触发向外设 LED 写入数据
    top.rootp->cpu_top__DOT__ram[6] = 0x0000006f; // jal x0, 0 -> 死循环稳定住电路

    std::cout << "=========================================\n";
    std::cout << "  开始基于 SystemC + Verilator 的仿真    \n";
    std::cout << "=========================================\n";

    // 6. 用 SystemC 的标准时序循环来驱动复位和时钟
    clk.write(false);
    rst_n.write(false);   // 激活低电平复位
    sc_start(20, SC_NS);  // 给充足的时间让复位信号在内部组合逻辑中传递

    rst_n.write(true);    // 释放复位，CPU 准备从 PC=0 开始取指
    sc_start(10, SC_NS);  // 对齐初始时钟边缘

    std::cout << "\n--- 开始时序推进（内部状态观测） ---\n";
    for (int i = 0; i < 40; i++) { 
        
        // Step 1: 制造时钟上升沿 (Posedge)
        clk.write(true);  
        sc_start(10, SC_NS); // 推进 10ns，自动激活内部的 always @(posedge clk)

        // Step 2: 穿透观测 CPU RTL 内部的关键硬件信号
        uint32_t current_pc  = top.rootp->cpu_top__DOT__pc;
        uint32_t current_ins = top.rootp->cpu_top__DOT__instr;
        
        // 【已修复】端口信号直接使用外部的 o_led.read() 读取，避开私有域和未定义成员问题
        uint32_t current_led = o_led.read();

        std::cout << "[周期 " << i << "] "
                  << "PC = 0x" << std::hex << current_pc 
                  << " | Instr = 0x" << current_ins
                  << " | LED = " << std::dec << current_led << std::endl;

        // Step 3: 制造时钟下降沿 (Negedge)
        clk.write(false); 
        sc_start(10, SC_NS); 
    }

    std::cout << "=========================================\n";
    std::cout << "[仿真结束] 最终 LED 寄存器数值: " << std::dec << o_led.read() << std::endl;
    std::cout << "=========================================\n";

    return 0;
}
