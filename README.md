# firn-rv32i

A small RISC-V **RV32I** core in Verilog (machine mode only), verified the way
open-source cores usually are, all in GitHub Actions:

- **riscv-formal** (YosysHQ) with SymbiYosys: every RV32I instruction check
  plus the register, PC, causality, uniqueness and liveness checks;
- the official **riscv-tests** `rv32ui` suite in Icarus Verilog;
- a **C program** (Fibonacci and CRC-32) built with RISC-V GCC and run in
  simulation, with its console output checked;
- **FPGA synthesis and place-and-route** for iCE40 UP5K and ECP5 with yosys and
  nextpnr;
- **Verilator lint** (`--lint-only -Wall`), clean.

Built with AI coding agents; I set the requirements and reviewed the results.

## Results

@RESULTS@

## Design

The core is one file, [`rtl/firn_rv32i.v`](rtl/firn_rv32i.v), about 350
lines including the RVFI port.

```
                                firn_rv32i
           +---------------------------------------------------------------+
           |                                                               |
imem_rdata-+->[decode]-->[register file]-->[ALU, compare,]-->[write-back]  |
(BRAM out) |     |        31 x 32 bit       [load/store  ]       ^         |
           |     |        2 read, 1 write   [address     ]       |         |
           |     v                               |   |           |         |
           |  [trap detect] --> HALT             |   |   [LOAD: align,  ]  |
           |  illegal, misaligned,               |   |   [sign/zero ext.]  |
           |  ECALL, EBREAK                      |   |           ^         |
           |                                     v   |           |         |
imem_addr <+------------------------------[next PC]  +-----------|---------+-> dmem_addr, we, wdata
           |   pc+4, branch/JAL target, JALR target              |         |
           +-----------------------------------------------------|---------+
                                                                 +---------<- dmem_rdata

imem: synchronous read, address in cycle n, instruction in cycle n+1
dmem: synchronous read, byte-enable write at the clock edge
```

### Pipeline and hazards

- **Two stages, fetch and execute.** Instruction memory is synchronous (block
  RAM). The core drives `imem_addr` with the address of the *next*
  instruction, and the memory's output register holds it during the next
  cycle. That register is the fetch/execute boundary; there is no fetch
  buffer.
- **Execute does everything else in one cycle**: decode, register read, ALU,
  branch resolution, store, and register write-back at the clock edge.
- **No control hazards.** Branches and jumps resolve in execute and feed the
  next fetch address directly, so the fetched instruction is always the right
  one and there is no branch penalty. The cost is a long combinational path
  (block RAM output, decode, register read, adder and compare, next-PC mux,
  block RAM address), which sets fmax.
- **No data hazards.** Results are written at the end of execute, before the
  next instruction reads registers. Loads take a second cycle (state LOAD)
  because the data memory is synchronous: the load data is aligned,
  extended and written back in that cycle while the next instruction is
  fetched. Nothing else executes during LOAD, so no forwarding or interlock
  is needed.
- **CPI** is 1, except loads, which take 2.
- **FENCE and FENCE.I are no-ops.** There is no cache, store buffer or
  prefetch: a store is written at the edge that ends its execute cycle, before
  any instruction after a FENCE.I is fetched.

### Exceptions and what isn't supported

There is no Zicsr (no CSRs) and no trap vector. Any exception stops the core:
it raises `halted` and holds an mcause-style code on `halt_cause`. RVFI marks
the instruction with `rvfi_trap = 1` and `rvfi_halt = 1`.

| cause | event |
|---|---|
| 0 | taken branch or jump to a target that is not 4-byte aligned |
| 2 | illegal instruction: anything outside RV32I and FENCE.I, including all CSR instructions, MRET and WFI |
| 3 | EBREAK |
| 4 | misaligned load (LH/LHU not 2-byte aligned, LW not 4-byte aligned) |
| 6 | misaligned store |
| 11 | ECALL (simulation uses this to end a program) |

Not implemented: CSRs and counters (Zicsr, Zicntr), interrupts, user mode,
misaligned access in hardware, a stall/ready memory interface.

## Verification

### riscv-formal

[`formal/checks.cfg`](formal/checks.cfg) and
[`formal/wrapper.sv`](formal/wrapper.sv) are copied into a checkout of
YosysHQ/riscv-formal at a pinned commit; `genchecks.py` generates one
SymbiYosys task per check. The wrapper leaves both memories unconstrained, so
the solver may feed any instruction word and any load data in any cycle.
`RISCV_FORMAL_ALIGNED_MEM` is set, so the ISA model requires misaligned loads
and stores to trap.

All checks are bounded model checks (BMC) with boolector. Depths are in
cycles from reset:

@FORMAL_TABLE@

Not run, and why:

- `csrw`, `csr_ill`, `csrc_*`: the core has no CSRs.
- `bus_imem`, `bus_dmem` and their `_fault` and `_io_*` variants: they need
  the RVFI bus extension wired into the wrapper; not done in v0.
- `fault`: the memory interface has no error response to model.

@MUTANTS@

### riscv-tests

The test bodies and `test_macros.h` come unchanged from
riscv-software-src/riscv-tests at a pinned commit, and the test list is read
from `isa/rv32ui/Makefrag`. The upstream "p" environment sets up the trap
vector, PMP and `mstatus` with CSR instructions and reports results from a
trap handler, which this core cannot run.
[`tests/riscv-tests/env/riscv_test.h`](tests/riscv-tests/env/riscv_test.h)
is a CSR-free version of it with the same register setup and the same
**tohost convention**: a test writes `1` to `tohost` on success or
`(test number << 1) | 1` on failure, then executes ECALL, which halts the
core. A test passes only if the core halts on ECALL with `tohost == 1`.

`ma_data` tests hardware support for misaligned loads and stores. The ISA
allows those accesses to trap instead, and this core does, so CI requires
`ma_data` to stop at its first access with cause 4 (misaligned load) and no
`tohost` write.

### C program

[`sw/main.c`](sw/main.c) prints Fibonacci numbers and the CRC-32 of
`"123456789"` through a console port at `0x1000_0000`. It is built with
`riscv64-unknown-elf-gcc -march=rv32i -mabi=ilp32 -O2` from Ubuntu 24.04. CI
compares the output with [`sw/expected.out`](sw/expected.out) and checks that
the program halts on ECALL with exit code 0.

### FPGA

[`fpga/soc_top.v`](fpga/soc_top.v) wraps the core with 4 KiB of block RAM
(loaded with the C program) and an 8-bit output register. This is synthesis
and place-and-route only: the I/O pins are unconstrained and no board has
been tested. On iCE40, which has no LUT RAM, the register file is built from
flip-flops and multiplexers and is most of the logic; ECP5 maps it to LUT
RAM.

## Running it

Tools: a YosysHQ [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build)
release (yosys, sby, boolector, nextpnr, icestorm, Icarus Verilog, Verilator)
and `riscv64-unknown-elf-gcc`. CI uses the 2026-12-04 suite, checked against
its sha256 (see [`.github/actions/oss-cad-suite`](.github/actions/oss-cad-suite/action.yml)),
and the Ubuntu 24.04 `gcc-riscv64-unknown-elf` package.

```sh
make lint                                   # verilator --lint-only -Wall
make program                                # C program in Icarus Verilog
git clone https://github.com/riscv-software-src/riscv-tests ../riscv-tests
git -C ../riscv-tests checkout 77a23fc344f6c89305c95d58aa4cf959f7d014b0
make riscv-tests RISCV_TESTS=../riscv-tests
git clone https://github.com/YosysHQ/riscv-formal ../riscv-formal
git -C ../riscv-formal checkout c992aa61fdfe0846c5ed90324c596202a1c69b76
make formal RISCV_FORMAL=../riscv-formal    # or CHECKS="insn_add_ch0 reg_ch0"
make fpga-ice40                             # or fpga-ecp5
```

The testbench takes `+trace` to print every retired instruction from RVFI.

## Limits

- No CSRs, interrupts or trap handler: every exception halts the core, so
  software cannot recover from one.
- The formal checks are bounded: they cover every instruction sequence up to
  the stated depth; they are not unbounded proofs.
- The memory interface assumes a fixed one-cycle latency (block RAM). A
  slower external bus would need a stall input.
- The single-cycle execute path limits fmax.
- Self-modifying code needs FENCE.I between the store and the modified
  instruction, as the ISA requires.
- FPGA numbers come from synthesis and place-and-route only.

## What's next

- Zicsr with `mtvec`, `mepc`, `mcause`, `mstatus` and MRET, so traps reach a
  handler, the stock riscv-tests "p" environment and the `rv32mi` tests run,
  and riscv-formal's CSR checks apply.
- Interrupts (timer and external).
- A three-stage pipeline with a block-RAM register file and forwarding, to cut
  iCE40 LUTs and raise fmax.
- A stall/ready memory interface and riscv-formal's bus checks.
- riscv-arch-test (RISCOF) signature tests alongside riscv-tests.
- A Tiny Tapeout fit: a 32 x 32 flip-flop register file alone is far larger
  than one tile, so this would mean RV32E (16 registers), a narrower or
  bit-serial datapath, and program memory outside the chip.

## License

MIT, see [LICENSE](LICENSE). riscv-formal and riscv-tests are fetched at
pinned commits in CI, not vendored.
[`tests/riscv-tests/env/riscv_test.h`](tests/riscv-tests/env/riscv_test.h)
is adapted from riscv-test-env (BSD-3-Clause; its license is in
[`tests/riscv-tests/LICENSE.riscv-test-env`](tests/riscv-tests/LICENSE.riscv-test-env)).
