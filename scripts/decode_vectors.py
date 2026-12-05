#!/usr/bin/env python3
"""Instruction words and their expected legality for sim/decode_tb.v.

usage: decode_vectors.py <out.hex>

Every major opcode (all 128 values of bits 6:0) x every funct3 x six funct7
values, plus SYSTEM and MISC-MEM words that the sweep's fixed register fields
cannot produce. Each line is 9 hex digits: 1 = legal, 0 = illegal, then the
32-bit word. Legality comes from the RV32I and Zifencei opcode tables below,
written from the ISA manual independently of the RTL's decoder.
"""
import sys

RD, RS1, RS2 = 5, 6, 7
FUNCT7S = (0x00, 0x20, 0x01, 0x40, 0x7F, 0x30)

# opcode -> legal(funct3, funct7). RV32I base plus Zifencei; no C, no Zicsr.
TABLE = {
    0b0110111: lambda f3, f7: True,                       # LUI
    0b0010111: lambda f3, f7: True,                       # AUIPC
    0b1101111: lambda f3, f7: True,                       # JAL
    0b1100111: lambda f3, f7: f3 == 0,                    # JALR
    0b1100011: lambda f3, f7: f3 in (0, 1, 4, 5, 6, 7),   # BEQ BNE BLT BGE BLTU BGEU
    0b0000011: lambda f3, f7: f3 in (0, 1, 2, 4, 5),      # LB LH LW LBU LHU
    0b0100011: lambda f3, f7: f3 in (0, 1, 2),            # SB SH SW
    0b0010011: lambda f3, f7: (f3 in (0, 2, 3, 4, 6, 7)   # ADDI SLTI SLTIU XORI ORI ANDI
                               or (f3 == 1 and f7 == 0x00)            # SLLI
                               or (f3 == 5 and f7 in (0x00, 0x20))),  # SRLI SRAI
    0b0110011: lambda f3, f7: (f7 == 0x00                 # ADD SLL SLT SLTU XOR SRL OR AND
                               or (f7 == 0x20 and f3 in (0, 5))),     # SUB SRA
    # FENCE and FENCE.I: their other fields are reserved and must be ignored.
    0b0001111: lambda f3, f7: f3 in (0, 1),
}
# SYSTEM (0b1110011): only ECALL and EBREAK, with every other field zero.
SYSTEM_LEGAL = {0x00000073, 0x00100073}

EXTRA = [
    0x00000073,  # ECALL
    0x00100073,  # EBREAK
    0x000000F3,  # ECALL with rd = x1
    0x00008073,  # ECALL with rs1 = x1
    0x00200073,  # SYSTEM funct12 = 2 (URET in old drafts)
    0x10200073,  # SRET
    0x30200073,  # MRET
    0x10500073,  # WFI
    0x30001073,  # CSRRW x0, mstatus, x0
    0xC0002573,  # RDCYCLE a0 (CSRRS)
    0x0FF0000F,  # FENCE iorw, iorw
    0x8330000F,  # FENCE.TSO
    0x0000100F,  # FENCE.I
    0xFFF3100F,  # FENCE.I with nonzero reserved fields
]


def legal(word: int) -> bool:
    opcode = word & 0x7F
    if opcode == 0b1110011:
        return word in SYSTEM_LEGAL
    rule = TABLE.get(opcode)
    return bool(rule and rule((word >> 12) & 7, word >> 25))


def main() -> int:
    words = [(f7 << 25) | (RS2 << 20) | (RS1 << 15) | (f3 << 12) | (RD << 7) | opcode
             for opcode in range(128) for f3 in range(8) for f7 in FUNCT7S]
    words += EXTRA
    with open(sys.argv[1], "w") as f:
        for w in words:
            f.write(f"{int(legal(w))}{w:08x}\n")
    n_legal = sum(legal(w) for w in words)
    print(f"{len(words)} vectors: {n_legal} legal, {len(words) - n_legal} illegal")
    return 0


if __name__ == "__main__":
    sys.exit(main())
