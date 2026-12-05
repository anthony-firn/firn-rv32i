# firn-rv32i: lint, simulation, compliance tests, formal checks and FPGA builds.
# CI runs these same targets (.github/workflows/ci.yml).

CROSS        ?= riscv64-unknown-elf-
BUILD        ?= build
RISCV_TESTS  ?= ../riscv-tests
RISCV_FORMAL ?= ../riscv-formal

RTL       := rtl/firn_rv32i.v
SW_CFLAGS := -march=rv32i -mabi=ilp32 -O2 -ffreestanding -nostdlib -nostartfiles \
             -Wall -Wextra -Werror -ffunction-sections

.PHONY: lint program reset-test decode-test decode-test-negative riscv-tests riscv-tests-negative formal-gen formal formal-mutants \
        fpga-ice40 fpga-ecp5 clean

lint:
	verilator --lint-only -Wall --top-module firn_rv32i $(RTL)
	verilator --lint-only -Wall -DFIRN_RVFI --top-module firn_rv32i $(RTL)
	verilator --lint-only -Wall --top-module soc_top fpga/soc_top.v $(RTL)

$(BUILD):
	mkdir -p $@

$(BUILD)/tb.vvp: sim/tb.v $(RTL) | $(BUILD)
	iverilog -g2012 -DFIRN_RVFI -o $@ sim/tb.v $(RTL)

$(BUILD)/program.elf: sw/crt0.S sw/main.c sw/link.ld | $(BUILD)
	$(CROSS)gcc $(SW_CFLAGS) -T sw/link.ld -o $@ sw/crt0.S sw/main.c
	$(CROSS)size $@

$(BUILD)/program.hex: $(BUILD)/program.elf
	$(CROSS)objcopy -O binary $< $(BUILD)/program.bin
	python3 scripts/bin2hex.py $(BUILD)/program.bin $@ 1024

# Run the C program and compare its console output with sw/expected.out.
program: $(BUILD)/tb.vvp $(BUILD)/program.hex
	vvp -n $(BUILD)/tb.vvp +hex=$(BUILD)/program.hex +console=$(BUILD)/program.out | tee $(BUILD)/program.log
	diff -u sw/expected.out $(BUILD)/program.out
	grep -q '^HALT cause=11 .* exit=0 ' $(BUILD)/program.log

# Pulse reset for one cycle with a store, then an ADDI, in EX: the testbench
# stops with an ERROR if memory or the register file is written (or memory
# read) during reset. Each run must then restart and halt on ECALL.
reset-test: $(BUILD)/tb.vvp
	for pc in 4 0; do \
	  vvp -n $(BUILD)/tb.vvp +hex=sim/reset_test.hex +reset_at_pc=$$pc +max_cycles=100 | tee $(BUILD)/reset-$$pc.log; \
	  grep -q '^RESET pc=0000000'$$pc' .* dmem_we=0000 dmem_re=0 rf_we=0$$' $(BUILD)/reset-$$pc.log || exit 1; \
	  grep -q '^HALT cause=11 ' $(BUILD)/reset-$$pc.log || exit 1; \
	done

# Every opcode x funct3 x six funct7 values, plus SYSTEM and MISC-MEM words:
# the core must flag exactly the encodings outside RV32I/Zifencei as illegal.
$(BUILD)/decode_tb.vvp: sim/decode_tb.v $(RTL) | $(BUILD)
	iverilog -g2012 -o $@ sim/decode_tb.v $(RTL)

decode-test: $(BUILD)/decode_tb.vvp
	python3 scripts/decode_vectors.py $(BUILD)/decode_vectors.hex
	vvp -n $(BUILD)/decode_tb.vvp +vectors=$(BUILD)/decode_vectors.hex | tee $(BUILD)/decode.log
	n=$$(wc -l < $(BUILD)/decode_vectors.hex); grep -q "^DECODE vectors=$$n .* mismatches=0$$" $(BUILD)/decode.log

# Negative control for the decode test: a decoder that also accepts
# M-extension encodings (accepts_mul in formal/mutants.tsv) must fail it.
decode-test-negative: | $(BUILD)
	scripts/mutate.sh accepts_mul $(BUILD)/accepts_mul.v
	iverilog -g2012 -o $(BUILD)/decode_tb_accepts_mul.vvp sim/decode_tb.v $(BUILD)/accepts_mul.v
	python3 scripts/decode_vectors.py $(BUILD)/decode_vectors.hex
	vvp -n $(BUILD)/decode_tb_accepts_mul.vvp +vectors=$(BUILD)/decode_vectors.hex > $(BUILD)/decode-accepts_mul.log
	grep '^MISMATCH\|^DECODE' $(BUILD)/decode-accepts_mul.log
	grep -q '^DECODE vectors=' $(BUILD)/decode-accepts_mul.log
	! grep -q '^DECODE .* mismatches=0$$' $(BUILD)/decode-accepts_mul.log

riscv-tests:
	scripts/run_riscv_tests.sh $(RISCV_TESTS) $(BUILD)/riscv-tests

# Negative control for the pass rule: on a core that does not refetch the
# held instruction during a load, riscv-tests must fail, lb included.
riscv-tests-negative: | $(BUILD)
	scripts/mutate.sh no_refetch $(BUILD)/no_refetch.v
	! RTL=$(BUILD)/no_refetch.v scripts/run_riscv_tests.sh $(RISCV_TESTS) $(BUILD)/riscv-tests-no-refetch \
	  > $(BUILD)/riscv-tests-no-refetch.log 2>&1
	grep -E '^rv32ui-[a-z_]+ +(PASS|FAIL)' $(BUILD)/riscv-tests-no-refetch.log | cut -c1-150
	tail -n1 $(BUILD)/riscv-tests-no-refetch.log
	grep -qE '^rv32ui-lb +FAIL' $(BUILD)/riscv-tests-no-refetch.log

# Copy the core into a riscv-formal checkout and generate the checks
# (riscv-formal's, plus formal/memcheck.sby).
formal-gen:
	scripts/formal_gen.sh $(RISCV_FORMAL) firn_rv32i $(RTL)

# Run every check (or CHECKS="..."), then fail unless each one reports PASS.
formal: formal-gen
	scripts/formal_run.sh $(RISCV_FORMAL)/cores/firn_rv32i/checks $(CHECKS)

# Negative controls: inject known bugs and require the matching check to fail.
formal-mutants:
	scripts/formal_mutants.sh $(RISCV_FORMAL)

fpga-ice40: $(BUILD)/program.hex
	cd $(BUILD) && yosys -q -l yosys-ice40.log \
	  -p 'read_verilog ../$(RTL) ../fpga/soc_top.v; synth_ice40 -top soc_top -json soc-ice40.json; tee -q -o stat-ice40.json stat -json'
	cd $(BUILD) && yosys -q -p 'read_verilog ../$(RTL); synth_ice40 -top firn_rv32i; tee -q -o stat-core-ice40.json stat -json'
	cd $(BUILD) && nextpnr-ice40 --up5k --package sg48 --json soc-ice40.json --asc soc-ice40.asc \
	  --pcf-allow-unconstrained --freq 12 --seed 1 --report report-ice40.json -l nextpnr-ice40.log
	cd $(BUILD) && icepack soc-ice40.asc soc-ice40.bin
	python3 scripts/fpga_report.py ice40 $(BUILD)

fpga-ecp5: $(BUILD)/program.hex
	cd $(BUILD) && yosys -q -l yosys-ecp5.log \
	  -p 'read_verilog ../$(RTL) ../fpga/soc_top.v; synth_ecp5 -top soc_top -json soc-ecp5.json; tee -q -o stat-ecp5.json stat -json'
	cd $(BUILD) && yosys -q -p 'read_verilog ../$(RTL); synth_ecp5 -top firn_rv32i; tee -q -o stat-core-ecp5.json stat -json'
	cd $(BUILD) && nextpnr-ecp5 --25k --package CABGA256 --json soc-ecp5.json --textcfg soc-ecp5.config \
	  --lpf-allow-unconstrained --freq 25 --seed 1 --report report-ecp5.json -l nextpnr-ecp5.log
	python3 scripts/fpga_report.py ecp5 $(BUILD)

clean:
	rm -rf $(BUILD)
