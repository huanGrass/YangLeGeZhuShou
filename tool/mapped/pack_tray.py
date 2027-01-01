"""Pack the ordinary tray review network, one scale per matrix or bias.

The float32 export uses input-major matrices, each followed by its bias.
See tray_model.hpp for the board, symbol, visible route and item inputs.
"""
import argparse
from pathlib import Path

from pack_interlocked import layers

LAYERS = (
    ("board", 128, 64),
    ("token", 40, 32),
    ("kind", 32, 16),
    ("route", 64, 32),
    ("pool", 160, 64),
    ("value", 64, 32),
    ("tail", 32, 12),
    ("ask", 64, 32),
    ("score", 32, 24),
    ("rank", 24, 1),
    ("items", 64, 3),
)


def pack(source, output):
    lines = [
        "// Ordinary tray decisions. Scale each matrix and bias independently.",
        "inline void initialize(Network& net) {",
        *layers(source, "net", LAYERS),
        "}",
        "",
    ]
    output.write_text("\n".join(lines), encoding="utf-8", newline="\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    pack(args.source, args.output)
