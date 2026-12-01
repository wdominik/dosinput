# Changelog

All notable changes to this project are documented here. The format
follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the
project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- **`DOSINPUT.COM` replays a plain-text script into a DOS program under
  DOSBox-X**, timed by the emulated timer: pointer moves, mouse buttons and
  clicks, keys by name or raw scan code, and captures. They go through the
  integration device and the mouse driver. The script is read and checked
  in the guest; a mistake stops it with the line number and exit code 1.
- **`motion DX DY` adds mickeys to the mouse driver's motion counters**,
  for programs that read the mouse only relatively (INT 33h function 0Bh).
  Function 0Bh returns them exactly, and the program's handler gets a move
  event where the pointer is. It goes through the driver's saved state
  (functions 16h and 17h), whose layout the loader finds and checks on each
  load, and needs the mouse captured with `CAPMOUSE /C`.
- **`just test` runs it end to end**: a scripted replay into a witness
  program, twice, held to every event's position, buttons and tick spacing
  and to the other run; the same for motions, held to what function 0Bh
  returns; broken scripts, each refused with its message; and the refusal
  without the integration device.
- **A trace build logs the timer from inside the guest.** Assembled with
  `-DTRACE_START=N -DTRACE_END=M`, `DOSINPUT.COM` writes one `DIT1` record
  per tick in that window and one per scripted event to the Bochs E9 port:
  local and BIOS tick, emulator time, VGA status and the event.
  `tools/dit1.py` decodes them, and `just test` holds a traced replay to
  the BIOS counter and the standard PIT cadence. The default build stays
  byte for byte the same.

### Changed

- **A tick is defined as one call of DOSINPUT's INT 8 handler**, not as one
  hardware IRQ 0. A sound driver that runs the timer faster but chains the
  old INT 8 at the BIOS rate leaves the tick rate at 18.2 a second.
