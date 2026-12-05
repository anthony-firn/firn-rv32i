// CSR-free test environment for riscv-tests on firn_rv32i.
//
// Adapted from riscv-test-env p/riscv_test.h (BSD-3-Clause, see
// tests/riscv-tests/LICENSE.riscv-test-env). The upstream "p" environment sets
// up mtvec, satp, PMP and mstatus with CSR instructions and ends a test with
// ECALL into a trap handler that writes tohost. This core has no Zicsr, so
// this version keeps the same register setup and the same tohost convention
// but writes tohost directly and then executes ECALL, which halts the core:
//   tohost = 1                  test passed
//   tohost = (TESTNUM << 1) | 1 test TESTNUM failed
// Before passing, a test also stores TESTNUM, the number of the last test
// case it ran, to firn_last_test. scripts/run_riscv_tests.sh requires it to
// equal the highest test_<n> label in the ELF, so a test that jumps to
// "pass" early (for example through a wrong branch target) does not pass.
// Test bodies and test_macros.h come unchanged from upstream riscv-tests.

#ifndef _ENV_FIRN_RV32I_H
#define _ENV_FIRN_RV32I_H

#define RVTEST_RV64U                                                    \
  .macro init;                                                          \
  .endm

#define RVTEST_RV32U                                                    \
  .macro init;                                                          \
  .endm

#define TESTNUM gp

#define INIT_XREG                                                       \
  li x1, 0;  li x2, 0;  li x3, 0;  li x4, 0;                            \
  li x5, 0;  li x6, 0;  li x7, 0;  li x8, 0;                            \
  li x9, 0;  li x10, 0; li x11, 0; li x12, 0;                           \
  li x13, 0; li x14, 0; li x15, 0; li x16, 0;                           \
  li x17, 0; li x18, 0; li x19, 0; li x20, 0;                           \
  li x21, 0; li x22, 0; li x23, 0; li x24, 0;                           \
  li x25, 0; li x26, 0; li x27, 0; li x28, 0;                           \
  li x29, 0; li x30, 0; li x31, 0;

#define RVTEST_CODE_BEGIN                                               \
        .section .text.init;                                            \
        .align  6;                                                      \
        .globl _start;                                                  \
_start:                                                                 \
        INIT_XREG;                                                      \
        li TESTNUM, 0;                                                  \
        init;

#define RVTEST_CODE_END                                                 \
        unimp

#define RVTEST_PASS                                                     \
        fence;                                                          \
        sw TESTNUM, firn_last_test, t5;                                 \
        li TESTNUM, 1;                                                  \
        li a7, 93;                                                      \
        li a0, 0;                                                       \
        sw TESTNUM, tohost, t5;                                         \
        ecall

#define RVTEST_FAIL                                                     \
        fence;                                                          \
1:      beqz TESTNUM, 1b;                                               \
        sll TESTNUM, TESTNUM, 1;                                        \
        or TESTNUM, TESTNUM, 1;                                         \
        li a7, 93;                                                      \
        addi a0, TESTNUM, 0;                                            \
        sw TESTNUM, tohost, t5;                                         \
        ecall

#define EXTRA_DATA

#define RVTEST_DATA_BEGIN                                               \
        EXTRA_DATA                                                      \
        .pushsection .tohost,"aw",@progbits;                            \
        .align 6; .global tohost; tohost: .dword 0; .size tohost, 8;    \
        .align 6; .global fromhost; fromhost: .dword 0; .size fromhost, 8;\
        .align 6; .global firn_last_test; firn_last_test: .word 0;      \
        .size firn_last_test, 4;                                        \
        .popsection;                                                    \
        .align 4; .global begin_signature; begin_signature:

#define RVTEST_DATA_END .align 4; .global end_signature; end_signature:

#endif
