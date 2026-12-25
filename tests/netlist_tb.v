// Same stimulus as bench/tb.vhd, for a netlist written back as Verilog.
module netlist_tb;
    parameter CLOCKS = 20000;
    reg clk = 0;
    reg rst = 1;
    reg [31:0] stim = 1, s = 1;
    wire [31:0] q;
    integer i, f;
    dut dut (.clk(clk), .rst(rst), .stim(stim), .q(q));
    initial begin
        f = $fopen("netlist.trace", "w");
        for (i = 0; i < CLOCKS; i = i + 1) begin
            rst = i < 4;
            stim = s;
            #10;
            if (i >= 4) $fdisplay(f, "%08X", q);
            clk = 1;
            #10;
            clk = 0;
            s = s ^ (s << 13);
            s = s ^ (s >> 17);
            s = s ^ (s << 5);
        end
        $fclose(f);
    end
endmodule
