;=====================================================================
;  Jixiang Language (集象) — Row-based Compiler Runtime / Benchmark
;  Target    : Windows x64 (Win64 ABI), PE64 console image
;  Assembler : FASM 1.73.x, zero include dependencies
;  Build     : fasm jixiang64.asm jixiang64.exe
;  Run       : jixiang64.exe [-n ROWS] [-t THREADS] [-r ROUNDS]
;
;  ------------------------------------------------------------------
;  1) ROW MODEL - 64-byte aligned rows, no object headers, no vtables
;       +0   Field0    8B   versioned:  F0 = i + GOLDEN * Version
;       +8   Field1    8B   invariant:  3i + 1
;       +16  Field2    8B   invariant:  5i + 7
;       +24  Field3    8B   invariant:  7i + 11
;       +32  Version   8B   +1 per save, history never rewritten
;       +40  Reserved  24B  must stay zero (verified)
;     Row index: RowIndex = (row_ptr - base) >> 6.  Jumps use indexes.
;
;  2) VERSION JOURNAL - append-only, 32B per record, physically apart
;       +0 RowIndex   +8 Version   +16 Field0 snapshot   +24 digest
;     Fallback A: reverse-scan the journal for (index, version) -> restore
;     Fallback B: GOLDEN is odd, so Gen = (F0 - i) * GOLDEN^-1 mod 2^64
;                 recovers the generation count even if the journal is lost
;     "Multiple fallback": version numbers grow by 1 each save, so the
;     generation is recoverable from the row itself (pure arithmetic).
;
;  3) MAIN LOOP SHADOW - single RSI pointer, strictly forward, no random
;     jumps. Save points are decided by absolute row index only, so one
;     core and N cores produce bit-identical state.
;     Checkpoint: (next_row, xor_acc, add_acc, saves) -> .jxstate (64B)
;
;  4) MULTI-CORE SHARDING - CreateThread + SetThreadAffinityMask on one
;     logical CPU per physical core, split on 64B row boundaries, each
;     shard owns its output slice and journal segment (no shared writes),
;     prefetcht0 pulls the cache line 8 rows ahead.
;
;  5) TIMING - RDTSC (invariant TSC cycles) plus QPC (wall clock); the
;     TSC frequency is calibrated at startup against QPC.
;
;  NOTE: L1/L2 hit rate and branch-prediction rate cannot be measured
;  from user mode without ETW or a kernel driver. This program does not
;  invent those numbers; see README for how to obtain them (perf/ETW).
;=====================================================================

format PE64 CONSOLE
entry start

;------------------------- layout -------------------------
ROW_SIZE    = 64
ROW_F0      = 0
ROW_F1      = 8
ROW_F2      = 16
ROW_F3      = 24
ROW_VER     = 32
ROW_RESV    = 40

JRN_SIZE    = 32
JRN_ROW     = 0
JRN_VER     = 8
JRN_F0      = 16
JRN_MARK    = 24

SAVE_PERIOD = 8                     ; one version save per 8 rows
SHARD_QUANTUM = 1024                ; shard granularity in rows
WEIGHT_P    = 3                     ; share weight of a P core
WEIGHT_E    = 2                     ; share weight of an E core
MAX_ROWS    = 1 SHL 20              ; 1,048,576 rows
MAX_WORKERS = 8
DEFAULT_ROWS = 1 SHL 20
DEFAULT_ROUNDS = 3

; worker context
W_START     = 0
W_COUNT     = 8
W_OUT       = 16
W_JRN       = 24
W_XOR       = 32
W_ADD       = 40
W_JRNEND    = 48
W_SAVES     = 56
W_TSC0      = 64
W_TSC1      = 72
W_EVT       = 80
W_MASK      = 88
W_QUIT      = 96
W_READY     = 104
W_MODE      = 112
W_EFF       = 128
W_CPU       = 120
WORKER_SIZE = 192

STD_OUTPUT_HANDLE = -11
GENERIC_WRITE_    = 40000000h
GENERIC_READ_     = 80000000h
CREATE_ALWAYS_    = 2
OPEN_EXISTING_    = 3
FILE_ATTR_NORMAL  = 80h
INVALID_HANDLE    = -1

GOLDEN      = 09E3779B97F4A7C15h     ; floor(2^64 / phi)
GINV        = 0F1DE83E19937733Dh     ; GOLDEN^-1 mod 2^64
K_MIX1      = 1F123BB5h
K_MIX2      = 027220A95h
STATE_MAGIC = 4A58535441544531h     ; "1XATSTXJ"

section '.text' code readable executable

;=====================================================================
;  entry
;=====================================================================
start:
        and     rsp, -16
        sub     rsp, 0x40

        mov     ecx, 65001
        call    [k_SetConsoleOutputCP]
        mov     ecx, STD_OUTPUT_HANDLE
        call    [k_GetStdHandle]
        mov     [g_stdout], rax

        lea     rcx, [g_qpc_freq]
        call    [k_QueryPerformanceFrequency]
        call    jx_calib_tsc
        call    jx_topology

        call    [k_GetCommandLineA]
        mov     rcx, rax
        call    jx_parse_args

        ; ---- row count ----
        mov     rax, [g_arg_rows]
        test    rax, rax
        jnz     .r_given
        mov     eax, DEFAULT_ROWS
.r_given:
        cmp     rax, 8192
        jae     .r_min
        mov     eax, 8192
.r_min:
        cmp     rax, MAX_ROWS
        jbe     .r_max
        mov     eax, MAX_ROWS
.r_max:
        mov     [g_rows_n], rax

        ; ---- rounds ----
        mov     rax, [g_arg_rounds]
        test    rax, rax
        jnz     .o_given
        mov     eax, DEFAULT_ROUNDS
.o_given:
        cmp     rax, 1
        jae     .o_min
        mov     eax, 1
.o_min:
        cmp     rax, 32
        jbe     .o_ok
        mov     eax, 32
.o_ok:
        mov     [g_rounds], rax

        ; ---- thread count ----
        mov     rax, [g_arg_threads]
        test    rax, rax
        jnz     .t_given
        mov     rax, [g_ncores]
        test    rax, rax
        jnz     .t_given
        mov     eax, 1
.t_given:
        cmp     rax, 1
        jae     .t_min
        mov     eax, 1
.t_min:
        mov     rcx, [g_ncores]
        test    rcx, rcx
        jz      .t_cap
        cmp     rax, rcx
        jbe     .t_cap
        mov     rax, rcx
.t_cap:
        cmp     rax, MAX_WORKERS
        jbe     .t_ok
        mov     eax, MAX_WORKERS
.t_ok:
        mov     [g_nthreads], rax

        ; ---- buffers ----
        mov     rcx, [g_rows_n]
        shl     rcx, 6                  ; rows * 64
        call    jx_alloc
        test    rax, rax
        jz      .oom
        mov     [g_rows], rax

        mov     rcx, [g_rows_n]
        shl     rcx, 3                  ; rows * 8
        add     rcx, 4096
        call    jx_alloc
        test    rax, rax
        jz      .oom
        mov     [g_out], rax

        mov     rcx, [g_rows_n]
        shl     rcx, 5                  ; rows * 32
        add     rcx, 4096
        call    jx_alloc
        test    rax, rax
        jz      .oom
        mov     [g_jrn], rax

        mov     ecx, 262144             ; scratch (staging for saves)
        call    jx_alloc
        test    rax, rax
        jz      .oom
        mov     [g_scratch], rax

        ; one private journal segment per worker, large enough for the
        ; whole row range (weights may give any single shard more rows)
        mov     rax, [g_rows_n]
        shr     rax, 3                  ; at most rows/8 save records
        inc     rax
        shl     rax, 5
        add     rax, 64                 ; 64B padded
        mov     [g_jrn_seg], rax

        ; ---- memory footprint ----
        mov     rax, [g_rows_n]
        shl     rax, 6
        mov     rcx, [g_rows_n]
        shl     rcx, 3
        add     rax, rcx
        mov     rcx, [g_jrn_seg]
        imul    rcx, [g_nthreads]
        add     rax, rcx
        add     rax, 4096+4096+262144+4096
        mov     [g_mem], rax

        xor     ecx, ecx
        mov     edx, 1                  ; manual reset
        mov     r8d, 0
        xor     r9d, r9d
        call    [k_CreateEventW]
        mov     [g_done_evt], rax

        call    jx_banner
        mov     rcx, [g_rows_n]
        call    jx_reset_rows

        mov     rcx, [g_nthreads]
        call    spawn_workers
        test    rax, rax
        jz      .oom
        mov     [g_nthreads], rax
        ; journal segments must cover the full row range per worker
        mov     rax, [g_rows_n]
        shr     rax, 3
        inc     rax
        shl     rax, 5
        add     rax, 64
        mov     [g_jrn_seg], rax
        mov     rcx, rax
        imul    rcx, [g_nthreads]
        add     rcx, 4096
        call    jx_alloc
        test    rax, rax
        jz      .oom
        mov     [g_jrn], rax

        call    phase_single
        call    phase_multi
        call    phase_verify
        call    phase_vsave
        call    phase_ckpt
        call    phase_gen
        call    phase_snap
        call    phase_report

        call    stop_workers
        xor     ecx, ecx
        call    [k_ExitProcess]

.oom:
        lea     rcx, [s_oom]
        call    jx_fatal

;=====================================================================
;  console output
;=====================================================================
; jx_write: rcx = buf, rdx = len
jx_write:
        sub     rsp, 0x28
        mov     r8, rdx
        mov     rdx, rcx
        mov     rcx, [g_stdout]
        lea     r9, [g_io_bytes]
        mov     qword [rsp+0x20], 0
        call    [k_WriteFile]
        add     rsp, 0x28
        ret

; jx_puts: rcx = zero terminated
jx_puts:
        push    rbx
        push    rbp
        sub     rsp, 0x28
        mov     rbx, rcx
        mov     rbp, rcx
.scan:
        cmp     byte [rbp], 0
        je      .found
        inc     rbp
        jmp     .scan
.found:
        mov     rdx, rbp
        sub     rdx, rbx
        jz      .out
        mov     rcx, rbx
        call    jx_write
.out:
        add     rsp, 0x28
        pop     rbp
        pop     rbx
        ret

; jx_u64: rcx = value
jx_u64:
        push    rbx
        sub     rsp, 0x20
        lea     rbx, [g_numbuf+31]
        mov     rax, rcx
        mov     r9d, 10
.dig:
        xor     edx, edx
        div     r9
        add     dl, '0'
        dec     rbx
        mov     [rbx], dl
        test    rax, rax
        jnz     .dig
        lea     rdx, [g_numbuf+31]
        sub     rdx, rbx
        mov     rcx, rbx
        call    jx_write
        add     rsp, 0x20
        pop     rbx
        ret

; jx_fix2: rcx = value*100 -> "int.xx"
jx_fix2:
        push    rbx
        sub     rsp, 0x20
        mov     rax, rcx
        xor     edx, edx
        mov     ecx, 100
        div     rcx
        mov     rbx, rdx
        mov     rcx, rax
        call    jx_u64
        lea     rcx, [s_dot]
        call    jx_puts
        mov     rax, rbx
        xor     edx, edx
        mov     ecx, 10
        div     rcx
        add     al, '0'
        add     dl, '0'
        mov     [g_numbuf], al
        mov     [g_numbuf+1], dl
        lea     rcx, [g_numbuf]
        mov     edx, 2
        call    jx_write
        add     rsp, 0x20
        pop     rbx
        ret

; jx_hex: rcx = value -> 0x + 16 digits
jx_hex:
        push    rbx
        sub     rsp, 0x20
        lea     rbx, [g_numbuf+16]
        mov     rax, rcx
        mov     ecx, 16
.hd:
        mov     rdx, rax
        and     edx, 15
        cmp     dl, 10
        jb      .d0
        add     dl, 'a'-10
        jmp     .d1
.d0:
        add     dl, '0'
.d1:
        dec     rbx
        mov     [rbx], dl
        shr     rax, 4
        dec     ecx
        jnz     .hd
        lea     rcx, [s_0x]
        call    jx_puts
        lea     rdx, [g_numbuf+16]
        sub     rdx, rbx
        mov     rcx, rbx
        call    jx_write
        add     rsp, 0x20
        pop     rbx
        ret

; jx_kv: rcx = label, rdx = value
jx_kv:
        push    rbx
        push    rbp
        sub     rsp, 0x28
        mov     rbx, rdx
        mov     rbp, rcx
        call    jx_puts
        lea     rcx, [s_colon]
        call    jx_puts
        mov     rcx, rbx
        call    jx_u64
        lea     rcx, [s_nl]
        call    jx_puts
        add     rsp, 0x28
        pop     rbp
        pop     rbx
        ret

; jx_kv2: rcx = label, rdx = value*100
jx_kv2:
        push    rbx
        push    rbp
        sub     rsp, 0x28
        mov     rbx, rdx
        mov     rbp, rcx
        call    jx_puts
        lea     rcx, [s_colon]
        call    jx_puts
        mov     rcx, rbx
        call    jx_fix2
        lea     rcx, [s_nl]
        call    jx_puts
        add     rsp, 0x28
        pop     rbp
        pop     rbx
        ret

; jx_pass: rcx = label, rdx = 1/0
jx_pass:
        push    rbx
        push    rbp
        sub     rsp, 0x28
        mov     rbx, rdx
        mov     rbp, rcx
        call    jx_puts
        lea     rcx, [s_colon]
        call    jx_puts
        lea     rcx, [s_miss]
        test    rbx, rbx
        jz      .say
        lea     rcx, [s_pass]
.say:
        call    jx_puts
        lea     rcx, [s_nl]
        call    jx_puts
        add     rsp, 0x28
        pop     rbp
        pop     rbx
        ret

jx_fatal:
        push    rbx
        sub     rsp, 0x20
        mov     rbx, rcx
        mov     rcx, rbx
        call    jx_puts
        lea     rcx, [s_nl]
        call    jx_puts
        mov     ecx, 2
        call    [k_ExitProcess]
        add     rsp, 0x20
        pop     rbx
        ret

;=====================================================================
;  memory / timing
;=====================================================================
jx_alloc:
        sub     rsp, 0x28
        mov     rdx, rcx
        xor     ecx, ecx
        mov     r8d, 3000h
        mov     r9d, 4
        call    [k_VirtualAlloc]
        add     rsp, 0x28
        ret

; tsc_now -> rax
tsc_now:
        lfence
        rdtsc
        shl     rdx, 32
        or      rax, rdx
        ret

; jx_calib_tsc: measure invariant TSC via QPC
jx_calib_tsc:
        push    rbx
        push    rbp
        sub     rsp, 0x38
        call    tsc_now
        mov     rbx, rax
        lea     rcx, [rsp+0x20]
        call    [k_QueryPerformanceCounter]
.spin:
        lea     rcx, [rsp+0x28]
        call    [k_QueryPerformanceCounter]
        mov     rax, [rsp+0x28]
        sub     rax, [rsp+0x20]
        mov     rcx, [g_qpc_freq]
        shr     rcx, 6                  ; ~16 ms
        cmp     rax, rcx
        jb      .spin
        call    tsc_now
        mov     rbp, rax
        sub     rbp, rbx                ; dtsc
        mov     rax, rbp
        mov     rcx, [g_qpc_freq]
        mul     rcx
        mov     rcx, [rsp+0x28]
        sub     rcx, [rsp+0x20]
        test    rcx, rcx
        jnz     .div
        mov     ecx, 1
.div:
        div     rcx
        mov     [g_tsc_freq], rax
        add     rsp, 0x38
        pop     rbp
        pop     rbx
        ret

; jx_qpc -> rax
jx_qpc:
        sub     rsp, 0x28
        lea     rcx, [g_qpc_val]
        call    [k_QueryPerformanceCounter]
        mov     rax, [g_qpc_val]
        add     rsp, 0x28
        ret

; jx_since_ns: rcx = qpc start -> rax = ns
jx_since_ns:
        push    rbx
        sub     rsp, 0x20
        mov     rbx, rcx
        call    jx_qpc
        sub     rax, rbx
        mov     rcx, 1000000000
        mul     rcx
        mov     rcx, [g_qpc_freq]
        test    rcx, rcx
        jnz     .div
        mov     ecx, 1
.div:
        div     rcx
        add     rsp, 0x20
        pop     rbx
        ret

; jx_rows_per_sec_x100: rcx = rows, rdx = wall_ns -> rax = (rows/s)*100
jx_rps2:
        mov     r9, rdx                 ; mul clobbers rdx
        mov     rax, rcx
        mov     rcx, 100000000000
        mul     rcx
        mov     rcx, r9
        test    rcx, rcx
        jnz     .div
        mov     ecx, 1
.div:
        div     rcx
        ret

; jx_gbps_x100: rcx = rows, rdx = wall_ns -> rax = GB/s * 100
jx_gbps2:
        mov     r9, rdx                 ; mul clobbers rdx
        mov     rax, rcx
        shl     rax, 6                  ; rows * 64 bytes
        mov     rcx, 100
        mul     rcx
        mov     rcx, r9
        test    rcx, rcx
        jnz     .div
        mov     ecx, 1
.div:
        div     rcx
        ret

;=====================================================================
;  CPU topology: one logical processor per physical core
;  GetLogicalProcessorInformationEx(RelationProcessorCore, ...)
;  SYSTEM_LOGICAL_PROCESSOR_INFORMATION_EX:
;     +0  Relationship(4)  +4 Size(4)
;     +8  Flags(4)         +12 EfficiencyClass(1)  +13 Reserved(7)
;     +20 GroupCount(2)    +22 GroupMask[] (GROUP_AFFINITY: Mask(8)..)
;  -> first mask at +32
;=====================================================================
jx_topology:
        push    rbx
        push    rbp
        push    rsi
        push    rdi
        push    r12
        push    r13
        sub     rsp, 0x38
        mov     rcx, rsp
        call    [k_GetSystemInfo]
        mov     eax, [rsp+32]           ; dwNumberOfProcessors
        mov     [g_nlp], rax

        mov     qword [rsp+0x20], 0
        xor     ecx, ecx                ; RelationProcessorCore
        xor     edx, edx
        lea     r8, [rsp+0x20]
        call    [k_GetLogicalProcessorInformationEx]
        mov     r13, [rsp+0x20]
        test    r13, r13
        jz      .fail
        mov     rcx, r13
        call    jx_alloc
        test    rax, rax
        jz      .fail
        mov     r12, rax
        xor     ecx, ecx
        mov     rdx, r12
        lea     r8, [rsp+0x20]
        call    [k_GetLogicalProcessorInformationEx]
        test    eax, eax
        jz      .free_fail

        mov     rsi, r12
        lea     rdi, [r12+r13]
        xor     ebx, ebx
.iter:
        mov     eax, [rsi+4]            ; Size
        test    eax, eax
        jz      .iter_done
        cmp     rsi, rdi
        jae     .iter_done
        mov     rbp, [rsi+32]           ; GroupMask[0].Mask
        test    rbp, rbp
        jz      .next
        mov     rdx, rbp
        neg     rdx
        and     rdx, rbp                ; lowest bit = representative LP
        lea     rcx, [g_core_masks]
        mov     [rcx+rbx*8], rdx
        movzx   edx, byte [rsi+9]       ; EfficiencyClass
        lea     rcx, [g_core_eff]
        mov     [rcx+rbx*8], rdx
        inc     rbx
        cmp     rbx, MAX_WORKERS
        jae     .iter_done
.next:
        mov     eax, [rsi+4]
        add     rsi, rax
        jmp     .iter
.iter_done:
        mov     [g_ncores], rbx
        mov     rcx, r12
        call    [k_VirtualFree]
        xor     edx, edx
        mov     r8d, 8000h
        jmp     .out
.free_fail:
        mov     rcx, r12
        xor     edx, edx
        mov     r8d, 8000h
        call    [k_VirtualFree]
.fail:
        mov     qword [g_ncores], 0
.out:
        add     rsp, 0x38
        pop     r13
        pop     r12
        pop     rdi
        pop     rsi
        pop     rbp
        pop     rbx
        ret

;=====================================================================
;  command line: -n ROWS  -t THREADS  -r ROUNDS
;=====================================================================
jx_parse_args:
        push    rbx
        sub     rsp, 0x20
        mov     rbx, rcx
.next:
        movzx   eax, byte [rbx]
        test    al, al
        jz      .done
        cmp     al, '-'
        jne     .adv
        movzx   eax, byte [rbx+1]
        or      al, 32
        cmp     al, 'n'
        je      .rows
        cmp     al, 't'
        je      .thr
        cmp     al, 'r'
        je      .rnd
.adv:
        inc     rbx
        jmp     .next
.rows:
        lea     rcx, [rbx+2]
        call    jx_num
        mov     [g_arg_rows], rax
        mov     rbx, rdx
        jmp     .next
.thr:
        lea     rcx, [rbx+2]
        call    jx_num
        mov     [g_arg_threads], rax
        mov     rbx, rdx
        jmp     .next
.rnd:
        lea     rcx, [rbx+2]
        call    jx_num
        mov     [g_arg_rounds], rax
        mov     rbx, rdx
        jmp     .next
.done:
        add     rsp, 0x20
        pop     rbx
        ret

; in: rcx = ptr   out: rax = value, rdx = tail ptr
jx_num:
        mov     rdx, rcx
        xor     eax, eax
.skip:
        movzx   ecx, byte [rdx]
        cmp     cl, ' '
        je      .adv
        cmp     cl, 9
        je      .adv
        jmp     .digits
.adv:
        inc     rdx
        jmp     .skip
.digits:
        movzx   ecx, byte [rdx]
        sub     ecx, '0'
        cmp     ecx, 9
        ja      .end
        imul    rax, rax, 10
        add     rax, rcx
        inc     rdx
        jmp     .digits
.end:
        ret

;=====================================================================
;  row area initialisation
;    Field0 = i, Field1 = 3i+1, Field2 = 5i+7, Field3 = 7i+11
;    Version = 0, Reserved[24] = 0
;=====================================================================
; jx_reset_rows: rcx = row count
jx_reset_rows:
        push    rbx
        sub     rsp, 0x20
        mov     rbx, rcx
        mov     rcx, [g_rows]
        mov     rdx, rbx
        call    jx_init_rows
        add     rsp, 0x20
        pop     rbx
        ret

; jx_init_rows: rcx = base, rdx = count
jx_init_rows:
        test    rdx, rdx
        jz      .done
        mov     rax, rcx
        xor     r8, r8
.loop:
        mov     [rax+ROW_F0], r8
        lea     r9, [r8+r8*2]
        inc     r9
        mov     [rax+ROW_F1], r9
        lea     r9, [r8+r8*4]
        add     r9, 7
        mov     [rax+ROW_F2], r9
        lea     r9, [r8*8]
        sub     r9, r8
        add     r9, 11
        mov     [rax+ROW_F3], r9
        mov     qword [rax+ROW_VER], 0
        mov     qword [rax+ROW_RESV], 0
        mov     qword [rax+ROW_RESV+8], 0
        mov     qword [rax+ROW_RESV+16], 0
        add     rax, ROW_SIZE
        inc     r8
        dec     rdx
        jnz     .loop
.done:
        ret

;=====================================================================
;  row_scan - the shadow main loop
;
;   in : rcx = first row index
;        rdx = row count
;        r8  = per-row output (8B digest each)
;        r9  = journal write cursor
;   out: rax = xor accumulator
;        rdx = add accumulator
;        rcx = journal cursor after the last record
;        r8  = number of version saves
;
;   Every visited row is a save point: Version+1, Field0 += GOLDEN,
;   and one 32-byte journal record appended at the cursor. Nothing is
;   ever rewritten, so the history of a row is its generation count.
;   Because the save decision never depends on where a shard begins,
;   one core and N cores produce bit-identical rows and journals.
;=====================================================================
row_scan:
        push    rbx
        push    rbp
        push    rsi
        push    rdi
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x28
        mov     rbp, rcx                ; i
        mov     rdi, rdx                ; remaining
        mov     r12, r8                 ; out
        mov     r13, r9                 ; journal cursor
        xor     r14, r14                ; xor accumulator
        xor     r15, r15                ; add accumulator
        xor     ebx, ebx                ; save counter
        test    rdi, rdi
        jz      .empty
        mov     r11, GOLDEN
        mov     rsi, rbp
        shl     rsi, 6
        add     rsi, [g_rows]           ; rsi = base + i*64
        mov     r10, rbp
        neg     r10
        and     r10, SAVE_PERIOD-1      ; visits until the next save point
.loop:
        prefetcht0 [rsi+512]            ; touch the cache line 8 rows ahead
        prefetcht0 [rsi+576]
        ; ---- row digest: linear, branch free ----
        mov     rax, rbp
        imul    rax, r11
        mov     rcx, [rsi+ROW_F1]
        imul    rcx, K_MIX1
        xor     rax, rcx
        mov     rcx, [rsi+ROW_F2]
        rol     rcx, 29
        add     rax, rcx
        mov     rcx, [rsi+ROW_F3]
        imul    rcx, K_MIX2
        xor     rax, rcx
        mov     rdx, rax
        shr     rdx, 31
        xor     rax, rdx
        imul    rax, r11                ; rax = digest
        movnti  [r12], rax              ; streaming store: no read-for-ownership
        add     r12, 8
        xor     r14, rax
        add     r15, rax
        ; ---- save point: i % SAVE_PERIOD == 0, fully predictable ----
        test    r10, r10
        jz      .save
        dec     r10
        jmp     .advance
.save:
        inc     qword [rsi+ROW_VER]     ; Version+1 only
        add     qword [rsi+ROW_F0], r11 ; versioned field, +GOLDEN per save
        mov     rcx, [rsi+ROW_VER]
        mov     rdx, [rsi+ROW_F0]
        mov     [r13+JRN_ROW], rbp
        mov     [r13+JRN_VER], rcx
        mov     [r13+JRN_F0], rdx
        mov     [r13+JRN_MARK], rax
        add     r13, JRN_SIZE
        inc     rbx
        mov     r10, SAVE_PERIOD-1
.advance:
        add     rsi, ROW_SIZE
        inc     rbp
        dec     rdi
        jnz     .loop
        sfence
        mov     rax, r14
        mov     rdx, r15
        mov     rcx, r13
        mov     r8, rbx
        jmp     .out
.empty:
        xor     eax, eax
        xor     edx, edx
        mov     rcx, r13
        xor     r8d, r8d
.out:
        add     rsp, 0x28
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rdi
        pop     rsi
        pop     rbp
        pop     rbx
        ret
;---------------------------------------------------------------------
;  row_scan_ro - read-only shadow scan: touches every field of every row
;  but stores nothing.  Isolates compute + read bandwidth from the
;  write traffic of digests and journal records.
;   in : rcx = first row index, rdx = row count
;   out: rax = xor accumulator, rdx = add accumulator
;---------------------------------------------------------------------
row_scan_ro:
        push    rbx
        push    rbp
        push    rsi
        push    rdi
        push    r12
        push    r13
        sub     rsp, 0x20
        mov     rbp, rcx
        mov     rdi, rdx
        xor     r12, r12
        xor     r13, r13
        test    rdi, rdi
        jz      .done
        mov     r11, GOLDEN
        mov     rsi, rbp
        shl     rsi, 6
        add     rsi, [g_rows]
.loop:
        prefetcht0 [rsi+512]
        prefetcht0 [rsi+576]
        mov     rax, rbp
        imul    rax, r11
        mov     rcx, [rsi+ROW_F1]
        imul    rcx, K_MIX1
        xor     rax, rcx
        mov     rcx, [rsi+ROW_F2]
        rol     rcx, 29
        add     rax, rcx
        mov     rcx, [rsi+ROW_F3]
        imul    rcx, K_MIX2
        xor     rax, rcx
        mov     rcx, [rsi+ROW_F0]
        add     rax, rcx
        mov     rcx, [rsi+ROW_VER]
        xor     rax, rcx
        mov     rcx, rax
        shr     rcx, 31
        xor     rax, rcx
        imul    rax, r11
        xor     r12, rax
        add     r13, rax
        add     rsi, ROW_SIZE
        inc     rbp
        dec     rdi
        jnz     .loop
.done:
        mov     rax, r12
        mov     rdx, r13
        add     rsp, 0x20
        pop     r13
        pop     r12
        pop     rdi
        pop     rsi
        pop     rbp
        pop     rbx
        ret

digest_of:
        mov     r8, GOLDEN
        mov     r9, rcx
        shl     r9, 6
        add     r9, [g_rows]
        mov     rax, rcx
        imul    rax, r8
        mov     rdx, [r9+ROW_F1]
        imul    rdx, K_MIX1
        xor     rax, rdx
        mov     rdx, [r9+ROW_F2]
        rol     rdx, 29
        add     rax, rdx
        mov     rdx, [r9+ROW_F3]
        imul    rdx, K_MIX2
        xor     rax, rdx
        mov     rdx, rax
        shr     rdx, 31
        xor     rax, rdx
        imul    rax, r8
        ret

;---------------------------------------------------------------------
;  jx_row_ptr - program jump by row index (never by raw address)
;   in : rcx = row index   out: rax = row pointer
;---------------------------------------------------------------------
jx_row_ptr:
        mov     rax, rcx
        shl     rax, 6
        add     rax, [g_rows]
        ret

;---------------------------------------------------------------------
;  jx_gen_of - recover the generation count from Field0 alone
;   in : rcx = row index
;   out: rax = generation, rdx = i + GOLDEN*generation
;---------------------------------------------------------------------
jx_gen_of:
        push    rbx
        sub     rsp, 0x20
        mov     rbx, rcx
        call    jx_row_ptr
        mov     rcx, [rax+ROW_F0]
        sub     rcx, rbx
        mov     rax, rcx
        mov     rcx, GINV
        mul     rcx                     ; rdx:rax = delta * GOLDEN^-1
        mov     r8, rax                 ; generation
        mov     rcx, GOLDEN
        mul     rcx                     ; rdx:rax = generation * GOLDEN
        lea     rdx, [rax+rbx]
        mov     rax, r8
        add     rsp, 0x20
        pop     rbx
        ret

;=====================================================================
;  worker threads
;=====================================================================
; worker_proc: rcx = context
worker_proc:
        push    rbx
        push    rbp
        push    rsi
        push    rdi
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x28
        mov     rbx, rcx
        mov     rcx, -2                 ; GetCurrentThread()
        mov     rdx, [rbx+W_MASK]
        call    [k_SetThreadAffinityMask]
        call    [k_GetCurrentProcessorNumber]
        mov     [rbx+W_CPU], rax
        mov     qword [rbx+W_READY], 1
.wait:
        mov     rcx, [rbx+W_EVT]
        mov     edx, -1
        call    [k_WaitForSingleObject]
        cmp     qword [rbx+W_QUIT], 0
        jne     .exit
        call    tsc_now
        mov     [rbx+W_TSC0], rax
        mov     rcx, [rbx+W_START]
        mov     rdx, [rbx+W_COUNT]
        cmp     qword [rbx+W_MODE], 0
        jne     .ro
        mov     r8, [rbx+W_OUT]
        mov     r9, [rbx+W_JRN]
        call    row_scan
        jmp     .stored
.ro:
        call    row_scan_ro
        xor     r8d, r8d
        mov     rcx, [rbx+W_JRN]        ; read-only pass writes no journal
.stored:
        mov     [rbx+W_JRNEND], rcx
        mov     [rbx+W_SAVES], r8
        mov     [rbx+W_XOR], rax
        mov     [rbx+W_ADD], rdx
        call    tsc_now
        mov     [rbx+W_TSC1], rax
        lock inc qword [g_done]
        mov     rax, [g_done]
        cmp     rax, [g_nthreads]
        jb      .wait
        mov     rcx, [g_done_evt]
        call    [k_SetEvent]
        jmp     .wait
.exit:
        mov     qword [rbx+W_READY], 2
        add     rsp, 0x28
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rdi
        pop     rsi
        pop     rbp
        pop     rbx
        xor     eax, eax
        ret

;---------------------------------------------------------------------
; spawn_workers: rcx = requested count -> rax = created count
;---------------------------------------------------------------------
spawn_workers:
        push    rbx
        push    rbp
        push    rsi
        push    rdi
        push    r12
        push    r13
        sub     rsp, 0x38
        mov     r12, rcx
        xor     ebx, ebx
.spawn:
        cmp     rbx, r12
        jae     .done
        imul    r13, rbx, WORKER_SIZE
        add     r13, g_workers
        ; clear the 128-byte context
        mov     rdi, r13
        xor     eax, eax
        mov     ecx, WORKER_SIZE/8
        rep stosq
        ; auto-reset event
        xor     ecx, ecx
        xor     edx, edx
        xor     r8d, r8d
        xor     r9d, r9d
        call    [k_CreateEventW]
        mov     [r13+W_EVT], rax
        test    rax, rax
        jz      .done
        ; affinity: physical core i, wrapped if threads > cores
        mov     rax, rbx
        mov     rcx, [g_ncores]
        test    rcx, rcx
        jz      .mask_fb
        xor     edx, edx
        div     rcx
        mov     rax, rdx
        lea     rcx, [g_core_masks]
        mov     rax, [rcx+rax*8]
        test    rax, rax
        jnz     .mask_ok
.mask_fb:
        mov     ecx, ebx
        mov     eax, 1
        shl     rax, cl
.mask_ok:
        mov     [r13+W_MASK], rax
        ; remember this core's capability class for the weighted split
        xor     edx, edx
        mov     rcx, [g_ncores]
        test    rcx, rcx
        jz      .eff_done
        mov     rax, rbx
        div     rcx
        lea     rcx, [g_core_eff]
        mov     rax, [rcx+rdx*8]
        mov     [r13+W_EFF], rax
.eff_done:
        xor     ecx, ecx
        xor     edx, edx
        lea     r8, [worker_proc]
        mov     r9, r13
        mov     qword [rsp+0x20], 0
        mov     qword [rsp+0x28], 0
        call    [k_CreateThread]
        test    rax, rax
        jz      .done
        lea     rcx, [g_threads]
        mov     [rcx+rbx*8], rax
        inc     rbx
        jmp     .spawn
.done:
        mov     rax, rbx
        add     rsp, 0x38
        pop     r13
        pop     r12
        pop     rdi
        pop     rsi
        pop     rbp
        pop     rbx
        ret

;---------------------------------------------------------------------
; stop_workers
;---------------------------------------------------------------------
stop_workers:
        push    rbx
        push    r12
        sub     rsp, 0x28
        xor     ebx, ebx
.loop:
        cmp     rbx, [g_nthreads]
        jae     .done
        imul    r12, rbx, WORKER_SIZE
        add     r12, g_workers
        mov     qword [r12+W_QUIT], 1
        mov     rcx, [r12+W_EVT]
        call    [k_SetEvent]
        lea     rcx, [g_threads]
        mov     rcx, [rcx+rbx*8]
        test    rcx, rcx
        jz      .closeevt
        mov     edx, 8000
        call    [k_WaitForSingleObject]
        lea     rcx, [g_threads]
        mov     rcx, [rcx+rbx*8]
        call    [k_CloseHandle]
.closeevt:
        mov     rcx, [r12+W_EVT]
        test    rcx, rcx
        jz      .next
        call    [k_CloseHandle]
.next:
        inc     rbx
        jmp     .loop
.done:
        add     rsp, 0x28
        pop     r12
        pop     rbx
        ret

;---------------------------------------------------------------------
; shard_dispatch: rcx = total rows, rdx = mode -> rax = slowest shard cycles
;   Splits on 64B row boundaries with capacity weights, so a hybrid CPU
;   does not end up with E cores as the tail. Every shard owns its own
;   output slice and journal segment: no shared writes.
;---------------------------------------------------------------------
shard_dispatch:
        push    rbx
        push    rbp
        push    rsi
        push    rdi
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x38
        mov     r14, rcx                ; total rows
        mov     [g_shard_mode], rdx
        mov     r15, [g_nthreads]
        mov     qword [g_done], 0
        mov     rcx, [g_done_evt]
        call    [k_ResetEvent]

        ; ---- capacity-weighted split ----
        ; A hybrid CPU has P cores and E cores with different throughput.
        ; Splitting rows equally leaves the E cores as the tail, so each
        ; shard gets total_rows * weight / sum(weights) instead.
        xor     r13, r13                ; weight sum
        xor     ebx, ebx
.sumw:
        cmp     rbx, r15
        jae     .sumw_done
        imul    rax, rbx, WORKER_SIZE
        add     rax, g_workers
        mov     rcx, [rax+W_EFF]
        mov     rdx, WEIGHT_E
        test    rcx, rcx
        jz      .sumw_add
        mov     rdx, WEIGHT_P
.sumw_add:
        add     r13, rdx
        inc     rbx
        jmp     .sumw
.sumw_done:
        mov     [g_weight_sum], r13

        xor     ebx, ebx
        xor     ebp, ebp                ; first row of this shard
.setup:
        cmp     rbx, r15
        jae     .wake
        imul    r12, rbx, WORKER_SIZE
        add     r12, g_workers
        mov     [r12+W_START], rbp
        mov     rax, [g_shard_mode]
        mov     [r12+W_MODE], rax

        ; rows = total * weight / weight_sum
        mov     rcx, [r12+W_EFF]
        mov     r9, WEIGHT_E
        test    rcx, rcx
        jz      .w_ready
        mov     r9, WEIGHT_P
.w_ready:
        mov     rax, r14
        mul     r9
        mov     rcx, [g_weight_sum]
        div     rcx
        add     rax, SHARD_QUANTUM-1    ; round up to a whole quantum
        and     rax, -SHARD_QUANTUM
        cmp     rbp, r14
        jae     .empty
        mov     rdx, r14
        sub     rdx, rbp
        cmp     rax, rdx
        jbe     .clamp
        mov     rax, rdx
.clamp:
        mov     [r12+W_COUNT], rax
        ; output slice: g_out + start*8
        mov     rcx, rbp
        shl     rcx, 3
        add     rcx, [g_out]
        mov     [r12+W_OUT], rcx
        ; journal segment: one private segment per worker
        mov     rax, rbx
        imul    rax, [g_jrn_seg]
        add     rax, [g_jrn]
        mov     [r12+W_JRN], rax
        mov     rax, [r12+W_COUNT]
        add     rbp, rax
        jmp     .next
.empty:
        mov     qword [r12+W_COUNT], 0
.next:
        inc     rbx
        jmp     .setup
.wake:
        xor     ebx, ebx
.signal:
        cmp     rbx, r15
        jae     .wait
        imul    r12, rbx, WORKER_SIZE
        add     r12, g_workers
        mov     rcx, [r12+W_EVT]
        call    [k_SetEvent]
        inc     rbx
        jmp     .signal
.wait:
        ; park instead of spinning: the main thread shares an SMT sibling
        ; with a worker, so busy waiting steals throughput from it
        mov     rcx, [g_done_evt]
        mov     edx, -1
        call    [k_WaitForSingleObject]
.collect:
        xor     ebx, ebx
        xor     ebp, ebp
.slow:
        cmp     rbx, r15
        jae     .done
        imul    r12, rbx, WORKER_SIZE
        add     r12, g_workers
        mov     rax, [r12+W_TSC1]
        sub     rax, [r12+W_TSC0]
        cmp     rax, rbp
        jbe     .slower
        mov     rbp, rax
.slower:
        inc     rbx
        jmp     .slow
.done:
        mov     rax, rbp
        add     rsp, 0x38
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rdi
        pop     rsi
        pop     rbp
        pop     rbx
        ret

;=====================================================================
;  phase 1 - single-core shadow scan
;=====================================================================
phase_single:
        push    rbx
        push    rbp
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x38
        lea     rcx, [s_h1]
        call    jx_puts

        mov     rcx, [g_rows_n]
        call    jx_reset_rows

        ; warm up: first touch of out/journal pages, warm caches
        xor     ecx, ecx
        mov     rdx, [g_rows_n]
        mov     r8, [g_out]
        mov     r9, [g_jrn]
        call    row_scan

        mov     rcx, [g_rows_n]
        call    jx_reset_rows

        ; ---- read-only pass: same loop, zero stores (bandwidth probe) ----
        call    jx_qpc
        mov     r15, rax
        xor     ecx, ecx
        mov     rdx, [g_rows_n]
        call    row_scan_ro
        mov     rcx, r15
        call    jx_since_ns
        mov     [g_s_rons], rax
        mov     rcx, [g_rows_n]
        mov     rdx, rax
        call    jx_rps2
        mov     [g_s_rorps], rax

        mov     rcx, [g_rows_n]
        call    jx_reset_rows

        ; ---- timed run ----
        call    jx_qpc
        mov     r15, rax
        call    tsc_now
        mov     r13, rax
        xor     ecx, ecx
        mov     rdx, [g_rows_n]
        mov     r8, [g_out]
        mov     r9, [g_jrn]
        call    row_scan
        mov     [g_s_xor], rax
        mov     [g_s_add], rdx
        mov     [g_s_saves], r8
        call    tsc_now
        sub     rax, r13
        mov     [g_s_cyc], rax
        mov     rcx, r15
        call    jx_since_ns
        mov     [g_s_ns], rax

        ; ---- metrics ----
        mov     rcx, [g_rows_n]
        mov     rdx, [g_s_ns]
        call    jx_rps2
        mov     [g_s_rps], rax
        mov     rcx, [g_rows_n]
        mov     rdx, [g_s_ns]
        call    jx_gbps2
        mov     [g_s_gbs], rax

        lea     rcx, [s_k_mrows]
        mov     rdx, [g_s_rps]
        call    jx_kv2
        lea     rcx, [s_k_gbs]
        mov     rdx, [g_s_gbs]
        call    jx_kv2
        lea     rcx, [s_k_cycles]
        mov     rdx, [g_s_cyc]
        call    jx_kv
        lea     rcx, [s_k_saves]
        mov     rdx, [g_s_saves]
        call    jx_kv
        lea     rcx, [s_k_ns]
        mov     rdx, [g_s_ns]
        call    jx_kv
        lea     rcx, [s_k_mrows_ro]
        mov     rdx, [g_s_rorps]
        call    jx_kv2
        lea     rcx, [s_k_xor]
        call    jx_puts
        mov     rcx, [g_s_xor]
        call    jx_hex
        lea     rcx, [s_nl]
        call    jx_puts
        lea     rcx, [s_k_add]
        call    jx_puts
        mov     rcx, [g_s_add]
        call    jx_hex
        lea     rcx, [s_nl]
        call    jx_puts

        add     rsp, 0x38
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbp
        pop     rbx
        ret

;=====================================================================
;  phase 2 - multi-core sharded scan
;=====================================================================
phase_multi:
        push    rbx
        push    rbp
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x38
        lea     rcx, [s_h2]
        call    jx_puts

        mov     rcx, [g_rows_n]
        call    jx_reset_rows
        mov     rcx, [g_rows_n]
        xor     edx, edx
        call    shard_dispatch          ; warm-up dispatch

        ; ---- read-only comparison (same sharding, no stores) ----
        call    jx_qpc
        mov     r15, rax
        mov     rcx, [g_rows_n]
        mov     edx, 1
        call    shard_dispatch
        mov     rcx, r15
        call    jx_since_ns
        mov     [g_m_rons], rax
        mov     rcx, [g_rows_n]
        mov     rdx, rax
        call    jx_rps2
        mov     [g_m_rorps], rax

        mov     rcx, [g_rows_n]
        call    jx_reset_rows

        call    jx_qpc
        mov     r15, rax
        call    tsc_now
        mov     r13, rax
        mov     rcx, [g_rows_n]
        xor     edx, edx
        call    shard_dispatch
        mov     [g_m_slow], rax
        call    tsc_now
        sub     rax, r13
        mov     [g_m_cyc], rax
        mov     rcx, r15
        call    jx_since_ns
        mov     [g_m_ns], rax

        ; ---- aggregate shards ----
        xor     ebx, ebx
        xor     r12, r12                ; xor
        xor     rbp, rbp                ; add
        xor     r13, r13                ; saves
.agg:
        cmp     rbx, [g_nthreads]
        jae     .agg_done
        imul    rax, rbx, WORKER_SIZE
        add     rax, g_workers
        xor     r12, [rax+W_XOR]
        add     rbp, [rax+W_ADD]
        add     r13, [rax+W_SAVES]
        inc     rbx
        jmp     .agg
.agg_done:
        mov     [g_m_xor], r12
        mov     [g_m_add], rbp
        mov     [g_m_saves], r13

        ; ---- bit-identical to the single-core run? ----
        xor     r14, r14
        cmp     r12, [g_s_xor]
        jne     .not_same
        cmp     rbp, [g_s_add]
        jne     .not_same
        cmp     r13, [g_s_saves]
        jne     .not_same
        mov     r14, 1
.not_same:
        mov     [g_m_equal], r14

        mov     rcx, [g_rows_n]
        mov     rdx, [g_m_ns]
        call    jx_rps2
        mov     [g_m_rps], rax
        mov     rcx, [g_rows_n]
        mov     rdx, [g_m_ns]
        call    jx_gbps2
        mov     [g_m_gbs], rax

        lea     rcx, [s_k_mrows]
        mov     rdx, [g_m_rps]
        call    jx_kv2
        lea     rcx, [s_k_gbs]
        mov     rdx, [g_m_gbs]
        call    jx_kv2
        lea     rcx, [s_k_threads]
        mov     rdx, [g_nthreads]
        call    jx_kv
        lea     rcx, [s_k_slowest]
        mov     rdx, [g_m_slow]
        call    jx_kv
        lea     rcx, [s_k_ns]
        mov     rdx, [g_m_ns]
        call    jx_kv
        lea     rcx, [s_k_identical]
        mov     rdx, r14
        call    jx_pass

        add     rsp, 0x38
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbp
        pop     rbx
        ret

;=====================================================================
;  phase 3 - full verification
;    rows : Version == 1 (every visited row is saved exactly once),
;           Field0 == i + GOLDEN*Version, Reserved == 0,
;           digest reproducible from the row content
;    journal: every record matches its row and its own index
;=====================================================================
phase_verify:
        push    rbx
        push    rbp
        push    rsi
        push    rdi
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x38
        lea     rcx, [s_h3]
        call    jx_puts

        mov     rsi, [g_rows]
        mov     rdi, [g_out]
        xor     rbx, rbx                ; row index
        xor     r12, r12                ; structure errors
        xor     r13, r13                ; digest errors
        xor     r14, r14                ; rows checked
        mov     r15, [g_rows_n]
        test    r15, r15
        jz      .rows_done
.check:
        ; ---- expected Version: 1 at save points, 0 elsewhere ----
        xor     ebp, ebp
        test    bl, SAVE_PERIOD-1
        jnz     .ver_known
        mov     ebp, 1
.ver_known:
        cmp     [rsi+ROW_VER], rbp
        jne     .bad
        ; ---- multiple fallback: Field0 == i + GOLDEN*Version ----
        mov     rax, rbp
        mov     rcx, GOLDEN
        mul     rcx
        add     rax, rbx
        cmp     qword [rsi+ROW_F0], rax
        jne     .bad
        ; ---- reserved must stay zero ----
        mov     rax, [rsi+ROW_RESV]
        or      rax, [rsi+ROW_RESV+8]
        or      rax, [rsi+ROW_RESV+16]
        jnz     .bad
        ; ---- digest must reproduce ----
        push    rsi
        push    rdi
        mov     rcx, rbx
        call    digest_of
        pop     rdi
        pop     rsi
        cmp     qword [rdi], rax
        jne     .baddig
        inc     r14
        jmp     .next
.bad:
        inc     r12
        jmp     .next
.baddig:
        inc     r13
.next:
        add     rsi, ROW_SIZE
        add     rdi, 8
        inc     rbx
        dec     r15
        jnz     .check
.rows_done:
        mov     [g_j_badver], r12
        mov     [g_j_baddig], r13
        mov     [g_j_checked], r14

        ; ---- journal: walk every worker segment ----
        xor     r12, r12                ; journal errors
        xor     r13, r13                ; journal records
        xor     ebx, ebx
.seg:
        cmp     rbx, [g_nthreads]
        jae     .seg_done
        imul    rax, rbx, WORKER_SIZE
        add     rax, g_workers
        mov     rsi, [rax+W_JRN]
        mov     rdi, [rax+W_JRNEND]
        mov     rbp, rax
.rec:
        cmp     rsi, rdi
        jae     .seg_next
        mov     rcx, [rsi+JRN_ROW]      ; row index
        mov     rax, rcx
        shl     rax, 6
        add     rax, [g_rows]           ; row pointer
        test    cl, SAVE_PERIOD-1       ; only save points produce records
        jnz     .rec_bad
        cmp     qword [rsi+JRN_VER], 1
        jne     .rec_bad
        mov     r10, [rax+ROW_VER]
        cmp     qword [rsi+JRN_VER], r10
        jne     .rec_bad
        mov     r10, [rax+ROW_F0]
        cmp     qword [rsi+JRN_F0], r10
        jne     .rec_bad
        push    rsi
        push    rdi
        call    digest_of
        pop     rdi
        pop     rsi
        cmp     qword [rsi+JRN_MARK], rax
        jne     .rec_bad
        inc     r13
        jmp     .rec_next
.rec_bad:
        inc     r12
.rec_next:
        add     rsi, JRN_SIZE
        jmp     .rec
.seg_next:
        inc     rbx
        jmp     .seg
.seg_done:
        mov     [g_j_badjrn], r12
        mov     [g_j_records], r13

        lea     rcx, [s_k_checked]
        mov     rdx, r14
        call    jx_kv
        lea     rcx, [s_k_badver]
        mov     rdx, [g_j_badver]
        call    jx_kv
        lea     rcx, [s_k_baddig]
        mov     rdx, [g_j_baddig]
        call    jx_kv
        lea     rcx, [s_k_records]
        mov     rdx, r13
        call    jx_kv
        lea     rcx, [s_k_badjrn]
        mov     rdx, r12
        call    jx_kv

        add     rsp, 0x38
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rdi
        pop     rsi
        pop     rbp
        pop     rbx
        ret

;=====================================================================
;  phase 4 - version save latency
;    A save is only: Version+1, Field0 += GOLDEN, one 32-byte journal
;    record appended sequentially. No allocation, no rewrite.
;=====================================================================
phase_vsave:
        push    rbx
        push    rbp
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x38
        lea     rcx, [s_h4]
        call    jx_puts

        mov     rcx, [g_rows_n]
        call    jx_reset_rows
        mov     r15, GOLDEN

        ; warm up
        mov     rsi, [g_rows]
        mov     rbp, [g_scratch]
        mov     rdi, 1024
        call    save_burst
        ; timed: 4 bursts of 1024 saves
        xor     r14, r14                ; total ns
        mov     r13, 4
.burst:
        call    jx_qpc
        mov     rbx, rax
        mov     rsi, [g_rows]
        mov     rbp, [g_scratch]
        mov     rdi, 1024
        call    save_burst
        mov     rcx, rbx
        call    jx_since_ns
        add     r14, rax
        dec     r13
        jnz     .burst

        mov     [g_v_ns], r14
        ; ns per save * 1000 = total_ns*1000 / 4096
        mov     rax, r14
        mov     rcx, 1000
        mul     rcx
        mov     rcx, 4096
        div     rcx
        mov     [g_v_ps], rax

        lea     rcx, [s_k_vsave]
        mov     rdx, [g_v_ps]
        call    jx_kv
        lea     rcx, [s_k_vtotal]
        mov     rdx, [g_v_ns]
        call    jx_kv

        add     rsp, 0x38
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbp
        pop     rbx
        ret

; save_burst: rsi = first row, rbp = journal cursor, rdi = count
;             r15 = GOLDEN
save_burst:
        cmp     rdi, 0
        je      .done
.loop:
        inc     qword [rsi+ROW_VER]
        add     qword [rsi+ROW_F0], r15
        mov     rax, [rsi+ROW_VER]
        mov     rcx, [rsi+ROW_F0]
        mov     [rbp+JRN_ROW], rdi
        mov     [rbp+JRN_VER], rax
        mov     [rbp+JRN_F0], rcx
        mov     [rbp+JRN_MARK], rax
        add     rbp, JRN_SIZE
        add     rsi, ROW_SIZE*8         ; next save point (i%8==0)
        dec     rdi
        jnz     .loop
.done:
        ret

;=====================================================================
;  phase 5 - checkpoint / resume via .jxstate
;    half run -> save state (64B, single WriteFile) -> reload ->
;    continue from the saved row index -> compare with a full run
;=====================================================================
phase_ckpt:
        push    rbx
        push    rbp
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x38
        lea     rcx, [s_h5]
        call    jx_puts

        ; ---- reference: one uninterrupted run ----
        mov     rcx, [g_rows_n]
        call    jx_reset_rows
        xor     ecx, ecx
        mov     rdx, [g_rows_n]
        mov     r8, [g_out]
        mov     r9, [g_jrn]
        call    row_scan
        mov     [g_r_xor], rax
        mov     [g_r_add], rdx
        mov     [g_r_saves], r8

        ; ---- first half ----
        mov     rcx, [g_rows_n]
        call    jx_reset_rows
        mov     r14, [g_rows_n]
        shr     r14, 1
        jnz     .mid
        mov     r14, 1
.mid:
        xor     ecx, ecx
        mov     rdx, r14
        mov     r8, [g_out]
        mov     r9, [g_jrn]
        call    row_scan
        mov     [g_c_next], r14
        mov     [g_c_xor], rax
        mov     [g_c_add], rdx
        mov     [g_c_saves], r8

        ; ---- save state ----
        call    jx_qpc
        mov     r15, rax
        call    state_save
        mov     [g_c_saveok], rax
        mov     rcx, r15
        call    jx_since_ns
        mov     [g_c_savens], rax

        ; ---- reload state (overwrites the shadow registers) ----
        call    jx_qpc
        mov     r15, rax
        call    state_load
        mov     [g_c_loadok], rax
        mov     rcx, r15
        call    jx_since_ns
        mov     [g_c_loadns], rax

        ; ---- resume from the saved row index ----
        mov     rcx, [g_c_next]
        mov     rdx, [g_rows_n]
        sub     rdx, rcx
        mov     r8, rcx
        shl     r8, 3
        add     r8, [g_out]
        ; the journal continues right after the first half's records
        mov     r9, [g_c_next]
        shr     r9, 3
        shl     r9, 5
        add     r9, [g_jrn]
        call    row_scan
        xor     rax, [g_c_xor]
        mov     [g_c_xor2], rax
        add     rdx, [g_c_add]
        mov     [g_c_add2], rdx
        add     r8, [g_c_saves]
        mov     [g_c_saves2], r8

        ; ---- compare against the reference run ----
        xor     r12, r12
        mov     rax, [g_c_xor2]
        cmp     rax, [g_r_xor]
        jne     .mismatch
        mov     rax, [g_c_add2]
        cmp     rax, [g_r_add]
        jne     .mismatch
        mov     rax, [g_c_saves2]
        cmp     rax, [g_r_saves]
        jne     .mismatch
        mov     rax, [g_c_saveok]
        test    rax, rax
        jz      .mismatch
        mov     rax, [g_c_loadok]
        test    rax, rax
        jz      .mismatch
        mov     r12, 1
.mismatch:
        mov     [g_c_match], r12

        lea     rcx, [s_k_ck_row]
        mov     rdx, [g_c_next]
        call    jx_kv
        lea     rcx, [s_k_ck_save]
        mov     rdx, [g_c_savens]
        call    jx_kv
        lea     rcx, [s_k_ck_load]
        mov     rdx, [g_c_loadns]
        call    jx_kv
        lea     rcx, [s_k_ck_match]
        mov     rdx, r12
        call    jx_pass

        add     rsp, 0x38
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbp
        pop     rbx
        ret

;---------------------------------------------------------------------
;  state_save - .jxstate layout (64 bytes, one WriteFile call)
;    +0  magic   +8  next_row  +16 version  +24 xor  +32 add
;    +40 saves   +48 rows_n    +56 FNV-1a over the first 56 bytes
;---------------------------------------------------------------------
state_save:
        push    rbx
        sub     rsp, 0x30
        lea     rbx, [g_state]
        mov     rax, STATE_MAGIC
        mov     [rbx], rax
        mov     rax, [g_c_next]
        mov     [rbx+8], rax
        mov     rax, [g_c_next]
        shr     rax, 3
        mov     [rbx+16], rax
        mov     rax, [g_c_xor]
        mov     [rbx+24], rax
        mov     rax, [g_c_add]
        mov     [rbx+32], rax
        mov     rax, [g_c_saves]
        mov     [rbx+40], rax
        mov     rax, [g_rows_n]
        mov     [rbx+48], rax
        mov     rcx, 0CBF29CE484222325h
        xor     edx, edx
.crc:
        movzx   eax, byte [rbx+rdx]
        xor     rcx, rax
        mov     rax, 100000001B3h
        imul    rcx, rax
        inc     edx
        cmp     edx, 56
        jb      .crc
        mov     [rbx+56], rcx

        lea     rcx, [s_state_path]
        mov     edx, GENERIC_WRITE_
        xor     r8d, r8d
        xor     r9d, r9d
        mov     qword [rsp+0x20], CREATE_ALWAYS_
        mov     qword [rsp+0x28], FILE_ATTR_NORMAL
        call    [k_CreateFileA]
        cmp     rax, INVALID_HANDLE
        je      .fail
        mov     rbx, rax
        mov     rcx, rbx
        lea     rdx, [g_state]
        mov     r8d, 64
        lea     r9, [g_io_bytes]
        mov     qword [rsp+0x20], 0
        call    [k_WriteFile]
        mov     rcx, rbx
        call    [k_CloseHandle]
        mov     eax, 1
        jmp     .out
.fail:
        xor     eax, eax
.out:
        add     rsp, 0x30
        pop     rbx
        ret

;---------------------------------------------------------------------
;  state_load - read .jxstate, verify magic + FNV-1a, restore shadow
;---------------------------------------------------------------------
state_load:
        push    rbx
        sub     rsp, 0x30
        lea     rcx, [s_state_path]
        mov     edx, GENERIC_READ_
        mov     r8d, 1
        xor     r9d, r9d
        mov     qword [rsp+0x20], OPEN_EXISTING_
        mov     qword [rsp+0x28], FILE_ATTR_NORMAL
        call    [k_CreateFileA]
        cmp     rax, INVALID_HANDLE
        je      .fail
        mov     rbx, rax
        mov     rcx, rbx
        lea     rdx, [g_state]
        mov     r8d, 64
        lea     r9, [g_io_bytes]
        mov     qword [rsp+0x20], 0
        call    [k_ReadFile]
        mov     rcx, rbx
        call    [k_CloseHandle]

        lea     rbx, [g_state]
        mov     rax, STATE_MAGIC
        cmp     qword [rbx], rax
        jne     .fail
        mov     rcx, 0CBF29CE484222325h
        xor     edx, edx
.crc:
        movzx   eax, byte [rbx+rdx]
        xor     rcx, rax
        mov     rax, 100000001B3h
        imul    rcx, rax
        inc     edx
        cmp     edx, 56
        jb      .crc
        cmp     rcx, [rbx+56]
        jne     .fail
        mov     rax, [rbx+8]
        mov     [g_c_next], rax
        mov     rax, [rbx+24]
        mov     [g_c_xor], rax
        mov     rax, [rbx+32]
        mov     [g_c_add], rax
        mov     rax, [rbx+40]
        mov     [g_c_saves], rax
        mov     eax, 1
        jmp     .out
.fail:
        xor     eax, eax
.out:
        add     rsp, 0x30
        pop     rbx
        ret

;=====================================================================
;  phase 6 - multiple fallback: recover the generation from Field0
;    Only the row is read; the journal is ignored entirely.
;=====================================================================
phase_gen:
        push    rbx
        push    rbp
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x38
        lea     rcx, [s_h6]
        call    jx_puts

        mov     rbx, [g_rows]
        mov     r15, GOLDEN
        mov     r12, 16
.gen:
        inc     qword [rbx+ROW_VER]
        add     qword [rbx+ROW_F0], r15
        dec     r12
        jnz     .gen

        xor     ecx, ecx
        call    jx_gen_of
        mov     [g_g_gen], rax
        mov     r12, 0
        cmp     rax, [rbx+ROW_VER]
        jne     .verdict
        mov     rcx, GOLDEN
        mul     rcx
        cmp     rax, [rbx+ROW_F0]
        jne     .verdict
        mov     r12, 1
.verdict:
        mov     [g_g_ok], r12
        lea     rcx, [s_k_gen]
        mov     rdx, [g_g_gen]
        call    jx_kv
        lea     rcx, [s_k_genok]
        mov     rdx, r12
        call    jx_pass

        add     rsp, 0x38
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbp
        pop     rbx
        ret

;=====================================================================
;  phase 7 - sequential snapshot to .jxsnap (WriteFile, 1 MB chunks)
;=====================================================================
phase_snap:
        push    rbx
        push    rbp
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x38
        lea     rcx, [s_h7]
        call    jx_puts

        lea     rcx, [s_snap_path]
        mov     edx, GENERIC_WRITE_
        xor     r8d, r8d
        xor     r9d, r9d
        mov     qword [rsp+0x20], CREATE_ALWAYS_
        mov     qword [rsp+0x28], FILE_ATTR_NORMAL
        call    [k_CreateFileA]
        cmp     rax, INVALID_HANDLE
        je      .fail
        mov     rbp, rax
        call    jx_qpc
        mov     r15, rax
        mov     rbx, [g_rows]
        mov     r13, [g_rows_n]
        shl     r13, 6
        xor     r12, r12
.write:
        test    r13, r13
        jz      .close
        mov     r8, 1048576
        cmp     r13, r8
        jae     .chunk
        mov     r8, r13
.chunk:
        mov     rcx, rbp
        mov     rdx, rbx
        lea     r9, [g_io_bytes]
        mov     qword [rsp+0x20], 0
        call    [k_WriteFile]
        test    eax, eax
        jz      .close
        mov     rax, [g_io_bytes]
        test    rax, rax
        jz      .close
        add     rbx, rax
        sub     r13, rax
        add     r12, rax
        jmp     .write
.close:
        mov     rcx, rbp
        call    [k_CloseHandle]
        mov     [g_sn_bytes], r12
        mov     rcx, r15
        call    jx_since_ns
        mov     [g_sn_ns], rax
        mov     r14, 1
        jmp     .report
.fail:
        xor     r14, r14
.report:
        mov     [g_sn_ok], r14
        lea     rcx, [s_k_snapbytes]
        mov     rdx, [g_sn_bytes]
        call    jx_kv
        lea     rcx, [s_k_snapns]
        mov     rdx, [g_sn_ns]
        call    jx_kv
        lea     rcx, [s_k_snapok]
        mov     rdx, r14
        call    jx_pass

        add     rsp, 0x38
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbp
        pop     rbx
        ret

;=====================================================================
;  phase 8 - summary and acceptance verdicts
;=====================================================================
phase_report:
        push    rbx
        push    rbp
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x38
        lea     rcx, [s_h8]
        call    jx_puts

        ; speedup*100 = single_ns*100 / multi_ns
        mov     rax, [g_s_ns]
        mov     rcx, 100
        mul     rcx
        mov     rcx, [g_m_ns]
        test    rcx, rcx
        jnz     .div
        mov     ecx, 1
.div:
        div     rcx
        mov     [g_speedup], rax
        lea     rcx, [s_k_speedup]
        mov     rdx, rax
        call    jx_kv2

        lea     rcx, [s_k_mem]
        mov     rdx, [g_mem]
        shr     rdx, 20
        call    jx_kv

        ; 1) single core >= 10 M rows/s  (rps stored as rows/s*100)
        xor     r12, r12
        cmp     qword [g_s_rps], 1000000000
        jb      .v1
        mov     r12, 1
.v1:
        lea     rcx, [s_t_single]
        mov     rdx, r12
        call    jx_pass

        ; 2) speedup >= 6.5x
        xor     r12, r12
        cmp     qword [g_speedup], 650
        jb      .v2
        mov     r12, 1
.v2:
        lea     rcx, [s_t_speedup]
        mov     rdx, r12
        call    jx_pass

        ; 3) 8-core total < 1/6 of single core
        xor     r12, r12
        cmp     qword [g_speedup], 600
        jb      .v3
        mov     r12, 1
.v3:
        lea     rcx, [s_t_sixth]
        mov     rdx, r12
        call    jx_pass

        ; 4) version save <= 1 us (g_v_ps is in 0.001 ns)
        xor     r12, r12
        cmp     qword [g_v_ps], 1000000
        ja      .v4
        mov     r12, 1
.v4:
        lea     rcx, [s_t_vsave]
        mov     rdx, r12
        call    jx_pass

        ; 5) checkpoint restore <= 10 ms
        xor     r12, r12
        cmp     qword [g_c_loadns], 10000000
        ja      .v5
        mov     r12, 1
.v5:
        lea     rcx, [s_t_ckpt]
        mov     rdx, r12
        call    jx_pass

        ; 6) memory < 200 MB
        xor     r12, r12
        cmp     qword [g_mem], 200*1024*1024
        jae     .v6
        mov     r12, 1
.v6:
        lea     rcx, [s_t_mem]
        mov     rdx, r12
        call    jx_pass

        ; 7) structure + digest + journal all clean
        xor     r12, r12
        cmp     qword [g_j_badver], 0
        jne     .v7
        cmp     qword [g_j_baddig], 0
        jne     .v7
        cmp     qword [g_j_badjrn], 0
        jne     .v7
        mov     r12, 1
.v7:
        lea     rcx, [s_t_verify]
        mov     rdx, r12
        call    jx_pass

        ; 8) sharded result identical to single core
        lea     rcx, [s_t_identical]
        mov     rdx, [g_m_equal]
        call    jx_pass

        ; 9) resume result identical to one-shot run
        lea     rcx, [s_t_ckmatch]
        mov     rdx, [g_c_match]
        call    jx_pass

        ; 10) generation recovered from the row alone
        lea     rcx, [s_t_gen]
        mov     rdx, [g_g_ok]
        call    jx_pass

        ; ---- bandwidth accounting ----
        ; per row the loop moves 64B in (one row) and 8B out (digest),
        ; plus 32B of journal per SAVE_PERIOD rows -> 76B/row
        lea     rcx, [s_h_bw]
        call    jx_puts
        mov     rcx, [g_s_rps]
        call    bw1c
        lea     rcx, [s_k_bw1]
        mov     rdx, rax
        call    jx_kv2
        mov     rcx, [g_m_rps]
        call    bw1c
        lea     rcx, [s_k_bw8]
        mov     rdx, rax
        call    jx_kv2
        ; read-only probe sets the machine's streaming ceiling
        mov     rcx, [g_m_rorps]        ; rows/s * 100
        call    bw64
        lea     rcx, [s_k_bwmax]
        mov     rdx, rax                ; GB/s * 100
        call    jx_kv2
        ; attainable speedup = ceiling / single-core bytes-per-second
        mov     rcx, [g_s_rps]
        call    bw1c                    ; GB/s*100 for 76B/row
        mov     rbx, rax
        mov     rcx, [g_m_rorps]
        call    bw64
        test    rbx, rbx
        jz      .no_ceil
        mov     rcx, 100                ; *100 to keep two decimals
        mul     rcx
        xor     edx, edx
        div     rbx                     ; ceiling / single-core bytes/s
        lea     rcx, [s_k_bwceil]
        mov     rdx, rax
        call    jx_kv2
.no_ceil:
        ; utilisation against the installed single-channel peak.
        ; DDR5-3200 x 8B = 25.6 GB/s.  bw64 gives GB/s*100, so
        ; percent*100 = (GB/s*100) * 10000 / 2560.
        mov     rcx, [g_m_rorps]
        call    bw64
        mov     rcx, 10000
        mul     rcx
        mov     rcx, 2560
        xor     edx, edx
        div     rcx
        lea     rcx, [s_k_bwutil]
        mov     rdx, rax
        call    jx_kv2

        lea     rcx, [s_note1]
        call    jx_puts
        lea     rcx, [s_note2]
        call    jx_puts

        add     rsp, 0x38
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbp
        pop     rbx
        ret

; bw1c: rcx = rows/s*100 -> rax = GB/s*100 assuming 76B/row
bw1c:
        mov     rax, rcx
        mov     rcx, 76
        mul     rcx
        mov     rcx, 1000000000
        xor     edx, edx
        div     rcx
        ret

; bw64: rcx = rows/s*100 -> rax = GB/s*100 assuming 64B/row
bw64:
        mov     rax, rcx
        shl     rax, 6
        mov     rcx, 1000000000
        xor     edx, edx
        div     rcx
        ret

;=====================================================================
;  banner
;=====================================================================
jx_banner:
        push    rbx
        sub     rsp, 0x20
        lea     rcx, [s_banner]
        call    jx_puts
        lea     rcx, [s_nl]
        call    jx_puts
        lea     rcx, [s_k_rows0]
        mov     rdx, [g_rows_n]
        call    jx_kv
        lea     rcx, [s_k_cores]
        mov     rdx, [g_ncores]
        call    jx_kv
        lea     rcx, [s_k_lp]
        mov     rdx, [g_nlp]
        call    jx_kv
        lea     rcx, [s_k_thr0]
        mov     rdx, [g_nthreads]
        call    jx_kv
        lea     rcx, [s_k_tsc]
        mov     rdx, [g_tsc_freq]
        call    jx_kv
        lea     rcx, [s_k_rounds]
        mov     rdx, [g_rounds]
        call    jx_kv
        ; hybrid topology summary: P cores and E cores are not equal
        xor     ebx, ebx
        xor     ebp, ebp
.topo:
        cmp     rbx, [g_ncores]
        jae     .topo_done
        lea     rcx, [g_core_eff]
        cmp     qword [rcx+rbx*8], 0
        je      .topo_next
        inc     rbp
.topo_next:
        inc     rbx
        jmp     .topo
.topo_done:
        lea     rcx, [s_k_pcores]
        mov     rdx, rbp
        call    jx_kv
        mov     rdx, [g_ncores]
        sub     rdx, rbp
        lea     rcx, [s_k_ecores]
        call    jx_kv
        lea     rcx, [s_nl]
        call    jx_puts
        add     rsp, 0x20
        pop     rbx
        ret

;=====================================================================
;  data
;=====================================================================
section '.data' data readable writeable

align 64
g_rows          dq 0
g_out           dq 0
g_jrn           dq 0
g_scratch       dq 0
g_jrn_seg       dq 0
g_rows_n        dq 0
g_ncores        dq 0
g_nlp           dq 0
g_nthreads      dq 0
g_rounds        dq 0
g_done          dq 0
g_shard_mode    dq 0
g_done_evt      dq 0
g_weight_sum    dq 0
g_stdout        dq 0
g_io_bytes      dq 0
g_qpc_val       dq 0
g_tsc_freq      dq 0
g_qpc_freq      dq 0
g_mem           dq 0
g_arg_rows      dq 0
g_arg_threads   dq 0
g_arg_rounds    dq 0

g_s_cyc         dq 0
g_s_ns          dq 0
g_s_rps         dq 0
g_s_gbs         dq 0
g_s_xor         dq 0
g_s_add         dq 0
g_s_saves       dq 0
g_s_rons        dq 0
g_s_rorps       dq 0

g_m_cyc         dq 0
g_m_ns          dq 0
g_m_rps         dq 0
g_m_gbs         dq 0
g_m_slow        dq 0
g_m_xor         dq 0
g_m_add         dq 0
g_m_saves       dq 0
g_m_equal       dq 0
g_m_rons        dq 0
g_m_rorps       dq 0

g_j_badver      dq 0
g_j_baddig      dq 0
g_j_badjrn      dq 0
g_j_checked     dq 0
g_j_records     dq 0

g_v_ns          dq 0
g_v_ps          dq 0

g_r_xor         dq 0
g_r_add         dq 0
g_r_saves       dq 0
g_c_next        dq 0
g_c_xor         dq 0
g_c_add         dq 0
g_c_saves       dq 0
g_c_xor2        dq 0
g_c_add2        dq 0
g_c_saves2      dq 0
g_c_saveok      dq 0
g_c_loadok      dq 0
g_c_savens      dq 0
g_c_loadns      dq 0
g_c_match       dq 0

g_g_gen         dq 0
g_g_ok          dq 0

g_sn_bytes      dq 0
g_sn_ns         dq 0
g_sn_ok         dq 0

g_speedup       dq 0

align 64
g_core_masks    dq MAX_WORKERS dup(0)
g_core_eff      dq MAX_WORKERS dup(0)
g_threads       dq MAX_WORKERS dup(0)
align 64
g_workers       rb MAX_WORKERS*WORKER_SIZE
align 64
g_state         rb 64
g_numbuf        rb 128

s_nl            db 13,10,0
s_colon         db ': ',0
s_dot           db '.',0
s_0x            db '0x',0
s_pass          db 'PASS',0
s_miss          db 'MISS',0
s_state_path    db '.jxstate',0
s_snap_path     db '.jxsnap',0
s_banner        db '=== Jixiang Row Runtime  (FASM / Win64 x64) ===',13,10,0
s_oom           db 'FATAL: VirtualAlloc failed',0

s_h1            db '[1] single-core shadow scan (RSI, forward only)',13,10,0
s_h2            db '[2] multi-core sharded scan (private buffers, pinned)',13,10,0
s_h3            db '[3] full verification (row layout / version / journal)',13,10,0
s_h4            db '[4] version-save latency (Version+1 + journal append)',13,10,0
s_h5            db '[5] checkpoint / resume (.jxstate)',13,10,0
s_h6            db '[6] multiple fallback (generation from Field0)',13,10,0
s_h7            db '[7] sequential snapshot (.jxsnap)',13,10,0
s_h8            db '[8] summary',13,10,0

s_k_rows0       db '  rows',0
s_k_cores       db '  physical cores',0
s_k_lp          db '  logical processors',0
s_k_thr0        db '  worker threads',0
s_k_tsc         db '  TSC (Hz)',0
s_k_rounds      db '  rounds',0
s_k_xor         db '  accumulator xor  ',0
s_k_add         db '  accumulator add  ',0
s_k_pcores      db '  P cores',0
s_k_ecores      db '  E cores',0
s_h_bw          db '[9] bandwidth accounting (64B in + 8B out + 32B/8 journal)',13,10,0
s_k_bw1         db '  1-core bytes GB/s',0
s_k_bw8         db '  8-core bytes GB/s',0
s_k_bwmax       db '  ceiling GB/s (8c read-only)',0
s_k_bwceil      db '  attainable speedup (x)',0
s_k_bwutil      db '  read BW use vs 25.6GB/s (%)',0
s_k_eff         db '  efficiency classes',0
s_k_mrows_ro    db '  read-only Mrows/s',0
s_k_cpus        db '  worker CPUs',0
s_sp            db ' ',0
s_k_mrows       db '  Mrows/s',0
s_k_gbs         db '  GB/s (64B/row)',0
s_k_cycles      db '  TSC cycles',0
s_k_saves       db '  version saves',0
s_k_ns          db '  elapsed (ns)',0
s_k_threads     db '  threads used',0
s_k_slowest     db '  slowest shard (cycles)',0
s_k_identical   db '  identical to 1-core',0
s_k_checked     db '  rows verified',0
s_k_badver      db '  layout errors',0
s_k_baddig      db '  digest errors',0
s_k_records     db '  journal records',0
s_k_badjrn      db '  journal errors',0
s_k_vsave       db '  save latency (0.001 ns)',0
s_k_vtotal      db '  total (ns)',0
s_k_ck_row      db '  resume row index',0
s_k_ck_save     db '  state save (ns)',0
s_k_ck_load     db '  state load (ns)',0
s_k_ck_match    db '  resume == one-shot',0
s_k_gen         db '  recovered generation',0
s_k_genok       db '  generation check',0
s_k_snapbytes   db '  snapshot bytes',0
s_k_snapns      db '  snapshot (ns)',0
s_k_snapok      db '  snapshot written',0
s_k_speedup     db '  speedup (x)',0
s_k_mem         db '  footprint (MB)',0

s_t_single      db '  [target] 1 core >= 10 Mrows/s',0
s_t_speedup     db '  [target] speedup >= 6.5x',0
s_t_sixth       db '  [target] 8 cores < 1/6 of 1 core',0
s_t_vsave       db '  [target] save <= 1 us',0
s_t_ckpt        db '  [target] resume <= 10 ms',0
s_t_mem         db '  [target] footprint < 200 MB',0
s_t_verify      db '  [target] layout + journal clean',0
s_t_identical   db '  [target] shards == 1 core',0
s_t_ckmatch     db '  [target] resume == one-shot',0
s_t_gen         db '  [target] generation recoverable',0

s_note1 db '  note: L1/L2 hit rate and branch-prediction rate need ETW or a',13,10,0
s_note2 db '        kernel driver; this program does not fabricate them.',13,10,0

;=====================================================================
;  imports (kernel32 only)
;=====================================================================
section '.idata' import data readable writeable

  dd 0,0,0,RVA kern_name,RVA kern_table
  dd 0,0,0,0,0

kern_table:
  k_ExitProcess               dq RVA _ExitProcess
  k_GetStdHandle              dq RVA _GetStdHandle
  k_WriteFile                 dq RVA _WriteFile
  k_ReadFile                  dq RVA _ReadFile
  k_CreateFileA               dq RVA _CreateFileA
  k_CloseHandle               dq RVA _CloseHandle
  k_VirtualAlloc              dq RVA _VirtualAlloc
  k_VirtualFree               dq RVA _VirtualFree
  k_QueryPerformanceCounter   dq RVA _QueryPerformanceCounter
  k_QueryPerformanceFrequency dq RVA _QueryPerformanceFrequency
  k_GetLogicalProcessorInformationEx dq RVA _GetLogicalProcessorInformationEx
  k_GetSystemInfo             dq RVA _GetSystemInfo
  k_CreateThread              dq RVA _CreateThread
  k_CreateEventW              dq RVA _CreateEventW
  k_SetEvent                  dq RVA _SetEvent
  k_ResetEvent                dq RVA _ResetEvent
  k_WaitForSingleObject       dq RVA _WaitForSingleObject
  k_SetThreadAffinityMask     dq RVA _SetThreadAffinityMask
  k_SwitchToThread            dq RVA _SwitchToThread
  k_GetCommandLineA           dq RVA _GetCommandLineA
  k_SetConsoleOutputCP        dq RVA _SetConsoleOutputCP
  k_GetCurrentProcessorNumber dq RVA _GetCurrentProcessorNumber
  dq 0

kern_name db 'KERNEL32.DLL',0

align 8
_ExitProcess dw 0
  db 'ExitProcess',0
align 8
_GetStdHandle dw 0
  db 'GetStdHandle',0
align 8
_WriteFile dw 0
  db 'WriteFile',0
align 8
_ReadFile dw 0
  db 'ReadFile',0
align 8
_CreateFileA dw 0
  db 'CreateFileA',0
align 8
_CloseHandle dw 0
  db 'CloseHandle',0
align 8
_VirtualAlloc dw 0
  db 'VirtualAlloc',0
align 8
_VirtualFree dw 0
  db 'VirtualFree',0
align 8
_QueryPerformanceCounter dw 0
  db 'QueryPerformanceCounter',0
align 8
_QueryPerformanceFrequency dw 0
  db 'QueryPerformanceFrequency',0
align 8
_GetLogicalProcessorInformationEx dw 0
  db 'GetLogicalProcessorInformationEx',0
align 8
_GetSystemInfo dw 0
  db 'GetSystemInfo',0
align 8
_CreateThread dw 0
  db 'CreateThread',0
align 8
_CreateEventW dw 0
  db 'CreateEventW',0
align 8
_SetEvent dw 0
  db 'SetEvent',0
align 8
_ResetEvent dw 0
  db 'ResetEvent',0
align 8
_WaitForSingleObject dw 0
  db 'WaitForSingleObject',0
align 8
_SetThreadAffinityMask dw 0
  db 'SetThreadAffinityMask',0
align 8
_SwitchToThread dw 0
  db 'SwitchToThread',0
align 8
_GetCommandLineA dw 0
  db 'GetCommandLineA',0
align 8
_SetConsoleOutputCP dw 0
  db 'SetConsoleOutputCP',0
align 8
_GetCurrentProcessorNumber dw 0
  db 'GetCurrentProcessorNumber',0
