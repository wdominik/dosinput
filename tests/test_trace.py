#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.14"
# ///
"""Verify optional IRQ diagnostics against an independent BIOS/input witness."""

import itertools
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "tools"))
from dit1 import parse_trace  # noqa: E402

sys.path.insert(0, str(HERE))
from run import EXPECTED, read_log, spacing  # noqa: E402


class TraceParserTests(unittest.TestCase):
    def test_clock_wrap_and_event_fields(self):
        rows = parse_trace(
            "LOG: Bochs port E9h: DIT1 00000001 00000100 FFFF0000 00000008 00000000 FFFFFFFF 00000000\n"
            "LOG: Bochs port E9h: DIT1 00000002 00000101 00010000 00000001 00000000 00001E04 00320190\n"
        )
        self.assertEqual(rows[1]["emulator_time_ms"] - rows[0]["emulator_time_ms"], 2)
        self.assertIsNone(rows[0]["event"])
        self.assertEqual(rows[1]["event"], {"kind": 4, "argument": 30, "x": 400, "y": 50})

    def test_unrelated_log_output_is_ignored(self):
        self.assertEqual(parse_trace("LOG: Started capturing video.\n"), [])


@unittest.skipUnless(shutil.which("dosbox-x") and shutil.which("nasm"), "requires dosbox-x and nasm")
class TraceWitnessTests(unittest.TestCase):
    def test_clock_matches_bios_and_preserves_input(self):
        with tempfile.TemporaryDirectory() as temporary:
            work = Path(temporary)
            subprocess.run(
                [
                    "nasm",
                    "-f",
                    "bin",
                    "-Werror",
                    "-DTRACE_START=20",
                    "-DTRACE_END=70",
                    "-o",
                    str(work / "DOSINPUT.COM"),
                    str(HERE.parent / "src/dosinput.asm"),
                ],
                check=True,
            )
            subprocess.run(
                ["nasm", "-f", "bin", "-Werror", "-o", str(work / "EVLOG.COM"), str(HERE / "evlog.asm")],
                check=True,
            )
            shutil.copy2(HERE / "basic.txt", work / "BASIC.TXT")
            (work / "RUN.BAT").write_bytes(b"@ECHO OFF\r\nDOSINPUT BASIC.TXT\r\nEVLOG\r\nEXIT\r\n")
            (work / "dosbox.conf").write_text(
                "[dosbox]\nmachine=svga_s3\nbochs debug port e9=true\n"
                "[cpu]\ncore=normal\ncycles=fixed 20000\nintegration device=true\n"
            )
            result = subprocess.run(
                [
                    "dosbox-x",
                    "-conf",
                    str(work / "dosbox.conf"),
                    "-nogui",
                    "-nomenu",
                    "-fastlaunch",
                    "-time-limit",
                    "15",
                    "-c",
                    f'MOUNT C "{work}"',
                    "-c",
                    "C:",
                    "-c",
                    "RUN.BAT",
                    "-exit",
                ],
                env=os.environ | {"SDL_VIDEODRIVER": "dummy", "SDL_AUDIODRIVER": "dummy"},
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                timeout=30,
                check=True,
            )
            records = parse_trace(result.stdout.decode(errors="replace"))
            ticks = [row for row in records if row["event"] is None]
            self.assertEqual([row["dosinput_tick"] for row in ticks], list(range(20, 71)))
            self.assertEqual(len({row["bios_tick"] - row["dosinput_tick"] for row in records}), 1)
            # The witness does not reprogram the PIT. Its BIOS clock therefore
            # advances at the standard 65536 / 1193182-second cadence.
            for before, after in itertools.pairwise(ticks):
                self.assertAlmostEqual(
                    after["emulator_time_ms"] - before["emulator_time_ms"],
                    1000 * 65536 / 1193182,
                    delta=0.1,
                )
            events = [row for row in records if row["event"] is not None]
            self.assertEqual([row["next_event_index"] for row in events], list(range(len(events))))
            self.assertEqual(spacing(read_log(work / "LOG.BIN")), EXPECTED)


if __name__ == "__main__":
    unittest.main()
