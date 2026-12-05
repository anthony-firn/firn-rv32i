/* Linker script for riscv-tests on firn_rv32i: reset address 0, 64 KiB of
   simulated memory.
   Adapted from riscv-test-env p/link.ld (BSD-3-Clause, see
   LICENSE.riscv-test-env in this directory): only the base address
   changed. */
OUTPUT_ARCH( "riscv" )
ENTRY(_start)

SECTIONS
{
  . = 0x00000000;
  .text.init : { *(.text.init) }
  . = ALIGN(0x1000);
  .tohost : { *(.tohost) }
  . = ALIGN(0x1000);
  .text : { *(.text) }
  . = ALIGN(0x1000);
  .data : { *(.data) }
  .bss : { *(.bss) }
  _end = .;
}
