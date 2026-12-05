// Memory-interface and reset checks for firn_rv32i (formal/memcheck.sby).
//
// The riscv-formal wrapper (wrapper.sv) feeds a random instruction word and
// random load data in every cycle, so those checks never depend on imem_addr,
// dmem_re or the memory timing. Here both memories behave like the
// synchronous block RAMs in sim/tb.v and fpga/soc_top.v: the word at the
// address presented in one cycle arrives in the next. riscv-formal's
// rvfi_imem_check and rvfi_dmem_check then compare what RVFI reports with
// that memory. The harness follows riscv-formal's cores/nerv/imemcheck.sv and
// cores/VexRiscv/dmemcheck.sv.
//
//   imem   every retired instruction is the word instruction memory holds at
//          its PC (catches a wrong fetch address or a missed refetch)
//   dmem   every load returns what the last store to that address wrote,
//          read from memory at the time the core asked for it with dmem_re
//   reset  while reset is high the core neither writes nor reads data memory
//          and does not write the register file
//   trap   an instruction that traps neither writes nor reads data memory
//          (riscv-formal's insn checks only compare the trap itself)
//
// Reset is high in cycle 0 and random after that, so all four checks also
// see reset arrive in the middle of a program.

module testbench (
	input clock
);
	reg init = 1;
	always @(posedge clock) init <= 0;
	(* keep *) `rvformal_rand_reg reset_in;
	wire reset = init || reset_in;

	(* keep *) `rvformal_rand_reg [31:0] imem_rdata;
	(* keep *) `rvformal_rand_reg [31:0] dmem_rdata;

	(* keep *) wire [31:0] imem_addr;
	(* keep *) wire        dmem_re;
	(* keep *) wire [3:0]  dmem_we;
	(* keep *) wire [31:0] dmem_addr;
	(* keep *) wire [31:0] dmem_wdata;
	(* keep *) wire        halted;
	(* keep *) wire [3:0]  halt_cause;

	`RVFI_WIRES

	firn_rv32i uut (
		.clk        (clock     ),
		.rst        (reset     ),
		.imem_addr  (imem_addr ),
		.imem_rdata (imem_rdata),
		.dmem_re    (dmem_re   ),
		.dmem_we    (dmem_we   ),
		.dmem_addr  (dmem_addr ),
		.dmem_wdata (dmem_wdata),
		.dmem_rdata (dmem_rdata),
		.halted     (halted    ),
		.halt_cause (halt_cause),
		`RVFI_CONN32
	);

`ifdef FIRN_CHECK_IMEM
	// Instruction memory: imem_rdata is the aligned word at last cycle's
	// imem_addr (the testbench and SoC ignore imem_addr[1:0]). Memory is
	// only pinned down at the one address the checker picks, which is enough:
	// that address is arbitrary.
	wire [31:0] check_imem_addr;
	wire [15:0] check_imem_data;

	rvfi_imem_check imem_checker (
		.clock     (clock          ),
		.reset     (reset          ),
		.enable    (1'b1           ),
		.imem_addr (check_imem_addr),
		.imem_data (check_imem_data),
		`RVFI_CONN
	);

	reg [31:0] fetch_addr;
	reg        fetch_valid = 0;
	always @(posedge clock) begin
		fetch_addr  <= {imem_addr[31:2], 2'b00};
		fetch_valid <= 1;
	end

	always @* begin
		if (fetch_valid) begin
			if (fetch_addr == check_imem_addr)
				assume (imem_rdata[15:0] == check_imem_data);
			if (fetch_addr + 32'd2 == check_imem_addr)
				assume (imem_rdata[31:16] == check_imem_data);
		end
	end
`endif

`ifdef FIRN_CHECK_DMEM
	// Data memory: one word, at the address the checker picks, with an
	// arbitrary initial value. Stores to it update it at the clock edge; a
	// read of it with dmem_re returns it in the next cycle. Load data in any
	// other cycle stays random, so a core that latches dmem_rdata at the
	// wrong time, or reads without dmem_re, fails.
	wire [31:0] check_dmem_addr;

	rvfi_dmem_check dmem_checker (
		.clock     (clock          ),
		.reset     (reset          ),
		.enable    (1'b1           ),
		.dmem_addr (check_dmem_addr),
		`RVFI_CONN
	);

	wire       dmem_hit = dmem_addr == {check_dmem_addr[31:2], 2'b00};
	reg [31:0] mem_word;
	reg        read_pending = 0;
	integer    i;

	always @(posedge clock) begin
		read_pending <= dmem_re && dmem_hit;
		for (i = 0; i < 4; i = i + 1)
			if (dmem_hit && dmem_we[i])
				mem_word[8*i +: 8] <= dmem_wdata[8*i +: 8];
	end

	always @* begin
		if (read_pending)
			assume (dmem_rdata == mem_word);
	end
`endif

`ifdef FIRN_CHECK_RESET
	// The register-file write enable is internal to the core. A wire with the
	// hierconn attribute and the hierarchical name uut.wb_we is connected to
	// it when the design is flattened (prep -flatten).
	(* hierconn *) wire \uut.wb_we ;

	always @* begin
		if (reset) begin
			assert (dmem_we == 4'b0000);
			assert (!dmem_re);
			assert (!\uut.wb_we );
		end
	end
`endif

`ifdef FIRN_CHECK_TRAP
	// RVFI reports an instruction in the cycle after its EX cycle, so for a
	// trapping one the data port must have been idle in the previous cycle.
	reg dmem_active_q = 0;
	always @(posedge clock) dmem_active_q <= dmem_we != 4'b0000 || dmem_re;

	always @* begin
		if (!reset && rvfi_valid && rvfi_trap)
			assert (!dmem_active_q);
	end
`endif
endmodule
