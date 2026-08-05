#include <iostream>
#include <systemc.h>
#include <verilated_vcd_sc.h>
#include "Vsoc_top.h"

SC_MODULE(SoCWrapper) {
    sc_in<bool> clk_in;
    sc_in<bool> rst_n_in;
    sc_out<uint32_t> cpu_pc_out;
    sc_out<bool> noc_store_accepted_out;

    Vsoc_top* dut;

    SC_CTOR(SoCWrapper) {
        dut = new Vsoc_top("dut");
        dut->clk(clk_in);
        dut->rst_n(rst_n_in);
        dut->cpu_pc_o(cpu_pc_out);
        dut->noc_store_accepted_o(noc_store_accepted_out);
    }

    ~SoCWrapper() { delete dut; }
};

int sc_main(int, char**) {
    sc_clock clk("clk", 10, SC_NS);
    sc_signal<bool> rst_n;
    sc_signal<uint32_t> cpu_pc;
    sc_signal<bool> noc_store_accepted;
    SoCWrapper soc("soc");

    soc.clk_in(clk);
    soc.rst_n_in(rst_n);
    soc.cpu_pc_out(cpu_pc);
    soc.noc_store_accepted_out(noc_store_accepted);

    rst_n = false;
    sc_start(25, SC_NS);
    rst_n = true;
    sc_start(200, SC_NS);

    std::cout << "CPU PC: 0x" << std::hex << cpu_pc.read()
              << ", NoC store accepted: " << std::dec
              << noc_store_accepted.read() << std::endl;
    return 0;
}
