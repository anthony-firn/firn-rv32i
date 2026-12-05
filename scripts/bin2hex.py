#!/usr/bin/env python3
"""Convert a flat binary to a $readmemh file: one little-endian 32-bit word per line.

usage: bin2hex.py <in.bin> <out.hex> [min_words]
"""
import sys


def main() -> int:
    if len(sys.argv) not in (3, 4):
        print(__doc__.strip(), file=sys.stderr)
        return 2
    with open(sys.argv[1], "rb") as f:
        data = f.read()
    data += b"\0" * (-len(data) % 4)
    words = [int.from_bytes(data[i:i + 4], "little") for i in range(0, len(data), 4)]
    if len(sys.argv) == 4:
        min_words = int(sys.argv[3])
        if len(words) > min_words:
            print(f"image is {len(words)} words, more than {min_words}", file=sys.stderr)
            return 1
        words += [0] * (min_words - len(words))
    with open(sys.argv[2], "w") as f:
        f.writelines(f"{w:08x}\n" for w in words)
    return 0


if __name__ == "__main__":
    sys.exit(main())
