// riscv-formal wrapper for firn_rv32i.
//
// Both memories are unconstrained: the solver may return any instruction
// word and any load data in any cycle. The checks then compare what the core
// reports on RVFI with the riscv-formal ISA model.

module rvfi_wrapper (
	input  clock,
	input  reset,
	`RVFI_OUTPUTS
);
	(* keep *) `rvformal_rand_reg [31:0] imem_rdata;
	(* keep *) `rvformal_rand_reg [31:0] dmem_rdata;

	(* keep *) wire [31:0] imem_addr;
	(* keep *) wire        dmem_re;
	(* keep *) wire [3:0]  dmem_we;
	(* keep *) wire [31:0] dmem_addr;
	(* keep *) wire [31:0] dmem_wdata;
	(* keep *) wire        halted;
	(* keep *) wire [3:0]  halt_cause;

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
endmodule
