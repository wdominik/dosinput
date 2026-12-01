; EVLOG.COM - the test's witness. Registers a mouse handler with INT 33h
; function 0Ch (mask 1Fh, every event) the way games do, reads the motion
; counters with function 0Bh and keys through INT 16h after every interrupt,
; and after DURATION ticks writes what it saw to LOG.BIN:
;
;   u16 count, then count records of six u16:
;   'M', event mask, buttons, x, y, BIOS tick     (from the mouse handler)
;   'R', mickeys x, mickeys y, 0, 0, BIOS tick    (function 0Bh, when not 0, 0)
;   'K', INT 16h key word, 0, 0, 0, BIOS tick     (from the keyboard)
;
; Build: nasm -f bin -o EVLOG.COM evlog.asm

        cpu     386
        bits    16
        org     0x100

DURATION        equ 80
MAX_RECORDS     equ 64
BIOS_TICKS      equ 0x6c                ; in segment 0x40

start:
        mov     ax, 0x0013
        int     0x10
        xor     ax, ax
        int     0x33
        mov     ax, 0x0007              ; x range 0..639
        xor     cx, cx
        mov     dx, 639
        int     0x33
        mov     ax, 0x0008              ; y range 0..199
        xor     cx, cx
        mov     dx, 199
        int     0x33
        push    cs
        pop     es
        mov     ax, 0x000c
        mov     cx, 0x1f
        mov     dx, handler
        int     0x33

        push    0x40
        pop     es
        mov     ax, [es:BIOS_TICKS]
        add     ax, DURATION
        mov     [until], ax
.wait:
        sti
        hlt
        mov     ax, 0x000b
        int     0x33
        mov     bx, cx
        or      cx, dx
        jz      .no_motion
        mov     cx, dx
        mov     ax, 'R'
        xor     dx, dx
        xor     si, si
        call    record
.no_motion:
        mov     ah, 0x01
        int     0x16
        jz      .no_key
        xor     ah, ah
        int     0x16
        mov     bx, ax
        mov     ax, 'K'
        xor     cx, cx
        xor     dx, dx
        xor     si, si
        call    record
.no_key:
        mov     ax, [es:BIOS_TICKS]
        cmp     ax, [until]
        jb      .wait

        xor     ax, ax                  ; removes the handler
        int     0x33
        mov     ax, 0x0003
        int     0x10
        mov     ah, 0x3c
        xor     cx, cx
        mov     dx, log_name
        int     0x21
        jc      .fail
        mov     bx, ax
        mov     ax, [count]
        mov     cx, 12
        mul     cx
        add     ax, 2
        mov     cx, ax
        mov     ah, 0x40
        mov     dx, count
        int     0x21
        mov     ah, 0x3e
        int     0x21
        mov     ax, 0x4c00
        int     0x21
.fail:
        mov     ax, 0x4c01
        int     0x21

; Mouse handler: ax mask, bx buttons, cx x, dx y. Called far, any ds.
handler:
        push    ds
        push    si
        push    cs
        pop     ds
        mov     si, dx
        mov     dx, cx
        mov     cx, bx
        mov     bx, ax
        mov     ax, 'M'
        call    record
        pop     si
        pop     ds
        retf

; Appends (ax, bx, cx, dx, si, BIOS tick); ds = cs.
record:
        push    di
        push    es
        mov     di, [count]
        cmp     di, MAX_RECORDS
        jae     .full
        push    ax
        push    dx
        mov     ax, di
        mov     dx, 12
        mul     dx
        mov     di, ax
        add     di, records
        pop     dx
        pop     ax
        mov     [di], ax
        mov     [di+2], bx
        mov     [di+4], cx
        mov     [di+6], dx
        mov     [di+8], si
        push    0x40
        pop     es
        mov     ax, [es:BIOS_TICKS]
        mov     [di+10], ax
        inc     word [count]
.full:
        pop     es
        pop     di
        ret

log_name        db "LOG.BIN", 0
until           dw 0
count           dw 0
records:
