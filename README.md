# firn-rv32i

[![CI](https://github.com/anthony-firn/firn-rv32i/actions/workflows/ci.yml/badge.svg)](https://github.com/anthony-firn/firn-rv32i/actions/workflows/ci.yml)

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

Every number below comes from CI run [47578647695](https://github.com/anthony-firn/firn-rv32i/actions/runs/47578647695) on commit
`71e1dfd`, the last commit that changed the RTL.

| CI job | result |
|---|---|
| riscv-formal ([YosysHQ/riscv-formal](https://github.com/YosysHQ/riscv-formal) at `c992aa6`, SymbiYosys BMC, boolector) | **@FORMAL_COUNT@ checks pass**: all 37 `insn_*` checks at depth 20, plus `ill`, `reg`, `pc_fwd`, `pc_bwd`, `causal`, `causal_mem`, `causal_io`, `unique`, `liveness`, `hang` and `cover` ([depths](#riscv-formal)) |
| riscv-formal negative controls | **4/4 injected bugs caught**: each makes its check fail ([list](#negative-controls)) |
| riscv-tests ([riscv-software-src/riscv-tests](https://github.com/riscv-software-src/riscv-tests) at `77a23fc`), Icarus Verilog | **42/42 rv32ui-p tests pass** by the tohost convention; `ma_data` traps by design (misaligned access is not supported; it halts with cause 4) |
| C program (Fibonacci + CRC-32), GCC 13.2 `-march=rv32i -O2` | output matches `sw/expected.out`; exit code 0; 12,283 instructions in 15,044 cycles (CPI 1.22) |
| iCE40 UP5K, yosys + nextpnr-ice40 | 1,710 of 5,280 logic cells (32%): 1,558 LUT4, 274 flip-flops, 20 of 30 block RAMs; **fmax 16.72 MHz, meets the 12 MHz target** |
| ECP5 LFE5U-25F, yosys + nextpnr-ecp5 | 1,422 LUT4, 270 flip-flops, 6 DP16KD block RAMs; **fmax 46.29 MHz** (25 MHz target) |
| Verilator 5.055 `--lint-only -Wall` | clean: core, core with RVFI, and SoC |

The FPGA figures are for the whole SoC (core, 4 KiB of RAM, output
register). The core alone, from yosys on iCE40, is 1,530 LUT4, 180
flip-flops and 4 block RAMs (the register file). No board has been tested:
these are synthesis and place-and-route results only.

## Design

The core is one file, [`rtl/firn_rv32i.v`](rtl/firn_rv32i.v): about 400
lines, a quarter of them the optional RVFI port. It is a three-stage
pipeline built around synchronous memories, so instruction memory, data
memory and the register file all map to FPGA block RAM.

```
       IF                    ID                             EX
 +-------------+     +-----------------+     +--------------------------------------+
 | next PC mux |---->| instruction RAM |---->| ex_insn, ex_pc: decode               |
 | (imem_addr) |     |   imem_rdata    |     |                                      |
 +-------------+     |      | rs1, rs2 |     | rs1/rs2 value: register file RAM, or |
    ^       ^        |      v          |     | the forwarding register              |
    |       |        | register file   |---->|                                      |
    |       |        | RAM, read port  |     | ALU, branch compare, load/store      |
    |       |        +-----------------+     | address, trap detect --> HALT        |
    |       |                                |                                      |
    |       +----- id_pc + 4                 | write-back --> register file RAM     |
    |                                        |            --> forwarding register   |
    +------------- branch/jump target <------| taken: the ID instruction is squashed |
                                             |                                      |
                     data RAM <--------------| dmem_addr, dmem_we, dmem_wdata       |
                         |                   |                                      |
                         +------------------>| LOAD cycle: align, extend dmem_rdata |
                                             +--------------------------------------+
```

### Pipeline and hazards

- **IF.** The core drives `imem_addr`; the instruction memory returns the
  word on `imem_rdata` in the next cycle. The memory's output register is the
  IF/ID pipeline register. Fetch is sequential (`id_pc + 4`) unless EX
  redirects it.
- **ID.** The instruction on `imem_rdata` addresses the register file, a
  32 x 32 synchronous RAM with two read ports. Its values arrive in the next
  cycle, together with the instruction, in EX.
- **EX.** Decode, ALU, branch resolution, the load/store address, the store
  itself and register write-back.
- **Read-after-write.** The register file is read at the same clock edge at
  which the instruction in EX writes back, and the RAM returns the old value
  then. At that edge the core also records the written value in a forwarding
  register and selects it in EX. Older writes are already in the RAM, so this
  one bypass covers every case.
- **Control.** A taken branch or jump in EX sends its target straight to
  `imem_addr` and turns the wrong-path instruction in ID into a bubble: one
  cycle of penalty. There is no branch prediction beyond "not taken".
- **Loads.** Data memory is synchronous, so a load stays in EX for a second
  cycle (state LOAD) and writes back from `dmem_rdata`. ID holds its
  instruction (it is fetched again) and re-reads the register file, with
  forwarding, at the end of that cycle.
- **CPI** is 1, plus 1 for each taken branch, jump or FENCE.I and 1 for each
  load.
- **FENCE is a no-op; FENCE.I refetches.** There is no cache or store
  buffer, and a store is written at the edge that ends its EX cycle. But the
  instruction behind a FENCE.I was fetched at that same edge, so it may be
  stale. FENCE.I therefore acts as a jump to pc+4: the ID instruction is
  squashed and fetched again, after every earlier store.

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

| check | what it shows | depth (cycles) |
|---|---|---|
| `insn_*` (37, one per RV32I instruction) | the instruction changes rd, the PC and memory as riscv-formal's ISA model says, and traps exactly when the model says | 20 |
| `ill` | an all-zero instruction word traps with no side effects | 20 |
| `reg` | every register read returns the last value written to that register | start 10, check 20 |
| `pc_fwd`, `pc_bwd` | each instruction starts at the PC the previous one said comes next | start 10, check 30 |
| `causal`, `causal_mem`, `causal_io` | no instruction retires before an older one that writes what it reads (register, memory, I/O) | start 10, check 30 |
| `unique` | no two retired instructions share an `rvfi_order` number | 1 / 10 / 30 |
| `liveness` | a non-halting instruction is always followed by another | 1 / 10 / 30 |
| `hang` | the core retires instructions | 1 / 30 |
| `cover` | four retired instructions, and a trapping one, are reachable | 1 / 20 |

`reg` runs to 20 cycles rather than 30 because it is by far the slowest check
(it tracks the whole register file).

Not run, and why:

- `csrw`, `csr_ill`, `csrc_*`: the core has no CSRs.
- `bus_imem`, `bus_dmem` and their `_fault` and `_io_*` variants: they need
  the RVFI bus extension wired into the wrapper; not done in v0.
- `fault`: the memory interface has no error response to model.

#### Negative controls

A passing check only means something if the check can fail.
[`scripts/formal_mutants.sh`](scripts/formal_mutants.sh) injects four known
bugs into a copy of the core and CI requires the matching check to fail:

| injected bug | check | result |
|---|---|---|
| SUB computes ADD | `insn_sub_ch0` | caught (check fails) |
| LB zero-extends instead of sign-extending | `insn_lb_ch0` | caught (check fails) |
| no rs1 forwarding (read-after-write hazard) | `reg_ch0` | caught (check fails) |
| taken branch does not squash the wrong-path instruction | `pc_fwd_ch0` | caught (check fails) |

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
been tested. The register file maps to block RAM (two copies, one per read
port). The first version of this core read the register file
combinationally, which on iCE40 (no LUT RAM) meant about a thousand
flip-flops and wide multiplexers: 84% of the UP5K and under 12 MHz. Moving
it into block RAM is why the core has an ID stage.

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
- EX does all its work in one cycle, which limits fmax (see What's next).
- Self-modifying code needs FENCE.I between the store and the modified
  instruction, as the ISA requires: the next instruction is already fetched
  when a store executes.
- FPGA numbers come from synthesis and place-and-route only.

## What's next

- Zicsr with `mtvec`, `mepc`, `mcause`, `mstatus` and MRET, so traps reach a
  handler, the stock riscv-tests "p" environment and the `rv32mi` tests run,
  and riscv-formal's CSR checks apply.
- Interrupts (timer and external).
- Shorter critical path: the taken-branch redirect goes from the register
  file output through the comparator to the instruction RAM address in one
  cycle. Registering the redirect (one more cycle of branch penalty) or
  adding a small branch predictor would raise fmax.
- A stall/ready memory interface and riscv-formal's bus checks.
- riscv-arch-test (RISCOF) signature tests alongside riscv-tests.
- A Tiny Tapeout fit. There is no block RAM there, so the 32 x 32 register
  file becomes flip-flops, which alone is far larger than one tile. A fit
  would mean RV32E (16 registers), a narrower or bit-serial datapath, and
  program memory outside the chip.

## License

MIT, see [LICENSE](LICENSE). riscv-formal and riscv-tests are fetched at
pinned commits in CI, not vendored.
[`tests/riscv-tests/env/riscv_test.h`](tests/riscv-tests/env/riscv_test.h)
is adapted from riscv-test-env (BSD-3-Clause; its license is in
[`tests/riscv-tests/LICENSE.riscv-test-env`](tests/riscv-tests/LICENSE.riscv-test-env)).
