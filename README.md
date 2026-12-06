# firn-rv32i

[![CI](https://github.com/anthony-firn/firn-rv32i/actions/workflows/ci.yml/badge.svg)](https://github.com/anthony-firn/firn-rv32i/actions/workflows/ci.yml)

A small RISC-V **RV32I** core in Verilog (machine mode only), verified the way
open-source cores usually are, all in GitHub Actions:

- **riscv-formal** (YosysHQ) with SymbiYosys: all 37 of riscv-formal's
  RV32I instruction checks plus its register, PC, causality, uniqueness and
  liveness checks; riscv-formal's instruction- and data-memory checks against
  a block-RAM memory model; and reset and trap checks;
- **negative controls**: 14 injected bugs, each of which must make its
  formal check fail, and broken cores that the riscv-tests and decode-test
  runs must reject;
- the **riscv-tests** `rv32ui` suite in Icarus Verilog, in a CSR-free test
  environment;
- a **C program** (Fibonacci and CRC-32) built with RISC-V GCC and run in
  simulation, with its console output checked, plus directed reset and
  instruction-decode tests;
- **FPGA synthesis and place-and-route** for iCE40 UP5K and ECP5 with yosys and
  nextpnr;
- **Verilator lint** (`--lint-only -Wall`), clean.

Built with AI coding agents; I set the requirements and reviewed the results.

## Results

Every number below comes from CI run [47585340584](https://github.com/anthony-firn/firn-rv32i/actions/runs/47585340584) on commit
`3c5e109`, the last commit that changed anything but this README.

| CI job | result |
|---|---|
| Formal: [YosysHQ/riscv-formal](https://github.com/YosysHQ/riscv-formal) at `c992aa6`, SymbiYosys BMC, boolector | **52/52 checks pass**: riscv-formal's 37 RV32I `insn_*` checks at depth 20, plus `ill`, `reg`, `pc_fwd`, `pc_bwd`, `causal`, `causal_mem`, `causal_io`, `unique`, `liveness`, `hang` and `cover`, plus `memcheck_imem`, `memcheck_dmem`, `memcheck_reset` and `memcheck_trap` ([depths and what is not covered](#riscv-formal)) |
| Formal negative controls | **14/14 injected bugs caught**: each makes its check fail, and the failing assertion is shown ([list](#negative-controls)) |
| riscv-tests ([riscv-software-src/riscv-tests](https://github.com/riscv-software-src/riscv-tests) at `77a23fc`), Icarus Verilog, CSR-free env | **42/42 rv32ui tests pass** by the tohost convention, each after its last test case; `ma_data` traps by design (misaligned access is not supported; it halts with cause 4). Negative control: a core without the load refetch fails 12 of 42, `lb` included |
| C program (Fibonacci + CRC-32), GCC 13.2 `-march=rv32i -O2` | output matches `sw/expected.out`; exit code 0; 12,283 instructions in 15,044 cycles (CPI 1.22) |
| Reset and decode tests, Icarus Verilog | no write or read during a reset pulse with `sw` or `addi` in EX; 6,158 encodings decoded as legal or illegal exactly as the reference says (0 mismatches). Negative control: a decoder that accepts M-extension encodings gets 8 mismatches |
| iCE40 UP5K, yosys + nextpnr-ice40, seed 1, I/O unconstrained | 1,707 of 5,280 logic cells (32%): 1,528 LUT4, 182 carry cells (SB_CARRY), 270 flip-flops, 20 of 30 block RAMs; **fmax 16.70 MHz, meets the 12 MHz target** |
| ECP5 LFE5U-25F, yosys + nextpnr-ecp5, seed 1, I/O unconstrained | 1,427 LUT4, 95 carry cells (CCU2C), 270 flip-flops, 6 DP16KD block RAMs; **fmax 45.65 MHz** (25 MHz target) |
| Verilator 5.055 `--lint-only -Wall` | clean: core, core with RVFI, and SoC |

The FPGA figures are for the whole SoC (core, 4 KiB of RAM, output
register). The core alone, from yosys on iCE40, is 1,469 LUT4, 180 carry
cells, 180 flip-flops and 4 block RAMs (the register file). No board has been
tested: these are synthesis and place-and-route results only.

## Design

The core is one file, [`rtl/firn_rv32i.v`](rtl/firn_rv32i.v): about 410
lines, a fifth of them (77) the optional RVFI port. It is a three-stage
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
- **Reset** is synchronous. While `rst` is high nothing commits: no register
  write, no load or store, no RVFI report. The register file itself is not
  reset (see Limits).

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

[`scripts/formal_gen.sh`](scripts/formal_gen.sh) copies
[`formal/checks.cfg`](formal/checks.cfg) and
[`formal/wrapper.sv`](formal/wrapper.sv) into a checkout of
YosysHQ/riscv-formal at a pinned commit, where `genchecks.py` generates one
SymbiYosys task per check (48). The wrapper leaves both memories
unconstrained, so the solver may feed any instruction word and any load data
in any cycle. That makes those checks strong on the datapath, but it means
they never look at the fetch address or at when the core samples load data.
`RISCV_FORMAL_ALIGNED_MEM` is set, so the ISA model requires misaligned loads
and stores to trap.

The script adds four more tasks from
[`formal/memcheck.sby`](formal/memcheck.sby) and
[`formal/memcheck.sv`](formal/memcheck.sv), a harness modeled on
riscv-formal's own for nerv and VexRiscv. Both memories there behave like the
block RAMs in the testbench and the SoC (the word at the address presented in
one cycle arrives in the next), and reset is random after the first cycle:

- `memcheck_imem`: riscv-formal's `rvfi_imem_check`. Every retired
  instruction is the word that instruction memory holds at its PC, so a wrong
  fetch address or a missed refetch fails.
- `memcheck_dmem`: riscv-formal's `rvfi_dmem_check`. Every load returns what
  the last store to that address wrote. Memory answers only a read requested
  with `dmem_re`, one cycle later, so sampling load data at the wrong time
  fails.
- `memcheck_reset`: while reset is high the core neither writes nor reads
  data memory and does not write the register file (its write enable is
  reached through a hierarchical reference, connected when the design is
  flattened).
- `memcheck_trap`: a trapping instruction neither writes nor reads data
  memory.

All checks are bounded model checks (BMC) with boolector. Depths are in
cycles from reset:

| check | what it shows | depth (cycles) |
|---|---|---|
| `insn_*` (37: riscv-formal has one per RV32I instruction except FENCE, FENCE.I, ECALL and EBREAK) | the instruction changes rd, the PC and memory as riscv-formal's ISA model says, and traps exactly when the model says | 20 |
| `ill` | the all-zero instruction word traps with no side effects (the only illegal word this check tries) | 20 |
| `reg` | every register read returns the last value written to that register | start 10, check 20 |
| `pc_fwd`, `pc_bwd` | each instruction starts at the PC the previous one said comes next | start 10, check 30 |
| `causal`, `causal_mem`, `causal_io` | no instruction retires before an older one that writes what it reads (register, memory, I/O) | start 10, check 30 |
| `unique` | no two retired instructions share an `rvfi_order` number | 1 / 10 / 30 |
| `liveness` | a non-halting instruction is always followed by another | 1 / 10 / 30 |
| `hang` | the core retires instructions | 1 / 30 |
| `cover` | four retired instructions, and a trapping one, are reachable | 1 / 20 |
| `memcheck_imem`, `memcheck_dmem`, `memcheck_reset`, `memcheck_trap` | see above | 20 |

`reg` runs to 20 cycles rather than 30 because it is by far the slowest check
(it tracks the whole register file).

What the formal checks do not cover:

- Illegal encodings other than the all-zero word: covered in simulation by
  the decode test below.
- For a trapping instruction, `insn_*` checks only that the core traps when
  the model does. `memcheck_trap` adds that it does not touch data memory.
  That it does not write a register is not checked formally (the core halts
  right after it, so no later read could show the write); in the RTL every
  register write is gated by the no-exception condition.
- riscv-formal's own checks apply reset only in the first cycle. Only the
  four `memcheck_*` checks apply it in the middle of a run.
- The instruction-memory model in `memcheck_imem` is read-only: stores do not
  change what is fetched. FENCE.I and self-modifying code are therefore
  covered only in simulation, by the riscv-tests `fence_i` test.
- The `memcheck_*` checks are bounded at 20 cycles, like the `insn_*` checks.

Not run, and why:

- `csrw`, `csr_ill`, `csrc_*`: the core has no CSRs.
- `bus_imem`, `bus_dmem` and their `_fault` and `_io_*` variants: they need
  the RVFI bus extension wired into the core. `memcheck_imem` and
  `memcheck_dmem` cover the fetch address and the memory timing instead.
- `fault`: the memory interface has no error response to model.

#### Negative controls

A passing check only means something if the check can fail.
[`scripts/formal_mutants.sh`](scripts/formal_mutants.sh) injects each bug
listed in [`formal/mutants.tsv`](formal/mutants.tsv) into a copy of the core,
and CI requires the named check to fail. For each one it reports the assertion
that failed, with its source line; the logs and counterexample traces are
uploaded as the `formal-mutant-traces` artifact.

| injected bug | check | assertion that failed |
|---|---|---|
| SUB computes ADD | `insn_sub_ch0` | `rvfi_insn_check.sv:177` `assert(spec_rd_wdata == rd_wdata);` |
| LB zero-extends instead of sign-extending | `insn_lb_ch0` | `rvfi_insn_check.sv:177` `assert(spec_rd_wdata == rd_wdata);` |
| SB byte enable not shifted to the byte address | `insn_sb_ch0` | `rvfi_insn_check.sv:186` `assert(mem_wmask[i]);` |
| JALR does not clear bit 0 of the target | `insn_jalr_ch0` | `rvfi_insn_check.sv:178` `` assert(`rvformal_addr_eq(spec_pc_wdata, pc_wdata)); `` |
| jump to a misaligned target does not trap | `insn_jal_ch0` | `rvfi_insn_check.sv:198` `assert(spec_trap == trap);` |
| misaligned load does not trap | `insn_lw_ch0` | `rvfi_insn_check.sv:198` `assert(spec_trap == trap);` |
| no rs1 forwarding (read-after-write hazard) | `reg_ch0` | `rvfi_reg_check.sv:42` `assert(register_shadow == rvfi_rs1_rdata[...]);` |
| taken branch does not squash the wrong-path instruction | `pc_fwd_ch0` | `rvfi_pc_fwd_check.sv:41` `` assert(`rvformal_addr_eq(expect_pc, pc_rdata)); `` |
| ID does not hold while a load is in EX | `pc_fwd_ch0` | `rvfi_pc_fwd_check.sv:41` `` assert(`rvformal_addr_eq(expect_pc, pc_rdata)); `` |
| fetch does not hold during a load (held instruction not refetched) | `memcheck_imem` | `rvfi_imem_check.sv:44` `assert(insn[31:16] == imem_data);` |
| load read enable one cycle late | `memcheck_dmem` | `rvfi_dmem_check.sv:37` `assert(dmem_shadow[i*8 +: 8] == rvfi_mem_rdata[i*8 +: 8]);` |
| loads and stores in EX still run while reset is high | `memcheck_reset` | `memcheck.sv:138` `assert (!\uut.wb_we );` |
| a misaligned store still writes memory as it traps | `memcheck_trap` | `memcheck.sv:151` `assert (!dmem_active_q);` |
| a load's write-back still happens while reset is high | `memcheck_reset` | `memcheck.sv:138` `assert (!\uut.wb_we );` |

The refetch and read-enable bugs change only `imem_addr` and `dmem_re`, which
the riscv-formal wrapper does not observe, so none of the 48 riscv-formal
checks can see them; the `memcheck_*` checks exist for bugs like these. The
last bug's only effect in a reset cycle is a register write, so it shows that
the `wb_we` assertion is connected to the core.

### riscv-tests

The test bodies and `test_macros.h` come unchanged from
riscv-software-src/riscv-tests at a pinned commit, and the test list is read
from `isa/rv32ui/Makefrag` (the run fails unless it lists 43 tests). The
tests do not run in the stock "p" environment: that one sets up the trap
vector, PMP and `mstatus` with CSR instructions, drops to user mode and
reports results from a trap handler, none of which this core can run.
[`tests/riscv-tests/env/riscv_test.h`](tests/riscv-tests/env/riscv_test.h)
is a CSR-free environment with the same register setup and the same
**tohost convention**: a test writes `1` to `tohost` on success or
`(test number << 1) | 1` on failure, then executes ECALL, which halts the
core. The tests run in machine mode.

A test passes only if the core halts on ECALL with `tohost == 1` **and** the
last test case it ran is the highest-numbered `test_<n>` in its ELF. The env
stores the test number to a second word just before reporting a pass. Without
that check a control-flow bug can pass a test: on a core that skipped the
refetch during a load, `lb` jumped from its first failing compare straight
to the pass code and reported a pass after test case 2, though its last test
case is 19. The check proves that the last test case was reached, not that
every case ran: a bug that jumped forward into the last case would still
pass.

`ma_data` tests hardware support for misaligned loads and stores. The ISA
allows those accesses to trap instead, and this core does, so CI requires
`ma_data` to stop at its first access with cause 4 (misaligned load) and no
`tohost` write.

Negative control: CI also runs the suite on that broken core (`no_refetch`
in [`formal/mutants.tsv`](formal/mutants.tsv)) and requires it to fail,
`lb` included. 12 of the 42 tests fail on it. Seven of those (`fence`, `lb`,
`lbu`, `lh`, `lhu`, `sb`, `st_ld`) still write `tohost = 1` and fail only
because of the last-test-case check.

### C program

[`sw/main.c`](sw/main.c) prints Fibonacci numbers and the CRC-32 of
`"123456789"` through a console port at `0x1000_0000`. It is built with
`riscv64-unknown-elf-gcc -march=rv32i -mabi=ilp32 -O2` from Ubuntu 24.04. CI
compares the output with [`sw/expected.out`](sw/expected.out) and checks that
the program halts on ECALL with exit code 0.

### Reset and decode tests

- **Reset** (`make reset-test`): the testbench pulses reset for one cycle
  while a `sw` is in EX, and in a second run while an `addi` is. It stops
  with an error if data memory or the register file is written, or memory
  read, during any reset cycle; each run must then restart and halt on ECALL.
- **Decode** (`make decode-test`): every major opcode x funct3 x six funct7
  values, plus 14 SYSTEM and MISC-MEM words (CSR instructions, MRET, SRET,
  WFI, ECALL with nonzero fields, FENCE.TSO, FENCE.I with nonzero reserved
  fields): 6,158 words. Each runs on a freshly reset core, which must halt
  with cause 2 exactly when [`scripts/decode_vectors.py`](scripts/decode_vectors.py),
  written from the ISA manual's opcode tables rather than from the RTL, says
  the word is not RV32I or Zifencei. Negative control: a decoder that also
  accepts M-extension encodings (`accepts_mul` in
  [`formal/mutants.tsv`](formal/mutants.tsv)) must fail it; it gets 8
  mismatches.

### FPGA

[`fpga/soc_top.v`](fpga/soc_top.v) wraps the core with 4 KiB of block RAM
(loaded with the C program) and an 8-bit output register; `dmem_re` is the
data RAM's read enable. This is synthesis and place-and-route only: the I/O
pins are unconstrained, each result is from one placement seed (seed 1), and
no board has been tested. The register file maps to block RAM (two copies,
one per read port). The first version of this core read the register file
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
make program reset-test decode-test         # simulation, Icarus Verilog
git clone https://github.com/riscv-software-src/riscv-tests ../riscv-tests
git -C ../riscv-tests checkout 77a23fc344f6c89305c95d58aa4cf959f7d014b0
make riscv-tests RISCV_TESTS=../riscv-tests # and riscv-tests-negative
git clone https://github.com/YosysHQ/riscv-formal ../riscv-formal
git -C ../riscv-formal checkout c992aa61fdfe0846c5ed90324c596202a1c69b76
make formal RISCV_FORMAL=../riscv-formal    # or CHECKS="insn_add_ch0 memcheck_imem"
make formal-mutants RISCV_FORMAL=../riscv-formal
make fpga-ice40                             # or fpga-ecp5
```

The testbench takes `+trace` to print every retired instruction from RVFI.

## Limits

- No CSRs, interrupts or trap handler: every exception halts the core, so
  software cannot recover from one.
- The formal checks are bounded: they cover every instruction sequence up to
  the stated depth; they are not unbounded proofs. riscv-formal's own checks
  apply reset only at the start; the `memcheck_*` checks also apply it
  mid-run.
- The register file has no reset: its contents are X in simulation until
  written, arbitrary in formal, and zero on FPGA (block RAM initial value).
  The riscv-tests env clears every register first; the C program passes in
  simulation with them X.
- riscv-tests run in machine mode in a CSR-free environment; the stock "p"
  environment runs them in user mode.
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
and [`tests/riscv-tests/link.ld`](tests/riscv-tests/link.ld) are adapted from
riscv-test-env (BSD-3-Clause; its license is in
[`tests/riscv-tests/LICENSE.riscv-test-env`](tests/riscv-tests/LICENSE.riscv-test-env)).
[`formal/memcheck.sv`](formal/memcheck.sv) follows the structure of
riscv-formal's nerv and VexRiscv memory-check harnesses.
