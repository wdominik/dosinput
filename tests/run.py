#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.14"
# ///
"""End-to-end test of DOSINPUT.COM under a headless DOSBox-X.

1. tests/basic.txt is replayed into EVLOG.COM, twice. What EVLOG saw must be
   the script: every event with its mask, buttons and position, the scripted
   number of ticks apart, and the same in both runs.
2. tests/motion.txt is replayed the same way, with the mouse captured: every
   motion must come back from INT 33h function 0Bh exactly, once.
3. Broken scripts are refused with the right message and exit code 1, and
   a motion without the mouse captured too.
4. Without the integration device DOSINPUT.COM refuses to load.

    uv run tests/run.py [BUILD_DIR]
"""

import argparse
import os
import shutil
import struct
import subprocess
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path

HERE = Path(__file__).resolve().parent

CONF = """\
[sdl]
autolock = false
[dosbox]
machine = svga_s3
[cpu]
core = normal
cycles = fixed 20000
integration device = {device}
"""


@dataclass(frozen=True, slots=True)
class Event:
    """One record of LOG.BIN: what the witness saw, and on which BIOS tick."""

    kind: str
    a: int
    b: int
    x: int
    y: int
    tick: int

    @property
    def seen(self) -> tuple[str, int, int, int, int]:
        return (self.kind, self.a, self.b, self.x, self.y)


# What the witness must see, and how many ticks after the first event.
# Mode 13h reports x in steps of two, so every x is even.
EXPECTED: list[tuple[tuple[str, int, int, int, int], int]] = [
    (("M", 0x01, 0, 200, 100), 0),  # move
    (("M", 0x02, 1, 200, 100), 5),  # left down
    (("M", 0x04, 0, 200, 100), 8),  # left up
    (("M", 0x01, 0, 104, 50), 10),  # move
    (("M", 0x08, 2, 104, 50), 15),  # right down
    (("K", 0x1E61, 0, 0, 0), 17),  # key a
    (("M", 0x10, 0, 104, 50), 21),  # right up, sorted behind the key
    (("K", 0x1E61, 0, 0, 0), 27),  # scan 1e 9e
]

# The same for tests/motion.txt, with the mouse captured. Every motion comes
# with a move event where the pointer is; the motion counters ('R') are what
# function 0Bh returned on that tick, and only when not 0, 0.
EXPECTED_MOTION: list[tuple[tuple[str, int, int, int, int], int]] = [
    (("M", 0x01, 0, 200, 100), 0),  # move
    (("M", 0x01, 0, 200, 100), 5),  # motion 5 -3: the pointer stays
    (("R", 5, -3, 0, 0), 5),
    (("M", 0x01, 0, 200, 100), 10),  # motion -100 +40
    (("R", -100, 40, 0, 0), 10),
    (("M", 0x01, 0, 200, 100), 15),  # motion 1 2 and 3 4: one event, the sum
    (("R", 4, 6, 0, 0), 15),
    (("M", 0x01, 0, 300, 150), 20),  # move: no mickeys
    (("M", 0x01, 0, 300, 150), 25),  # motion -32768 32767
    (("R", -32768, 32767, 0, 0), 25),
    (("M", 0x01, 0, 300, 150), 30),  # motion 0 0
]

# Broken scripts and what DOSINPUT.COM must answer.
REFUSED: dict[str, tuple[str, str]] = {
    "ARITY": ("5 move 1\n", "dosinput: line 1: not a number, or too large"),
    "VERB": ("10 jump 1 2\n", "dosinput: line 1: no such verb (move, motion, down, up, click, key, scan, capture)"),
    "BACK": ("10 move 1 2\n5 move 1 2\n", "dosinput: line 2: the tick is before the line above"),
    "BUTTON": ("# comment\n10 click thumb\n", "dosinput: line 2: no such button (left, right, middle)"),
    "TRAIL": ("10 move 1 2 3\n", "dosinput: line 1: unexpected text after the event"),
    "KEY": ("10 key nokey\n", "dosinput: line 1: no such key name; scan takes raw codes"),
    "SCAN": ("10 scan 1ff\n", "dosinput: line 1: a scan code is one hex byte"),
    "HOLD": ("10 click left 0\n", "dosinput: line 1: a click is held at least one tick"),
    "MARITY": ("10 motion 1\n", "dosinput: line 1: not a number, or too large"),
    "MSIGN": ("10 motion - 1 2\n", "dosinput: line 1: not a number, or too large"),
    "MHIGH": ("10 motion 32768 0\n", "dosinput: line 1: a motion is -32768 to 32767 mickeys"),
    "MLOW": ("10 motion 0 -32769\n", "dosinput: line 1: a motion is -32768 to 32767 mickeys"),
    # A valid script, refused at load: the refusals run without CAPMOUSE /C.
    "NOCAP": ("10 motion 1 2\n", "dosinput: motion needs the mouse captured: CAPMOUSE /C before DOSINPUT"),
}


def dosbox(work: Path, commands: list[str], *, device: bool = True) -> None:
    """Runs commands in a headless DOSBox-X with work mounted as C:.

    The commands go into a batch file: DOSBox-X drops `-c` options past the
    first dozen or so.
    """
    conf = work / "dosbox.conf"
    conf.write_text(CONF.format(device="true" if device else "false"))
    (work / "RUN.BAT").write_bytes("".join(f"{c}\r\n" for c in ["@ECHO OFF", *commands]).encode("ascii"))
    subprocess.run(
        [
            *("dosbox-x", "-conf", str(conf), "-nogui", "-nomenu", "-fastlaunch", "-time-limit", "30"),
            *("-c", f'MOUNT C "{work}"', "-c", "C:", "-c", "RUN.BAT", "-exit"),
        ],
        env=os.environ | {"SDL_VIDEODRIVER": "dummy", "SDL_AUDIODRIVER": "dummy"},
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        timeout=90,
        check=False,
    )


def signed(word: int) -> int:
    return word - 0x10000 if word & 0x8000 else word


def read_log(path: Path) -> list[Event]:
    """The motion counters ('R') are signed; everything else is unsigned."""
    data = path.read_bytes()
    (count,) = struct.unpack_from("<H", data)
    return [
        Event(chr(kind), signed(a), signed(b), x, y, tick) if kind == ord("R") else Event(chr(kind), a, b, x, y, tick)
        for kind, a, b, x, y, tick in struct.iter_unpack("<6H", data[2 : 2 + 12 * count])
    ]


def replay(build: Path, script: str, *, capture: bool = False) -> list[Event]:
    """Replays tests/<script>.txt into EVLOG; with capture, after CAPMOUSE /C."""
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        for name in ("DOSINPUT.COM", "EVLOG.COM"):
            shutil.copy(build / name, work)
        shutil.copy(HERE / f"{script}.txt", work / f"{script.upper()}.TXT")
        dosbox(work, [*(["CAPMOUSE /C > NUL"] if capture else []), f"DOSINPUT {script.upper()}.TXT", "EVLOG"])
        log = work / "LOG.BIN"
        if not log.exists():
            sys.exit("FAIL: EVLOG wrote no LOG.BIN (is dosbox-x on PATH?)")
        return read_log(log)


def spacing(events: list[Event]) -> list[tuple[tuple[str, int, int, int, int], int]]:
    """The events with their ticks after the first; the BIOS tick count
    itself starts from the host's time of day."""
    return [(e.seen, e.tick - events[0].tick) for e in events] if events else []


def check_replay(
    build: Path, script: str, expected: list[tuple[tuple[str, int, int, int, int], int]], *, capture: bool = False
) -> list[str]:
    print(f"{script}.txt:")
    first, second = replay(build, script, capture=capture), replay(build, script, capture=capture)
    for e in first:
        print(f"  tick {e.tick:>6}  {e.seen}")
    errors = []
    got = spacing(first)
    if len(got) != len(expected):
        errors.append(f"{script}: {len(got)} events seen, {len(expected)} expected")
    for i, (want, seen) in enumerate(zip(expected, got, strict=False)):
        if want != seen:
            errors.append(f"{script}: event {i}: saw {seen}, expected {want}")
    if got != spacing(second):
        errors.append(f"{script}: the two runs differ:\n  {got}\n  {spacing(second)}")
    return errors


def check_refusals(build: Path) -> list[str]:
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        shutil.copy(build / "DOSINPUT.COM", work)
        commands = []
        for name, (text, _) in REFUSED.items():
            (work / f"{name}.TXT").write_text(text)
        for name in [*REFUSED, "MISSING"]:
            commands += [f"DOSINPUT {name}.TXT > {name}.OUT", f"IF ERRORLEVEL 1 ECHO 1 > {name}.LVL"]
        dosbox(work, commands)
        expected = {name: message for name, (_, message) in REFUSED.items()}
        expected["MISSING"] = "dosinput: cannot read the script"
        errors = []
        for name, message in expected.items():
            out = work / f"{name}.OUT"
            said = out.read_text(errors="replace").strip() if out.exists() else "<nothing>"
            if said != message:
                errors.append(f"{name}: said {said!r}, expected {message!r}")
            if not (work / f"{name}.LVL").exists():
                errors.append(f"{name}: exit code 0, expected 1")
        print(f"  {len(expected)} scripts refused, each with its message")

        (work / "OK.TXT").write_text("10 move 1 2\n")
        dosbox(work, ["DOSINPUT OK.TXT > NODEV.OUT"], device=False)
        said = (work / "NODEV.OUT").read_text(errors="replace").strip()
        if "no DOSBox-X integration device" not in said:
            errors.append(f"without the device: said {said!r}")
        return errors


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("build", nargs="?", type=Path, default=HERE.parent / "build")
    build = parser.parse_args().build
    if shutil.which("dosbox-x") is None:
        print("FAIL: dosbox-x is not on PATH", file=sys.stderr)
        return 1

    errors = (
        check_replay(build, "basic", EXPECTED)
        + check_replay(build, "motion", EXPECTED_MOTION, capture=True)
        + check_refusals(build)
    )
    for error in errors:
        print("FAIL:", error)
    if errors:
        return 1
    print(
        f"ok: {len(EXPECTED)} and {len(EXPECTED_MOTION)} events as scripted in both runs; "
        f"{len(REFUSED) + 2} refusals as expected"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
