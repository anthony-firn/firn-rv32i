// Decode test for firn_rv32i (Icarus Verilog, -g2012; make decode-test).
//
// Each vector from scripts/decode_vectors.py is run on a freshly reset core
// whose instruction memory returns that one word for every fetch. The core
// must halt with cause 2 (illegal instruction) at the word's first execution
// exactly when the reference says the word is not RV32I or Zifencei. The
// register file is cleared before each vector so that nothing is X.
// Prints: DECODE vectors=<n> illegal=<n> legal=<n> mismatches=<n>

`timescale 1ns / 1ps
`default_nettype none

module decode_tb;
    localparam integer MAX = 8192;

    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg        rst  = 1'b1;
    reg [31:0] word = 32'd0;
    reg [31:0] imem_rdata;
    always @(posedge clk) imem_rdata <= word;

    wire [31:0] imem_addr;
    wire        dmem_re;
    wire [3:0]  dmem_we;
    wire [31:0] dmem_addr;
    wire [31:0] dmem_wdata;
    wire        halted;
    wire [3:0]  halt_cause;

    firn_rv32i dut (
        .clk        (clk),
        .rst        (rst),
        .imem_addr  (imem_addr),
        .imem_rdata (imem_rdata),
        .dmem_re    (dmem_re),
        .dmem_we    (dmem_we),
        .dmem_addr  (dmem_addr),
        .dmem_wdata (dmem_wdata),
        .dmem_rdata (32'd0),
        .halted     (halted),
        .halt_cause (halt_cause)
    );

    reg [35:0]      vec [0:MAX-1];   // {3'b0, legal, word}
    reg [8*256-1:0] file;
    reg             expect_illegal;
    reg             got_illegal;
    integer         k, r, n, illegal, errors;

    initial begin
        for (k = 0; k < MAX; k = k + 1) vec[k] = {36{1'b1}};
        if (!$value$plusargs("vectors=%s", file)) begin
            $display("ERROR: +vectors=<file> is required");
            $finish;
        end
        $readmemh(file, vec);
        n = 0; illegal = 0; errors = 0;
        for (k = 0; k < MAX && vec[k] !== {36{1'b1}}; k = k + 1) begin
            word           = vec[k][31:0];
            expect_illegal = !vec[k][32];
            rst            = 1'b1;
            for (r = 0; r < 32; r = r + 1) dut.regs[r] = 32'd0;
            repeat (2) @(posedge clk);
            #1 rst = 1'b0;
            // 1st edge: the word enters EX; 2nd: a trap has halted the core
            repeat (3) @(posedge clk);
            #1 got_illegal = halted && halt_cause == 4'd2;
            n = n + 1;
            if (expect_illegal) illegal = illegal + 1;
            if (got_illegal !== expect_illegal) begin
                errors = errors + 1;
                $display("MISMATCH insn=%08x expected %0s, core %0s (halted=%b cause=%0d)",
                         word, expect_illegal ? "illegal" : "legal",
                         got_illegal ? "halted with cause 2" : "did not halt with cause 2",
                         halted, halt_cause);
            end
        end
        $display("DECODE vectors=%0d illegal=%0d legal=%0d mismatches=%0d",
                 n, illegal, n - illegal, errors);
        $finish;
    end
endmodule

`default_nettype wire
