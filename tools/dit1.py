#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.14"
# ///
"""Decode the DIT1 records of a trace build of DOSINPUT.COM from a DOSBox-X log.

    uv run tools/dit1.py DOSBOX.LOG    # one JSON object per record

Each record has seven eight-digit hexadecimal fields: local tick, BIOS tick,
emulator time in 16.16 milliseconds, VGA status at 3DAh, next event index,
packed argument:kind (FFFFFFFF for a tick sample) and packed y:x.
"""

import json
import re
import sys
from pathlib import Path

TRACE = re.compile(r"DIT1 " + r"([0-9A-F]{8}) " * 6 + r"([0-9A-F]{8})")


def parse_trace(text: str) -> list[dict]:
    """Decode every DIT1 record; unwrap the clock at 65.536 seconds between samples."""
    records = []
    previous = None
    epoch = 0
    for match in TRACE.finditer(text):
        tick, bios, clock, status, index, packed, xy = (int(value, 16) for value in match.groups())
        if previous is not None and clock < previous:
            epoch += 1 << 32
        previous = clock
        records.append(
            {
                "dosinput_tick": tick,
                "bios_tick": bios,
                "emulator_time_raw": clock,
                "emulator_time_ms": (epoch + clock) / 65536,
                "vga_status_3da": status,
                "next_event_index": index,
                "event": None
                if packed == 0xFFFFFFFF
                else {"kind": packed & 255, "argument": packed >> 8, "x": xy & 65535, "y": xy >> 16},
            }
        )
    return records


def main() -> None:
    if len(sys.argv) != 2:
        sys.exit("usage: dit1.py DOSBOX.LOG")
    for record in parse_trace(Path(sys.argv[1]).read_text(errors="replace")):
        print(json.dumps(record))


if __name__ == "__main__":
    main()
