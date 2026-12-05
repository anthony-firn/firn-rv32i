// Simulation testbench for firn_rv32i (Icarus Verilog, -g2012 -DFIRN_RVFI).
//
// 64 KiB of unified memory at 0x0000_0000, loaded from +hex=<file> (one
// little-endian 32-bit word per line). Memory-mapped I/O at 0x1000_0000:
//   0x1000_0000  write: console character (low byte)
//   0x1000_0004  write: exit code
// Plusargs:
//   +hex=<file>        program image (required)
//   +tohost=<hex>      address of the riscv-tests `tohost` word to watch
//   +console=<file>    write console output to a file instead of stdout
//   +max_cycles=<n>    timeout (default 1000000)
//   +trace             print every retired instruction (from RVFI)
// The run ends when the core halts (ECALL, EBREAK or an exception) and prints
//   HALT cause=<mcause> pc=<pc> tohost=<value> tohost_written=<0|1> exit=<code> cycles=<n> instret=<n>

`timescale 1ns / 1ps
`default_nettype none

module tb;
    localparam integer MEM_WORDS = 16384;

    reg clk = 1'b0;
    reg rst = 1'b1;
    always #5 clk = ~clk;

    reg [31:0] mem [0:MEM_WORDS-1];

    wire [31:0] imem_addr;
    reg  [31:0] imem_rdata;
    wire        dmem_re;
    wire [3:0]  dmem_we;
    wire [31:0] dmem_addr;
    wire [31:0] dmem_wdata;
    reg  [31:0] dmem_rdata;
    wire        halted;
    wire [3:0]  halt_cause;

    wire        rvfi_valid;
    wire [63:0] rvfi_order;
    wire [31:0] rvfi_insn;
    wire        rvfi_trap;
    wire        rvfi_halt;
    wire        rvfi_intr;
    wire [1:0]  rvfi_mode;
    wire [1:0]  rvfi_ixl;
    wire [4:0]  rvfi_rs1_addr;
    wire [4:0]  rvfi_rs2_addr;
    wire [31:0] rvfi_rs1_rdata;
    wire [31:0] rvfi_rs2_rdata;
    wire [4:0]  rvfi_rd_addr;
    wire [31:0] rvfi_rd_wdata;
    wire [31:0] rvfi_pc_rdata;
    wire [31:0] rvfi_pc_wdata;
    wire [31:0] rvfi_mem_addr;
    wire [3:0]  rvfi_mem_rmask;
    wire [3:0]  rvfi_mem_wmask;
    wire [31:0] rvfi_mem_rdata;
    wire [31:0] rvfi_mem_wdata;

    firn_rv32i dut (
        .clk            (clk),
        .rst            (rst),
        .imem_addr      (imem_addr),
        .imem_rdata     (imem_rdata),
        .dmem_re        (dmem_re),
        .dmem_we        (dmem_we),
        .dmem_addr      (dmem_addr),
        .dmem_wdata     (dmem_wdata),
        .dmem_rdata     (dmem_rdata),
        .halted         (halted),
        .halt_cause     (halt_cause),
        .rvfi_valid     (rvfi_valid),
        .rvfi_order     (rvfi_order),
        .rvfi_insn      (rvfi_insn),
        .rvfi_trap      (rvfi_trap),
        .rvfi_halt      (rvfi_halt),
        .rvfi_intr      (rvfi_intr),
        .rvfi_mode      (rvfi_mode),
        .rvfi_ixl       (rvfi_ixl),
        .rvfi_rs1_addr  (rvfi_rs1_addr),
        .rvfi_rs2_addr  (rvfi_rs2_addr),
        .rvfi_rs1_rdata (rvfi_rs1_rdata),
        .rvfi_rs2_rdata (rvfi_rs2_rdata),
        .rvfi_rd_addr   (rvfi_rd_addr),
        .rvfi_rd_wdata  (rvfi_rd_wdata),
        .rvfi_pc_rdata  (rvfi_pc_rdata),
        .rvfi_pc_wdata  (rvfi_pc_wdata),
        .rvfi_mem_addr  (rvfi_mem_addr),
        .rvfi_mem_rmask (rvfi_mem_rmask),
        .rvfi_mem_wmask (rvfi_mem_wmask),
        .rvfi_mem_rdata (rvfi_mem_rdata),
        .rvfi_mem_wdata (rvfi_mem_wdata)
    );

    // ------------------------------------------------------------------
    // Memory and I/O
    // ------------------------------------------------------------------
    reg [8*256-1:0] hexfile;
    reg [8*256-1:0] consfile;
    reg [31:0]      tohost_addr;
    reg             have_tohost;
    reg [31:0]      tohost_val;
    reg             tohost_written;
    reg [31:0]      exit_code;
    integer         console_fd;
    integer         max_cycles;
    integer         cycles;
    integer         instret;
    reg             trace;
    reg [31:0]      last_pc;
    integer         i;

    wire        io_sel = dmem_addr[31:28] == 4'h1;
    wire [13:0] d_idx  = dmem_addr[15:2];

    always @(posedge clk) begin
        imem_rdata <= mem[imem_addr[15:2]];
        dmem_rdata <= io_sel ? 32'd0 : mem[d_idx];
        if (!io_sel) begin
            if (dmem_we[0]) mem[d_idx][7:0]   <= dmem_wdata[7:0];
            if (dmem_we[1]) mem[d_idx][15:8]  <= dmem_wdata[15:8];
            if (dmem_we[2]) mem[d_idx][23:16] <= dmem_wdata[23:16];
            if (dmem_we[3]) mem[d_idx][31:24] <= dmem_wdata[31:24];
        end else if (dmem_we != 4'b0000) begin
            if (dmem_addr[7:0] == 8'h00) $fwrite(console_fd, "%c", dmem_wdata[7:0]);
            if (dmem_addr[7:0] == 8'h04) exit_code <= dmem_wdata;
        end
        if (have_tohost && dmem_we != 4'b0000 && dmem_addr == tohost_addr) begin
            tohost_val     <= dmem_wdata;
            tohost_written <= 1'b1;
        end
    end

    // ------------------------------------------------------------------
    // Run control
    // ------------------------------------------------------------------
    initial begin
        for (i = 0; i < MEM_WORDS; i = i + 1) mem[i] = 32'd0;
        if (!$value$plusargs("hex=%s", hexfile)) begin
            $display("ERROR: +hex=<file> is required");
            $finish;
        end
        $readmemh(hexfile, mem);
        have_tohost    = $value$plusargs("tohost=%h", tohost_addr);
        tohost_val     = 32'd0;
        tohost_written = 1'b0;
        exit_code      = 32'hffff_ffff;
        if (!$value$plusargs("max_cycles=%d", max_cycles)) max_cycles = 1000000;
        trace = $test$plusargs("trace");
        if ($value$plusargs("console=%s", consfile)) console_fd = $fopen(consfile, "w");
        else console_fd = 32'h8000_0001;  // stdout
        cycles  = 0;
        instret = 0;
        last_pc = 32'd0;
        repeat (2) @(posedge clk);
        rst <= 1'b0;
    end

    always @(posedge clk) begin
        if (!rst) begin
            cycles = cycles + 1;
            if (rvfi_valid) begin
                instret = instret + 1;
                last_pc = rvfi_pc_rdata;
                if (trace)
                    $display("TRACE %0d pc=%08x insn=%08x rd=x%0d wdata=%08x mem=%08x rmask=%b wmask=%b trap=%0d",
                             rvfi_order, rvfi_pc_rdata, rvfi_insn, rvfi_rd_addr, rvfi_rd_wdata,
                             rvfi_mem_addr, rvfi_mem_rmask, rvfi_mem_wmask, rvfi_trap);
            end
            if (halted) begin
                $display("HALT cause=%0d pc=%08x tohost=%08x tohost_written=%0d exit=%0d cycles=%0d instret=%0d",
                         halt_cause, last_pc, tohost_val, tohost_written, exit_code, cycles, instret);
                if (console_fd != 32'h8000_0001) $fclose(console_fd);
                $finish;
            end
            if (cycles >= max_cycles) begin
                $display("TIMEOUT pc=%08x cycles=%0d instret=%0d", last_pc, cycles, instret);
                $finish;
            end
        end
    end
endmodule

`default_nettype wire
