// The only C++ in the benchmark.  Verilator turns a design into a C++ class,
// which Zig cannot call, so these two functions make it callable from sim.zig.
// Verilator can also write C functions itself (--lib-create), but their
// parameters change from design to design, so sim.zig could not call them all.
#include "Vdut.h"

extern "C" Vdut* dut_new() {
    return new Vdut;
}

extern "C" uint32_t dut_clock(Vdut* dut, uint8_t rst, uint32_t stim) {
    dut->rst = rst;
    dut->stim = stim;
    dut->clk = 0;
    dut->eval();
    const uint32_t q = dut->q;
    dut->clk = 1;
    dut->eval();
    return q;
}
