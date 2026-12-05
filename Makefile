# firn-rv32i: lint, simulation, compliance tests, formal checks and FPGA builds.
# CI runs these same targets (.github/workflows/ci.yml).

CROSS        ?= riscv64-unknown-elf-
BUILD        ?= build
RISCV_TESTS  ?= ../riscv-tests
RISCV_FORMAL ?= ../riscv-formal

RTL       := rtl/firn_rv32i.v
SW_CFLAGS := -march=rv32i -mabi=ilp32 -O2 -ffreestanding -nostdlib -nostartfiles \
             -Wall -Wextra -Werror -ffunction-sections

.PHONY: lint program riscv-tests formal-gen formal formal-mutants fpga-ice40 fpga-ecp5 clean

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

riscv-tests:
	scripts/run_riscv_tests.sh $(RISCV_TESTS) $(BUILD)/riscv-tests

# Copy the core into a riscv-formal checkout and generate the checks.
formal-gen:
	rm -rf $(RISCV_FORMAL)/cores/firn_rv32i
	mkdir -p $(RISCV_FORMAL)/cores/firn_rv32i
	cp $(RTL) formal/wrapper.sv formal/checks.cfg $(RISCV_FORMAL)/cores/firn_rv32i/
	cd $(RISCV_FORMAL)/cores/firn_rv32i && python3 ../../checks/genchecks.py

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
