# dosinput

Scripted, repeatable mouse, keyboard and capture input for DOS programs
running in [DOSBox-X](https://dosbox-x.com/), headless.

DOSBox-X can type keys from a script (`AUTOTYPE`), but it cannot move or
click the mouse, and it times what it types by the host's wall clock.
dosinput works from inside the guest instead. `DOSINPUT.COM` is a small
resident program. It reads a plain-text script of events and carries out
each one on its tick of the emulated timer. Nothing needs to run on the
host. The events go through the
emulated mouse driver and keyboard controller, so the program under test
sees ordinary hardware events: its own INT 33h mouse handler is called, and
its own keyboard interrupt reads the scan codes.

```text
10      move 200 100     # the pointer to (200, 100)
+5      click left       # press, and let go two ticks later
+10     key enter
+10     capture image    # a DOSBox-X screenshot
```

It is made for measuring: driving a program to exactly the same state on
every run, so that its screens and sound can be compared. It works with any
DOS program that uses the mouse driver.

## Requirements

- **DOSBox-X** with the integration device enabled:

  ```ini
  [cpu]
  integration device = true
  ```

  or on the command line, `-set "cpu integration device=true"`.
  `DOSINPUT.COM` refuses to load without it. Plain DOSBox and DOSBox
  Staging have no such device.
- **A mouse driver in the guest.** DOSBox-X's built-in one is enough.
- **To build:** [NASM](https://www.nasm.us/), and optionally
  [`just`](https://github.com/casey/just).
- **To run the test:** [uv](https://docs.astral.sh/uv/), which fetches the
  Python 3.14 the test runner asks for.
- **Nothing else to use it.** `DOSINPUT.COM` and a script are all the guest
  needs.

## Build and test

```sh
just build    # build/DOSINPUT.COM, and build/EVLOG.COM for the test
just test     # runs the end-to-end test under a headless DOSBox-X
just lint     # ruff on the test runner
```

Without `just`, use `nasm -f bin -o DOSINPUT.COM src/dosinput.asm`.

There are no prebuilt binaries; build from the source. CI builds both
variants, lints, and runs the tests that need no emulator. The replay under
DOSBox-X runs only locally.

The tests check six things:

- **The replay.** `DOSINPUT` replays `tests/basic.txt` to `EVLOG.COM`, a
  witness program. `EVLOG` installs a mouse handler the way games do
  (INT 33h function 0Ch, every event), reads the motion counters with
  function 0Bh and keys through INT 16h. Every event must arrive with its
  mask, buttons and position, and the scripted number of ticks apart.
- **Motion.** `tests/motion.txt` is replayed the same way, with the mouse
  captured. Function 0Bh must return every motion exactly, on its tick and
  once, and a `move` must add no mickeys.
- **Repeatability.** The replay runs twice, and both runs must agree.
- **Broken scripts.** Each one must be refused with its message and exit
  code 1, and so must a `motion` without the mouse captured.
- **No device.** Without the integration device, `DOSINPUT` must refuse to
  load.
- **Optional IRQ diagnostics.** The trace window contains every requested
  tick, its counter agrees with the BIOS counter, emulator-time spacing
  agrees with the witness's standard PIT cadence, and input remains intact.

## Use

Put `DOSINPUT.COM` and a script into the guest, and load `DOSINPUT` before
the program:

```bat
DOSINPUT SCRIPT.TXT
GAME.EXE
```

`DOSINPUT` reads and checks the whole script before it goes resident. A
mistake stops it with the line number and exit code 1, so a batch file can
test for it with `IF ERRORLEVEL 1`:

```text
dosinput: line 4: no such button (left, right, middle)
```

### Script

Each line has a tick and a verb, and `#` starts a comment. A tick is either
absolute or relative to the line before it, written `+N`. Ticks may not go
backwards. Verbs and names may be written in any case.

| Verb | Does |
|---|---|
| `move X Y` | Sets the pointer to (X, Y) and produces a move event there |
| `motion DX DY` | Adds DX, DY mickeys to the driver's motion counters and produces a move event; the pointer stays where it is. Needs the mouse captured, see Motion |
| `down B` / `up B` | Presses or releases button `left`, `right` or `middle` |
| `click B [HOLD]` | Like `down`, then `up` HOLD ticks later (default 2) |
| `key NAME` | Sends a key's make and break codes, e.g. `a`, `enter`, `f1`, `esc` or `space` (the list is at the end of `src/dosinput.asm`) |
| `scan HEX…` | Sends raw scan code bytes (set 1) to the keyboard controller, with or without `0x`, e.g. `scan 1d 2e ae 9d` for Ctrl+C |
| `capture WHAT` | Starts a DOSBox-X capture: `image`, or toggles `video` or `wave` |

A script can be up to 24 KB and hold up to 2000 events. Events on the same
tick run in the order written. A click's release is put in tick order among
the lines after it.

### Motion

Some games never ask where the pointer is. They read how far the mouse has
moved since they last asked, with INT 33h function 0Bh, and move their own
pointer by that. `motion DX DY` is for them; `move` adds nothing to these
counters.

- **Units.** DX and DY are mickeys, -32768 to 32767, with or without a sign:
  `motion -5 +3`. Function 0Bh returns them as written. The driver's
  mickey/pixel ratio and sensitivity (functions 0Fh and 1Ah) do not apply,
  since they only convert host mouse movement into mickeys. Positive DY is
  downwards, as INT 33h counts.
- **Adding up.** The counters add up until the program reads them, as with
  a real mouse. Two motions on the same tick come out as one read of their
  sum, and as one move event.
- **The pointer stays.** The program's handler gets a move event at the
  position the pointer had. Use `move` to place the pointer as well.
- **The mouse must be captured.** DOSBox-X's driver answers function 0Bh
  with 0, 0 unless the mouse is captured. Run DOSBox-X's own `CAPMOUSE /C`
  before `DOSINPUT`:

  ```bat
  CAPMOUSE /C
  DOSINPUT SCRIPT.TXT
  GAME.EXE
  ```

  This works headless too. A script with a `motion` is refused at load
  otherwise:

  ```text
  dosinput: motion needs the mouse captured: CAPMOUSE /C before DOSINPUT
  ```

  The other verbs work the same either way.

### Ticks

**A tick is one call to DOSINPUT's INT 8 handler after installation.** The
previous handler runs first, then DOSINPUT increments its counter and
dispatches due events. Event `T` executes on local tick `T`; tick zero is
installation, not game startup or the first VGA frame.

The ordinary BIOS cadence is about 18.2 calls per second. A timer handler
installed later may reprogram the PIT and chain this handler at a different
rate. Many sound drivers instead run their own handler faster and still
chain the old INT 8 at the BIOS rate. Then DOSINPUT's ticks stay at 18.2 a second although hardware
IRQ 0 comes faster. The trace build below shows which case a program is in.

### Optional timing trace

The ordinary binary contains no trace instructions. A diagnostic build logs
each tick in an inclusive window, plus every scripted event:

```sh
nasm -f bin -Werror -DTRACE_START=990 -DTRACE_END=1080 \
  -o DOSINPUT.COM src/dosinput.asm
```

Enable `[dosbox] bochs debug port e9 = true`. Each `DIT1` log record has seven
eight-digit hexadecimal fields: local tick, BIOS tick at `0040:006C`, emulator
time in 16.16 milliseconds, VGA status at `3DAh`, next event index, packed
argument/kind, and packed Y/X. `FFFFFFFF` in the sixth field marks a tick
sample. Event fields are the raw internal record; X/Y are meaningful only
for movement events. Sampling precedes diagnostic output and injection, so
the clock value is not the exact injection instant. The clock wraps every
65.536 seconds; the parser unwraps adjacent samples less than that far apart.

The trace uses integration register `4` and E9 output, never DOS file calls
inside an interrupt. It preserves integration-device state and does not read
VGA DAC registers or protected-mode game memory. Reading `3DAh` resets the
VGA attribute-controller address flip-flop, as the game's own retrace polls
do. Diagnostic instructions also consume guest CPU time: **trace captures
must be compared with an ordinary-build control**: a palette fade, for
example, can end up one stage apart. The untraced run is the reference.

`tools/dit1.py LOG` decodes the records into one JSON object each.

**Coordinates** are in the mouse driver's own coordinate space: the range the
program set with INT 33h functions 07h and 08h, or the driver's default for
the video mode. In some modes the driver rounds a position. In mode 13h, for
example, it reports x in steps of two.

### Repeatability

The events always arrive on their tick of the emulated clock. Where that
tick falls in the program's own run depends on how DOSBox-X runs the CPU:

| `[cpu]` setting | Same program state on the same tick? |
|---|---|
| `core = normal`, `cycles = fixed N` | Yes. Measured as frame-identical across runs |
| `core = dynamic` or `cycles = max` | No. The emulated CPU's speed follows the host, so the program has done more or less work by a given tick |

For measurements, use `core = normal` with a fixed cycle count.

## How it works

`DOSINPUT.COM` hooks INT 8 and calls the previous handler first. On every
tick it carries out all events that are due, through DOSBox-X's integration
device (I/O ports 28h–2Ah, register `0x00804200`):

- **Mouse buttons and scan codes** are injected into the emulated mouse and
  the 8042 keyboard controller. They come out as ordinary IRQ 12 and IRQ 1
  events.
- **A move** injects a zero-length movement, then sets the position with
  INT 33h function 04h. The driver reads the position only when it delivers
  the event, so the handler sees the move at exactly (X, Y). Without a
  window there is no host cursor, and an injected movement of non-zero
  length would reset the position to 0, 0.
- **A motion** goes into the driver's motion counters through its own saved
  state. The integration device cannot do it: DOSBox-X counts mickeys only
  for movement of a captured host mouse, and headless there is none, so an
  injected movement adds nothing. Instead `DOSINPUT` saves the driver's
  state (INT 33h function 16h), adds DX and DY to the counters in it, and
  restores it (function 17h). Then it produces the move event like `move`
  does, at the position read with function 03h. Where the counters lie in
  the state depends on the DOSBox-X build, so the loader finds them each
  time. It sets unusual mouse ranges, saves the state and looks
  for them; the counters follow. It proves the place by writing test
  counts there and reading them back with function 0Bh. Then it puts the
  driver's state back as it was.
- **Captures** write the screenshot trigger register `0x00C54010`.

**Memory.** Only the timer handler and the parsed events stay resident:
337 bytes of code after the 256-byte PSP, and 10 bytes an event. A script
with a `motion` also keeps a buffer for the driver's state, as large as
function 15h asks (552 bytes in DOSBox-X 2026.10.01). The parser
reads the script into the program's own segment, sorts the events in, and
then copies them down over itself. Finally it frees its environment and
goes resident.

## Tested

- **Automated:** the witness program in real mode, mouse, motion and
  keyboard (`just test`).
- **By hand:** 16- and 32-bit (DOS/4G) games from the mid-1990s. They
  read the scripted position and buttons in their own frame loop, on the
  same frame in every run. In one with a sound driver that runs the timer
  faster, the trace build shows the ticks staying on the BIOS cadence.
- **`capture image`:** writes a screenshot of the running program, tried
  by hand on the witness program. `capture video` and `capture wave` write
  the same register and are not tested yet.

## Limits

- **DOSBox-X only.** The integration device is specific to it.
- **No scroll wheel.** DOSBox-X does not implement wheel injection yet.
- **`motion` is tested only with DOSBox-X's own mouse driver**, and needs
  the mouse captured. If the loader cannot find the counters in the
  driver's state, or cannot read its test counts back, it refuses the
  script.
- **Ticks count from loading `DOSINPUT`.** There is no notion of "after
  the program has started"; leave enough ticks for the program to boot.
- **The tick rate is the program's.** A timer handler that reprograms the
  PIT and chains INT 8 faster makes ticks come faster, as described under
  Ticks.

## License

MIT, see [LICENSE](LICENSE).
