; DOSINPUT.COM - replays a script of mouse, keyboard and capture events into
; a DOS program running under DOSBox-X, timed by the emulated timer.
;
;   DOSINPUT SCRIPT.TXT
;
; Reads and checks the script, checks for DOSBox-X's integration device,
; hooks INT 8 and stays resident with nothing but its handler, the parsed
; events and, for `motion`, a buffer for the mouse driver's state. Every
; chained INT 8 invocation is one tick; due events run in script order.
;
; Script: one event a line, `#` starts a comment. A line is a tick, absolute
; or `+N` after the line before, and a verb:
;
;   move X Y        set the pointer to (X, Y): a move event there
;   motion DX DY    add DX, DY mickeys to the driver's motion counters
;                   (INT 33h function 0Bh) and a move event; needs the
;                   mouse captured (CAPMOUSE /C) before DOSINPUT is loaded
;   down B / up B   press / release button left, right or middle
;   click B [HOLD]  down now, up HOLD ticks later (default 2)
;   key NAME        a key's make and break scan codes
;   scan HEX...     raw scan code bytes (set 1)
;   capture WHAT    DOSBox-X capture: image, video (toggle), wave (toggle)
;
; Build: nasm -f bin -o DOSINPUT.COM dosinput.asm

        cpu     386
        bits    16
        org     0x100

MAX_EVENTS      equ 2000
EVENT_SIZE      equ 10              ; u32 tick, u8 kind, u8 arg, u16 x, u16 y
MAX_TEXT        equ 24576
DEFAULT_HOLD    equ 2
MAX_STATE       equ 2048                ; INT 33h function 15h, largest taken

ID_INDEX        equ 0x28            ; DOSBox-X integration device ports
ID_DATA         equ 0x29
ID_COMMAND      equ 0x2a
REG_IDENTIFY    equ 0x00000000
REG_INJECT      equ 0x00804200      ; keyboard and mouse injection
REG_CAPTURE     equ 0x00C54010      ; screenshot / capture trigger
IDENTIFICATION  equ 0xD05B0740

; Optional diagnostics leave the default COM byte-for-byte unchanged. Trace
; each tick in the inclusive window, plus every injected event. Output goes
; to the emulator's Bochs E9 log, never through DOS inside an interrupt.
%ifdef TRACE_START
%ifndef TRACE_END
%error TRACE_END must accompany TRACE_START
%endif
%if TRACE_START < 1 || TRACE_END < TRACE_START
%error invalid trace window
%endif
%endif

KIND_MOVE       equ 1
KIND_DOWN       equ 2
KIND_UP         equ 3
KIND_SCAN       equ 4
KIND_CAPTURE    equ 5
KIND_MOTION     equ 6

; Mouse ranges the loader sets to find the motion counters in the driver's
; saved state: min x, max x, min y, max y as stored there, as two dwords.
PROBE_X         equ 0x02220111
PROBE_Y         equ 0x02440133
PROBE_DX        equ 1234
PROBE_DY        equ -567

start:
        jmp     init

; ---- resident ------------------------------------------------------------

old8    dd      0
tick    dd      0
next    dw      0
count   dw      0
state   dw      0                       ; the driver state buffer, resident
counters dw     0                       ; offset of mickey x, y (2 dwords) in it

int8:
        pushf
        call    far [cs:old8]
        pushad
        push    ds
        push    cs
        pop     ds
        inc     dword [tick]
%ifdef TRACE_START
        cmp     dword [tick], TRACE_START
        jb      .due
        cmp     dword [tick], TRACE_END
        ja      .due
        push    si
        xor     si, si
        call    trace_sample
        pop     si
%endif
.due:
        mov     ax, [next]
        cmp     ax, [count]
        jae     .done
        mov     bx, EVENT_SIZE
        mul     bx
        mov     si, ax
        add     si, events
        mov     eax, [si]
        cmp     eax, [tick]
        ja      .done
%ifdef TRACE_START
        call    trace_sample
%endif
        inc     word [next]
        mov     al, [si+4]
        movzx   ebx, byte [si+5]
        mov     ecx, REG_INJECT
        cmp     al, KIND_MOVE
        je      .move
        cmp     al, KIND_DOWN
        je      .down
        cmp     al, KIND_UP
        je      .up
        cmp     al, KIND_SCAN
        je      .scan
        cmp     al, KIND_CAPTURE
        je      .capture
        cmp     al, KIND_MOTION
        je      .motion
        jmp     .due
.move:
        ; A zero move queues the event; the driver reads the position only
        ; when it delivers it, so function 04h decides where it lands.
        mov     eax, 0x01000900
        call    write_reg
        push    si
        mov     cx, [si+6]
        mov     dx, [si+8]
        mov     ax, 0x0004
        int     0x33
        pop     si
        jmp     .due
.down:
        lea     eax, [ebx+0x0880]
        call    write_reg
        jmp     .due
.up:
        lea     eax, [ebx+0x0800]
        call    write_reg
        jmp     .due
.scan:
        mov     eax, ebx
        call    write_reg
        jmp     .due
.capture:
        mov     eax, ebx
        mov     ecx, REG_CAPTURE
        call    write_reg
        jmp     .due
.motion:
        ; The driver's counters move only with the host mouse, so they are
        ; written through its own state: save (16h), add, restore (17h).
        push    si
        push    es
        push    cs
        pop     es
        mov     ax, 0x0016
        mov     dx, [state]
        int     0x33
        mov     di, [state]
        add     di, [counters]
        movsx   eax, word [si+6]
        add     [di], eax
        movsx   eax, word [si+8]
        add     [di+4], eax
        mov     ax, 0x0017
        mov     dx, [state]
        int     0x33
        ; Then a move event where the pointer is: the zero move would put
        ; it at 0, 0, and function 04h puts it back before it is delivered.
        mov     ax, 0x0003
        int     0x33
        push    cx
        push    dx
        mov     eax, 0x01000900
        mov     ecx, REG_INJECT
        call    write_reg
        pop     dx
        pop     cx
        mov     ax, 0x0004
        int     0x33
        pop     es
        pop     si
        jmp     .due
.done:
        pop     ds
        popad
        iret

; Writes eax to integration device register ecx.
write_reg:
        push    eax
        mov     dx, ID_COMMAND
        xor     al, al
        out     dx, al
        mov     dx, ID_INDEX
        mov     eax, ecx
        out     dx, eax
        pop     eax
        mov     dx, ID_DATA
        out     dx, eax
        ret

%ifdef TRACE_START
; DIT1 records: tick, BIOS tick, emulator ms in 16.16, VGA 3DA status,
; next event index, packed argument:kind (FFFFFFFF for a tick), packed y:x.
; All seven fields are eight hexadecimal digits. SI=0 marks a tick sample;
; otherwise SI points to the event immediately before its injection.
; Reading DAC ports here could interrupt a palette write, so do not do it.
trace_sample:
        pushfd
        pushad
        push    es
        mov     dx, ID_COMMAND
        mov     al, 0x20                ; preserve integration device state
        out     dx, al
        xor     al, al                  ; reset transfer latches
        out     dx, al
        mov     dx, ID_INDEX
        mov     eax, 4                  ; DOSBOX_ID_REG_READ_EMTIME
        out     dx, eax
        mov     dx, ID_DATA
        in      eax, dx
        mov     edi, eax
        mov     dx, ID_COMMAND
        mov     al, 0x21
        out     dx, al
        mov     ax, 0x40
        mov     es, ax
        mov     ebp, [es:0x6c]
        mov     dx, 0x3da
        in      al, dx
        movzx   ebx, al
        mov     dx, 0xe9
        mov     al, 'D'
        out     dx, al
        mov     al, 'I'
        out     dx, al
        mov     al, 'T'
        out     dx, al
        mov     al, '1'
        out     dx, al
        mov     eax, [tick]
        call    trace_hex
        mov     eax, ebp
        call    trace_hex
        mov     eax, edi
        call    trace_hex
        mov     eax, ebx
        call    trace_hex
        movzx   eax, word [next]
        call    trace_hex
        mov     eax, 0xffffffff
        test    si, si
        jz      .kind
        movzx   eax, word [si+4]
.kind:
        call    trace_hex
        xor     eax, eax
        test    si, si
        jz      .position
        mov     eax, [si+6]
.position:
        call    trace_hex
        mov     al, 10
        out     dx, al
        pop     es
        popad
        popfd
        ret

trace_hex:
        push    eax
        mov     al, ' '
        out     dx, al
        pop     eax
        mov     ecx, 8
.digit:
        rol     eax, 4
        push    eax
        and     al, 15
        add     al, '0'
        cmp     al, '9'
        jbe     .emit
        add     al, 'A'-'9'-1
.emit:
        out     dx, al
        pop     eax
        loop    .digit
        ret
%endif

; Moves the parsed events down over the loader and goes resident. Entered by
; jmp with ax = event count and bp = the size of the driver state buffer to
; keep after them (0 for none); lives here because the copy overwrites init.
finish:
        cli
        mov     bx, ax
        mov     cx, EVENT_SIZE
        mul     cx
        mov     cx, ax
        mov     si, staging
        mov     di, events
        cld
        rep     movsb
        mov     [count], bx
        mov     [state], di
        add     di, bp
        sti
        lea     dx, [di+15]
        shr     dx, 4
        mov     ax, 0x3100
        int     0x21

events:                                 ; the parsed events end up here

; ---- loader: runs once, then is overwritten by the events ---------------

init:
        cld
        ; Past the end of the file memory holds whatever was there before.
        mov     di, line_no
        mov     cx, text-line_no
        xor     al, al
        rep     stosb
        ; The script name is the first word of the command tail.
        mov     si, 0x81
.skip:
        lodsb
        cmp     al, ' '
        je      .skip
        cmp     al, 9
        je      .skip
        cmp     al, 13
        je      usage
        lea     dx, [si-1]
.name:
        lodsb
        cmp     al, ' '
        ja      .name
        mov     byte [si-1], 0

        mov     ax, 0x3d00
        int     0x21
        jc      cannot_read
        mov     bx, ax
        mov     ah, 0x3f
        mov     cx, MAX_TEXT+1
        mov     dx, text
        int     0x21
        jc      cannot_read
        cmp     ax, MAX_TEXT
        ja      too_long
        mov     di, ax
        mov     byte [text+di], 0
        mov     ah, 0x3e
        int     0x21

        call    parse

        ; DOSBox-X's integration device ([cpu] integration device = true).
        mov     dx, ID_COMMAND
        xor     al, al
        out     dx, al
        mov     dx, ID_INDEX
        mov     eax, REG_IDENTIFY
        out     dx, eax
        mov     dx, ID_DATA
        in      eax, dx
        cmp     eax, IDENTIFICATION
        jne     no_device

        xor     bp, bp
        cmp     byte [uses_motion], 0
        je      .hook
        call    find_counters
        mov     bp, [state_size]
.hook:
        mov     ax, 0x3508
        int     0x21
        mov     [old8], bx
        mov     [old8+2], es
        mov     ax, 0x2508
        mov     dx, int8
        int     0x21

        mov     dx, msg_prefix
        call    print
        mov     ax, [parsed]
        call    print_decimal
        mov     dx, msg_resident
        call    print

        ; The environment block is not needed resident.
        mov     es, [0x2c]
        mov     ah, 0x49
        int     0x21
        push    cs
        pop     es

        mov     ax, [parsed]
        jmp     finish

; Finds the motion counters in the driver's saved state, for `motion`: sets
; ranges no driver would have, saves the state and looks for them; the
; counters follow 12 bytes on. Writing test counts there and reading them
; back with function 0Bh proves it. The driver's state is put back as it
; was. Sets counters and state_size, or fails.
find_counters:
        push    cs
        pop     es
        xor     bx, bx
        mov     ax, 0x0015
        int     0x33
        cmp     bx, 32
        jb      no_state
        cmp     bx, MAX_STATE
        ja      no_state
        mov     [state_size], bx
        mov     ax, 0x0016
        mov     dx, saved_state
        int     0x33
        mov     ax, 0x0007
        mov     cx, PROBE_X & 0xffff
        mov     dx, PROBE_X >> 16
        int     0x33
        mov     ax, 0x0008
        mov     cx, PROBE_Y & 0xffff
        mov     dx, PROBE_Y >> 16
        int     0x33
        mov     ax, 0x0016
        mov     dx, probe_state
        int     0x33
        mov     si, probe_state
        mov     cx, [state_size]
        sub     cx, 12+8-1
.find:
        cmp     dword [si], PROBE_X
        jne     .next
        cmp     dword [si+4], PROBE_Y
        je      .found
.next:
        inc     si
        loop    .find
        mov     dx, e_no_counters
        jmp     .put_back
.found:
        mov     ax, si
        sub     ax, probe_state-12
        mov     [counters], ax
        mov     dword [si+12], PROBE_DX
        mov     dword [si+16], PROBE_DY
        mov     ax, 0x0017
        mov     dx, probe_state
        int     0x33
        mov     ax, 0x000b
        int     0x33
        mov     bx, dx
        xor     dx, dx
        cmp     cx, PROBE_DX
        jne     .wrong
        cmp     bx, PROBE_DY & 0xffff
        je      .put_back
.wrong:
        mov     dx, e_no_counters
        or      cx, bx
        jnz     .put_back
        mov     dx, e_not_captured     ; function 0Bh answers 0 unless captured
.put_back:
        push    dx
        mov     ax, 0x0017
        mov     dx, saved_state
        int     0x33
        pop     dx
        test    dx, dx
        jnz     fail_plain
        ret

; ---- the script ----------------------------------------------------------

parse:
        mov     si, text
.line:
        inc     word [line_no]
        call    skip_blank
        call    at_end_of_line
        je      .next
        xor     bl, bl
        cmp     byte [si], '+'
        jne     .absolute
        inc     si
        mov     bl, 1
.absolute:
        call    read_decimal
        jc      err_tick
        test    bl, bl
        jz      .not_relative
        add     eax, [cur_tick]
        jc      err_number
        jmp     .tick_ok
.not_relative:
        cmp     eax, [cur_tick]
        jb      err_backwards
.tick_ok:
        mov     [cur_tick], eax

        call    read_word
        jc      err_verb
        mov     bx, verbs
        call    lookup
        jc      err_verb
        movzx   bx, al
        add     bx, bx
        call    [verb_handlers+bx]

        call    skip_blank
        call    at_end_of_line
        jne     err_trailing
.next:
        call    skip_line
        cmp     byte [si], 0
        je      .end
        cmp     byte [si], 0x1a
        jne     .line
.end:
        ret

verb_move:
        call    read_decimal
        jc      err_number
        cmp     eax, 0xffff
        ja      err_coordinate
        push    ax                      ; read_decimal takes cx
        call    read_decimal
        pop     cx
        jc      err_number
        cmp     eax, 0xffff
        ja      err_coordinate
        mov     dx, ax
        mov     bl, KIND_MOVE
        xor     bh, bh
        mov     eax, [cur_tick]
        jmp     emit

verb_motion:
        call    read_signed
        push    ax
        call    read_signed
        pop     cx
        mov     dx, ax
        mov     byte [uses_motion], 1
        mov     bl, KIND_MOTION
        xor     bh, bh
        mov     eax, [cur_tick]
        jmp     emit

verb_down:
        mov     bl, KIND_DOWN
        jmp     verb_button
verb_up:
        mov     bl, KIND_UP
verb_button:
        push    bx
        call    read_button
        pop     bx
        mov     bh, al
        mov     eax, [cur_tick]
        jmp     emit

verb_click:
        call    read_button
        mov     [button], al
        mov     dword [hold], DEFAULT_HOLD
        call    skip_blank
        call    at_end_of_line
        je      .emit
        call    read_decimal
        jc      err_number
        test    eax, eax
        jz      err_hold
        mov     [hold], eax
.emit:
        mov     bl, KIND_DOWN
        mov     bh, [button]
        mov     eax, [cur_tick]
        call    emit
        mov     bl, KIND_UP
        mov     bh, [button]
        mov     eax, [cur_tick]
        add     eax, [hold]
        jc      err_number
        jmp     emit

verb_key:
        call    read_word
        jc      err_key
        mov     bx, keys
        call    lookup
        jc      err_key
        mov     [button], al
        mov     bl, KIND_SCAN
        mov     bh, al
        mov     eax, [cur_tick]
        call    emit
        mov     bl, KIND_SCAN
        mov     bh, [button]
        or      bh, 0x80
        mov     eax, [cur_tick]
        jmp     emit

verb_scan:
        call    read_hex
        jc      err_scan
.code:
        cmp     eax, 0xff
        ja      err_scan
        mov     bl, KIND_SCAN
        mov     bh, al
        mov     eax, [cur_tick]
        call    emit
        call    skip_blank
        call    at_end_of_line
        je      .done
        call    read_hex
        jc      err_scan
        jmp     .code
.done:
        ret

verb_capture:
        call    read_word
        jc      err_capture
        mov     bx, captures
        call    lookup
        jc      err_capture
        mov     bl, KIND_CAPTURE
        mov     bh, al
        mov     eax, [cur_tick]
        jmp     emit

; al = button number of the next word.
read_button:
        call    read_word
        jc      err_button
        mov     bx, buttons
        call    lookup
        jc      err_button
        ret

; Adds the event (eax tick, bl kind, bh arg, cx x, dx y) to the staging
; table, after every event with the same or an earlier tick: a click's
; release can come due after events written below it.
emit:
        push    si
        mov     [new_event], eax
        mov     [new_event+4], bx
        mov     [new_event+6], cx
        mov     [new_event+8], dx
        mov     ax, [parsed]
        cmp     ax, MAX_EVENTS
        jae     err_too_many
        mov     bx, ax                  ; bx = insertion index
.find:
        test    bx, bx
        jz      .found
        mov     ax, bx
        dec     ax
        mov     cx, EVENT_SIZE
        mul     cx
        mov     si, ax
        mov     eax, [staging+si]
        cmp     eax, [new_event]
        jbe     .found
        dec     bx
        jmp     .find
.found:
        ; Move [bx, parsed) up by one event, from the top down.
        mov     ax, [parsed]
        sub     ax, bx
        mov     cx, EVENT_SIZE
        mul     cx
        mov     cx, ax
        mov     ax, [parsed]
        mov     dx, EVENT_SIZE
        mul     dx
        mov     si, ax
        add     si, staging-1
        lea     di, [si+EVENT_SIZE]
        std
        rep     movsb
        cld
        mov     ax, bx
        mov     cx, EVENT_SIZE
        mul     cx
        mov     di, ax
        add     di, staging
        mov     si, new_event
        mov     cx, EVENT_SIZE
        rep     movsb
        inc     word [parsed]
        pop     si
        ret

skip_blank:
        cmp     byte [si], ' '
        je      .more
        cmp     byte [si], 9
        jne     .done
.more:
        inc     si
        jmp     skip_blank
.done:
        ret

; ZF set when si stands at the end of the line's content.
at_end_of_line:
        mov     al, [si]
        cmp     al, 13
        je      .yes
        cmp     al, 10
        je      .yes
        cmp     al, '#'
        je      .yes
        cmp     al, 0x1a
        je      .yes
        test    al, al
.yes:
        ret

skip_line:
        mov     al, [si]
        test    al, al
        jz      .done
        cmp     al, 0x1a
        je      .done
        inc     si
        cmp     al, 10
        jne     skip_line
.done:
        ret

; The next word, lower-cased into word_buf as a counted string. CF if none.
read_word:
        call    skip_blank
        mov     di, word_buf+1
        xor     cx, cx
.char:
        mov     al, [si]
        cmp     al, 'A'
        jb      .digit
        cmp     al, 'Z'
        jbe     .upper
        cmp     al, 'a'
        jb      .end
        cmp     al, 'z'
        ja      .end
        jmp     .take
.upper:
        or      al, 0x20
        jmp     .take
.digit:
        cmp     al, '0'
        jb      .end
        cmp     al, '9'
        ja      .end
.take:
        cmp     cx, 15
        jae     .long
        stosb
        inc     cx
.long:
        inc     si
        jmp     .char
.end:
        mov     [word_buf], cl
        cmp     cx, 1                   ; CF when no character was taken
        ret

; Looks word_buf up in the table at bx (counted name, value byte; a zero
; length ends it). al = value; CF if absent.
lookup:
        push    si
.entry:
        movzx   cx, byte [bx]
        jcxz    .absent
        cmp     cl, [word_buf]
        jne     .skip
        lea     si, [bx+1]
        mov     di, word_buf+1
        push    cx
        repe    cmpsb
        pop     cx
        je      .found
.skip:
        add     bx, cx
        add     bx, 2
        jmp     .entry
.found:
        add     bx, cx
        mov     al, [bx+1]
        pop     si
        clc
        ret
.absent:
        pop     si
        stc
        ret

; eax = the next decimal number. CF if there is none or it overflows.
read_decimal:
        call    skip_blank
        xor     eax, eax
        mov     cl, [si]
        sub     cl, '0'
        cmp     cl, 9
        ja      .none
.digit:
        movzx   ecx, byte [si]
        sub     cl, '0'
        cmp     cl, 9
        ja      .done
        mov     edx, 10
        mul     edx
        jc      .none
        add     eax, ecx
        jc      .none
        inc     si
        jmp     .digit
.done:
        call    number_ends
        ret
.none:
        stc
        ret

; ax = the next signed decimal, -32768 to 32767, with an optional sign
; right before the digits. Fails the line otherwise.
read_signed:
        call    skip_blank
        xor     bl, bl
        cmp     byte [si], '+'
        je      .sign
        cmp     byte [si], '-'
        jne     .digits
        inc     bl
.sign:
        inc     si
        mov     al, [si]
        sub     al, '0'
        cmp     al, 9
        ja      err_number
.digits:
        push    bx
        call    read_decimal
        pop     bx
        jc      err_number
        test    bl, bl
        jnz     .negative
        cmp     eax, 0x7fff
        ja      err_motion
        ret
.negative:
        cmp     eax, 0x8000
        ja      err_motion
        neg     ax
        ret

; eax = the next hex number, with or without 0x. CF if none.
read_hex:
        call    skip_blank
        cmp     word [si], '0x'
        jne     .start
        add     si, 2
.start:
        xor     eax, eax
        xor     dx, dx                  ; digits taken
.digit:
        movzx   ecx, byte [si]
        or      cl, 0x20
        sub     cl, '0'
        cmp     cl, 9
        jbe     .take
        sub     cl, 'a'-'0'-10
        cmp     cl, 10
        jb      .none_or_end
        cmp     cl, 15
        ja      .none_or_end
.take:
        test    eax, 0xf0000000
        jnz     .bad
        shl     eax, 4
        add     eax, ecx
        inc     dx
        inc     si
        jmp     .digit
.none_or_end:
        test    dx, dx
        jz      .bad
        call    number_ends
        ret
.bad:
        stc
        ret

; CF unless the number is followed by a blank or the end of the line.
number_ends:
        push    eax
        mov     al, [si]
        cmp     al, ' '
        je      .ok
        cmp     al, 9
        je      .ok
        call    at_end_of_line
        je      .ok
        pop     eax
        stc
        ret
.ok:
        pop     eax
        clc
        ret

; ---- errors --------------------------------------------------------------

err_tick:       mov dx, e_tick
                jmp line_error
err_number:     mov dx, e_number
                jmp line_error
err_backwards:  mov dx, e_backwards
                jmp line_error
err_verb:       mov dx, e_verb
                jmp line_error
err_trailing:   mov dx, e_trailing
                jmp line_error
err_coordinate: mov dx, e_coordinate
                jmp line_error
err_button:     mov dx, e_button
                jmp line_error
err_hold:       mov dx, e_hold
                jmp line_error
err_key:        mov dx, e_key
                jmp line_error
err_scan:       mov dx, e_scan
                jmp line_error
err_capture:    mov dx, e_capture
                jmp line_error
err_motion:     mov dx, e_motion
                jmp line_error
err_too_many:   mov dx, e_too_many
line_error:
        push    dx
        mov     dx, msg_line
        call    print
        mov     ax, [line_no]
        call    print_decimal
        mov     dx, msg_colon
        call    print
        pop     dx
        jmp     fail

usage:          mov dx, e_usage
                jmp fail_plain
cannot_read:    mov dx, e_cannot_read
                jmp fail_plain
too_long:       mov dx, e_too_long
                jmp fail_plain
no_state:       mov dx, e_no_counters
                jmp fail_plain
no_device:      mov dx, e_no_device
fail_plain:
        push    dx
        mov     dx, msg_prefix
        call    print
        pop     dx
fail:
        call    print
        mov     ax, 0x4c01
        int     0x21

print:
        mov     ah, 0x09
        int     0x21
        ret

; Prints ax in decimal.
print_decimal:
        mov     bx, 10
        xor     cx, cx
.divide:
        xor     dx, dx
        div     bx
        push    dx
        inc     cx
        test    ax, ax
        jnz     .divide
.digit:
        pop     dx
        add     dl, '0'
        mov     ah, 0x02
        int     0x21
        loop    .digit
        ret

; ---- tables --------------------------------------------------------------

%macro name 2
        db      %strlen(%1), %1, %2
%endmacro

verbs:
        name    "move", 0
        name    "down", 1
        name    "up", 2
        name    "click", 3
        name    "key", 4
        name    "scan", 5
        name    "capture", 6
        name    "motion", 7
        db      0
verb_handlers:
        dw      verb_move, verb_down, verb_up, verb_click, verb_key, verb_scan, verb_capture
        dw      verb_motion

buttons:
        name    "left", 0
        name    "right", 1
        name    "middle", 2
        db      0

captures:
        name    "image", 1
        name    "video", 2
        name    "wave", 4
        db      0

; Scan code set 1 make codes; the break code is the make code | 0x80.
keys:
        name    "esc", 0x01
        name    "1", 0x02
        name    "2", 0x03
        name    "3", 0x04
        name    "4", 0x05
        name    "5", 0x06
        name    "6", 0x07
        name    "7", 0x08
        name    "8", 0x09
        name    "9", 0x0a
        name    "0", 0x0b
        name    "minus", 0x0c
        name    "equals", 0x0d
        name    "backspace", 0x0e
        name    "tab", 0x0f
        name    "q", 0x10
        name    "w", 0x11
        name    "e", 0x12
        name    "r", 0x13
        name    "t", 0x14
        name    "y", 0x15
        name    "u", 0x16
        name    "i", 0x17
        name    "o", 0x18
        name    "p", 0x19
        name    "enter", 0x1c
        name    "ctrl", 0x1d
        name    "a", 0x1e
        name    "s", 0x1f
        name    "d", 0x20
        name    "f", 0x21
        name    "g", 0x22
        name    "h", 0x23
        name    "j", 0x24
        name    "k", 0x25
        name    "l", 0x26
        name    "lshift", 0x2a
        name    "z", 0x2c
        name    "x", 0x2d
        name    "c", 0x2e
        name    "v", 0x2f
        name    "b", 0x30
        name    "n", 0x31
        name    "m", 0x32
        name    "rshift", 0x36
        name    "alt", 0x38
        name    "space", 0x39
        name    "f1", 0x3b
        name    "f2", 0x3c
        name    "f3", 0x3d
        name    "f4", 0x3e
        name    "f5", 0x3f
        name    "f6", 0x40
        name    "f7", 0x41
        name    "f8", 0x42
        name    "f9", 0x43
        name    "f10", 0x44
        name    "up", 0x48
        name    "left", 0x4b
        name    "right", 0x4d
        name    "down", 0x50
        db      0

; ---- messages ------------------------------------------------------------

msg_prefix      db "dosinput: $"
msg_resident    db " events, resident", 13, 10, "$"
msg_line        db "dosinput: line $"
msg_colon       db ": $"
e_usage         db "usage: DOSINPUT SCRIPT.TXT", 13, 10, "$"
e_cannot_read   db "cannot read the script", 13, 10, "$"
e_too_long      db "the script is longer than 24576 bytes", 13, 10, "$"
e_no_device     db "no DOSBox-X integration device (set [cpu] integration device = true)", 13, 10, "$"
e_tick          db "a line starts with a tick, a number or +number", 13, 10, "$"
e_number        db "not a number, or too large", 13, 10, "$"
e_backwards     db "the tick is before the line above", 13, 10, "$"
e_verb          db "no such verb (move, motion, down, up, click, key, scan, capture)", 13, 10, "$"
e_trailing      db "unexpected text after the event", 13, 10, "$"
e_coordinate    db "a coordinate is 0 to 65535", 13, 10, "$"
e_button        db "no such button (left, right, middle)", 13, 10, "$"
e_hold          db "a click is held at least one tick", 13, 10, "$"
e_key           db "no such key name; scan takes raw codes", 13, 10, "$"
e_scan          db "a scan code is one hex byte", 13, 10, "$"
e_capture       db "no such capture (image, video, wave)", 13, 10, "$"
e_too_many      db "more than 2000 events", 13, 10, "$"
e_motion        db "a motion is -32768 to 32767 mickeys", 13, 10, "$"
e_not_captured  db "motion needs the mouse captured: CAPMOUSE /C before DOSINPUT", 13, 10, "$"
e_no_counters   db "cannot find the mouse driver's motion counters", 13, 10, "$"

; ---- loader data, past the end of the file -------------------------------

        section .bss
line_no         resw 1
cur_tick        resd 1
parsed          resw 1
hold            resd 1
button          resb 1
uses_motion     resb 1
state_size      resw 1
word_buf        resb 16
new_event       resb EVENT_SIZE
text            resb MAX_TEXT+1
staging         resb MAX_EVENTS*EVENT_SIZE
saved_state     resb MAX_STATE
probe_state     resb MAX_STATE
loader_end:

