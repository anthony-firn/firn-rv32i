// Minimal FPGA SoC for synthesis and timing: firn_rv32i, 4 KiB of RAM in
// block RAM (loaded with FIRMWARE at configuration), and an 8-bit output
// register at 0x1000_0000. Built for iCE40 UP5K and ECP5 in CI; no board has
// been tested.
//
// The core has separate instruction and data ports, so the RAM is kept as two
// identical copies that both take every store: one read port each, which is
// what iCE40 and ECP5 block RAMs provide. Code and data share one address
// space, as in simulation.

`default_nettype none

module soc_top #(
    parameter FIRMWARE = "program.hex"
) (
    input  wire       clk,
    output reg  [7:0] led,
    output wire       halted
);
    // Power-on reset: hold the core in reset for 15 cycles after configuration.
    reg [3:0] rst_cnt;
    initial rst_cnt = 4'd0;
    wire rst = rst_cnt != 4'hf;
    always @(posedge clk) begin
        if (rst) rst_cnt <= rst_cnt + 4'd1;
    end

    wire [31:0] imem_addr;
    wire        dmem_re;
    wire [3:0]  dmem_we;
    wire [31:0] dmem_addr;
    wire [31:0] dmem_wdata;
    wire [3:0]  halt_cause;
    reg  [31:0] imem_rdata;
    reg  [31:0] dmem_rdata;

    firn_rv32i cpu (
        .clk        (clk),
        .rst        (rst),
        .imem_addr  (imem_addr),
        .imem_rdata (imem_rdata),
        .dmem_re    (dmem_re),
        .dmem_we    (dmem_we),
        .dmem_addr  (dmem_addr),
        .dmem_wdata (dmem_wdata),
        .dmem_rdata (dmem_rdata),
        .halted     (halted),
        .halt_cause (halt_cause)
    );

    localparam integer WORDS = 1024;

    wire       io_sel = dmem_addr[28];
    wire [3:0] ram_we = io_sel ? 4'b0000 : dmem_we;
    wire [9:0] i_idx  = imem_addr[11:2];
    wire [9:0] d_idx  = dmem_addr[11:2];

    reg [31:0] iram [0:WORDS-1];
    reg [31:0] dram [0:WORDS-1];
    initial $readmemh(FIRMWARE, iram);
    initial $readmemh(FIRMWARE, dram);

    always @(posedge clk) begin
        if (ram_we[0]) iram[d_idx][7:0]   <= dmem_wdata[7:0];
        if (ram_we[1]) iram[d_idx][15:8]  <= dmem_wdata[15:8];
        if (ram_we[2]) iram[d_idx][23:16] <= dmem_wdata[23:16];
        if (ram_we[3]) iram[d_idx][31:24] <= dmem_wdata[31:24];
        imem_rdata <= iram[i_idx];
    end

    always @(posedge clk) begin
        if (ram_we[0]) dram[d_idx][7:0]   <= dmem_wdata[7:0];
        if (ram_we[1]) dram[d_idx][15:8]  <= dmem_wdata[15:8];
        if (ram_we[2]) dram[d_idx][23:16] <= dmem_wdata[23:16];
        if (ram_we[3]) dram[d_idx][31:24] <= dmem_wdata[31:24];
        if (dmem_re) dmem_rdata <= dram[d_idx];   // read enable of the block RAM
    end

    // Output register: the low byte of any word store to the I/O region
    // (address bit 28 set, e.g. the console port 0x1000_0000).
    initial led = 8'd0;
    always @(posedge clk) begin
        if (io_sel && dmem_we[0]) led <= dmem_wdata[7:0];
    end

    // Address bits above the 4 KiB RAM are not decoded.
    wire unused_ok = &{1'b0, imem_addr[31:12], imem_addr[1:0], dmem_addr[31:29],
                       dmem_addr[27:12], dmem_addr[1:0], halt_cause, 1'b0};
endmodule

`default_nettype wire
