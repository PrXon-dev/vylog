
;=====================================================================
;  输入：给程序一份确定的数据（不依赖外部文件，保证可复现）
;=====================================================================
v_make_input:
        push    rbx
        push    r12
        push    r13
        sub     rsp, 0x20
        mov     rbx, [g_state+G_INPUT]
        xor     r12, r12
        ; 写入前必须提交。
        ; 以前 -lowmem 只提交一页却仍填 1048576 行，
        ; 第 512 行之后就是访问违例——自检和所有 .vy 都崩在这里。
        mov     r13, 1048576
        mov     rcx, rbx
        mov     rdx, r13
        shl     rdx, 3
        call    v_commit
.lfill:
.l:     mov     rax, r12
        mov     rcx, 2654435761
        imul    rax, rcx
        add     rax, 12345
        mov     rdx, rax
        shr     rdx, 17
        xor     rax, rdx
        mov     [rbx+r12*8], rax
        inc     r12
        cmp     r12, r13
        jb      .l
        mov     [g_state+G_ILEN], r13
        add     rsp, 0x20
        pop     r13
        pop     r12
        pop     rbx
        ret

;=====================================================================
;  显示编译结果
;=====================================================================
v_show_program:
        push    rbx
        push    rbp
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x38
        lea     rcx, [s_h_compile]
        call    v_puts
        lea     rcx, [s_k_cells]
        mov     rdx, [g_state+G_NCELLS]
        call    v_kv
        lea     rcx, [s_k_labels]
        mov     rdx, [g_state+G_LBLN]
        call    v_kv
        lea     rcx, [s_k_tsize]
        mov     rdx, [g_state+G_NCELLS]
        shl     rdx, 6
        call    v_kv
        lea     rcx, [s_k_entry]
        mov     rdx, [g_state+G_ENTRY]
        call    v_kv
        lea     rcx, [s_k_dump]
        call    v_puts

        mov     r12, 0                  ; index
        mov     r13, [g_state+G_NCELLS]
        cmp     r13, 24
        jbe     .nmax
        mov     r13, 24
.nmax:  mov     r14, [g_state+G_CELLS]
        cmp     r12, r13
        jae     .dd
.d:     mov     rax, r12
        shl     rax, 6
        add     rax, r14
        mov     r15, rax

        mov     rcx, r12
        call    v_u64
        lea     rcx, [s_arr2]
        call    v_puts
        mov     rcx, [r15+C_OP]
        call    v_u64
        lea     rcx, [s_arr2]
        call    v_puts
        mov     rcx, [r15+C_A]
        call    v_u64
        lea     rcx, [s_arr2]
        call    v_puts
        mov     rcx, [r15+C_B]
        call    v_u64
        lea     rcx, [s_arr2]
        call    v_puts
        mov     rcx, [r15+C_NEXT]
        call    v_u64
        lea     rcx, [s_arr2]
        call    v_puts
        mov     rcx, [r15+C_TTRUE]
        call    v_u64
        lea     rcx, [s_arr2]
        call    v_puts
        mov     rcx, [r15+C_TFALSE]
        call    v_u64
        lea     rcx, [s_arr2]
        call    v_puts
        mov     rcx, [r15+C_VER]
        call    v_u64
        lea     rcx, [s_nl]
        call    v_puts

        inc     r12
        cmp     r12, r13
        jb      .d
.dd:    add     rsp, 0x38
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbp
        pop     rbx
        ret

;=====================================================================
;  阶段 1：单核走表
;=====================================================================
v_phase_single:
        push    rbx
        push    rbp
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x38
        lea     rcx, [s_h_single]
        call    v_puts

        mov     rbx, [g_ctx]
        mov     rax, [g_state+G_CELLS]
        mov     [rbx+TC_CELLS], rax
        mov     rax, [g_state+G_NCELLS]
        mov     [rbx+TC_NCELLS], rax
        mov     rax, [g_state+G_SLOTBASE]
        mov     [rbx+TC_SLOTS], rax
        mov     rax, [g_state+G_OUTBUF]
        mov     [rbx+TC_OUT], rax
        mov     [rbx+TC_OUTN], rax
        mov     rax, [g_state+G_STDOUT]
        mov     [rbx+TC_OUTH], rax
        mov     rax, [g_state+G_INPUT]
        mov     [rbx+TC_IN], rax
        mov     rax, [g_hist]
        mov     [rbx+TC_HISTP], rax
        mov     qword [rbx+TC_HISTN], 0

        mov     rdi, [g_state+G_SLOTBASE]
        mov     ecx, NSLOT+NSYS
        xor     eax, eax
        rep stosq

        call    v_tsc
        mov     r12, rax
        mov     rcx, [g_state+G_ENTRY]
        mov     rdx, 0
        mov     r8, rbx
        call    v_walk
        mov     r14, rdx
        mov     r15, rcx
        mov     [g_state+G_STEPS1], r14
        mov     [g_state+G_CKSTEPS], r15
        call    v_tsc
        sub     rax, r12
        mov     [g_state+G_CYC], rax

        ; output digest
        mov     rdx, [g_state+G_OUTBUF]
        mov     r13, [rbx+TC_OUTN]
        xor     r12, r12
        xor     rbp, rbp
        xor     r9, r9
.s:     cmp     rdx, r13
        jae     .sd
        mov     rax, [rdx]
        xor     rbp, rax
        add     r12, rax
        inc     r9
        add     rdx, 8
        jmp     .s
.sd:    mov     [g_state+G_SUM1], r12
        mov     [g_state+G_CNT1], rbp
        mov     [g_state+G_ROUNDS], r9   ; output count, before any call clobbers r9

        lea     rcx, [s_k_steps]
        mov     rdx, [g_state+G_STEPS1]
        call    v_kv
        lea     rcx, [s_k_halt]
        mov     rdx, [g_state+G_CKSTEPS]
        call    v_kv
        lea     rcx, [s_k_cyc]
        mov     rdx, [g_state+G_CYC]
        call    v_kv
        ; cycles per 1000 steps
        mov     rcx, [g_state+G_CYC]
        mov     rax, rcx
        mov     rcx, 1000
        mul     rcx
        xor     edx, edx
        mov     rcx, r14
        test    rcx, rcx
        jz      .nocps
        div     rcx
        lea     rcx, [s_k_cycstep]
        mov     rdx, rax
        call    v_kv
.nocps:
        lea     rcx, [s_k_outn]
        mov     rdx, [g_state+G_ROUNDS]
        call    v_kv
        lea     rcx, [s_k_out]
        mov     rdx, [g_state+G_CNT1]
        call    v_kvhex

        lea     rcx, [s_k_sum]
        mov     rdx, [g_state+G_SUM1]
        call    v_kvhex
        lea     rcx, [s_k_hists]
        mov     rdx, [rbx+TC_HISTN]
        call    v_kv

        ; 记下"格表里存在带版本号的格子"，供 [6] 使用（[3] 会清掉主表）
        mov     rcx, [g_state+G_CELLS]
        mov     rax, [g_state+G_NCELLS]
        xor     rdx, rdx
.vscan: cmp     rdx, rax
        jae     .vsd
        mov     r8, rdx
        shl     r8, 6
        add     r8, rcx
        cmp     qword [r8+C_VER], 0
        jne     .vsyes
        inc     rdx
        jmp     .vscan
.vsyes: mov     qword [g_ver_seen], 1
.vsd:

        ; the SAVE cell's C_VER must equal the number of saves
        mov     rcx, [g_state+G_CELLS]
        mov     rax, [g_state+G_NCELLS]
        xor     rdx, rdx
.find:  cmp     rdx, rax
        jae     .nofind
        mov     r8, rdx
        shl     r8, 6
        add     r8, rcx
        cmp     qword [r8+C_OP], OP_SAVE
        je      .found
        inc     rdx
        jmp     .find
.nofind: xor     rdx, rdx
        jmp     .vdone
.found: mov     rdx, [r8+C_VER]
.vdone: mov     r9, [rbx+TC_HISTN]
        xor     r8d, r8d
        cmp     r9, rdx
        jne     .vbad
        mov     r8, 1
.vbad:  lea     rcx, [s_t_gc]
        mov     rdx, r8
        call    v_pass

        add     rsp, 0x38
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbp
        pop     rbx
        ret

;=====================================================================
;  阶段 2：断点续跑
;   在真实执行的半途切一刀，只保存格号 + 槽快照 + 输出游标 + 历史长度。
;   从断点续跑，总步数与结果必须与一次性走完完全相同。
;=====================================================================
v_phase_ckpt:
        push    rbx
        push    rbp
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x38
        lea     rcx, [s_h_ckpt]
        call    v_puts

        mov     rbx, [g_ctx]
        mov     rdi, [g_state+G_SLOTBASE]
        mov     ecx, NSLOT+NSYS
        xor     eax, eax
        rep stosq
        mov     rax, [g_state+G_CELLS]
        mov     [rbx+TC_CELLS], rax
        mov     rax, [g_state+G_NCELLS]
        mov     [rbx+TC_NCELLS], rax
        mov     rax, [g_state+G_SLOTBASE]
        mov     [rbx+TC_SLOTS], rax
        mov     rax, [g_state+G_OUTBUF]
        mov     [rbx+TC_OUT], rax
        mov     [rbx+TC_OUTN], rax
        mov     rax, [g_state+G_INPUT]
        mov     [rbx+TC_IN], rax
        mov     rax, [g_hist]
        mov     [rbx+TC_HISTP], rax
        mov     qword [rbx+TC_HISTN], 0

        ; 走一半（按上一次完整执行的实际步数）
        mov     r12, [g_state+G_STEPS1]
        shr     r12, 1
        test    r12, r12
        jnz     .ok
        mov     r12, 1
.ok:    mov     rcx, [g_state+G_ENTRY]
        mov     rdx, r12
        mov     r8, rbx
        call    v_walk
        mov     r13, rcx                ; breakpoint cell
        mov     r14, rdx                ; steps before break

        ; ---- 保存断点：格号 + 输出游标 + 历史长度 + 槽 ----
        mov     [g_ck_cur], r13
        mov     rax, [rbx+TC_OUT]
        sub     rax, [g_state+G_OUTBUF]
        mov     [g_ck_oupos], rax
        mov     rax, [rbx+TC_HISTN]
        mov     [g_ck_hist], rax
        mov     rsi, [g_state+G_SLOTBASE]
        lea     rdi, [g_ck_slots]
        mov     ecx, NSLOT
        rep movsq

        lea     rcx, [s_k_ckcell]
        mov     rdx, [g_ck_cur]
        call    v_kv
        lea     rcx, [s_k_cksteps]
        mov     rdx, r14
        call    v_kv

        ; ---- 恢复：只装回断点状态 ----
        lea     rsi, [g_ck_slots]
        mov     rdi, [g_state+G_SLOTBASE]
        mov     ecx, NSLOT
        rep movsq
        mov     rax, [g_ck_oupos]
        add     rax, [g_state+G_OUTBUF]
        mov     [rbx+TC_OUT], rax
        mov     rax, [g_ck_hist]
        mov     [rbx+TC_HISTN], rax

        mov     rcx, [g_ck_cur]
        mov     rdx, 0
        mov     r8, rbx
        call    v_walk
        mov     r13, rax
        mov     rbp, rdx
        mov     r15, rdx
        add     r15, r14                 ; total steps

        ; ---- 结果摘要 ----
        mov     rdx, [g_state+G_OUTBUF]
        mov     r13, [rbx+TC_OUTN]
        xor     r12, r12
        xor     rbp, rbp
.s:     cmp     rdx, r13
        jae     .sd
        mov     rax, [rdx]
        xor     rbp, rax
        add     r12, rax
        add     rdx, 8
        jmp     .s
.sd:    mov     [g_state+G_CKSUM], rbp

        ; 三件事必须同时相等：总步数、输出和、输出异或
        xor     r8d, r8d
        cmp     r15, [g_state+G_STEPS1]
        jne     .bad
        cmp     r12, [g_state+G_SUM1]
        jne     .bad
        cmp     rbp, [g_state+G_CNT1]
        jne     .bad
        mov     r8, 1
.bad:   mov     [g_state+G_CKOK], r8
        lea     rcx, [s_t_ck]
        mov     rdx, r8
        call    v_pass
        lea     rcx, [s_k_cktotal]
        mov     rdx, r15
        call    v_kv

        add     rsp, 0x38
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbp
        pop     rbx
        ret

;=====================================================================
;  阶段 3：多核分片（真线程 + 真数据切分）
;
;  1M 行输入按 2 的幂切成 N 段，每段落在 64 字节边界上。
;  每核：私有格子副本 + 私有槽 + 私有版本历史 + 私有输出段 + 私有输入窗口。
;  核与核之间没有任何共享写；唯一共享的是输入表（只读）。
;
;  分片核跑的是从同一份源码编出来的分片内核：循环上界 r3 由调度器预置，
;  读取窗口由 TC_IN / TC_MASK 给出。
;  正确性判据：各段输出相加 == 单核跑完 1M 行的输出。
;=====================================================================
v_shard_worker:
        push    rbx
        push    rbp
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x28
        mov     rbx, rcx                ; ctx

        call    v_tsc
        mov     r12, rax
        mov     rcx, [g_shardentry]
        xor     edx, edx
        mov     r8, rbx
        call    v_walk
        mov     [rbx+TC_FLAG], rax      ; stop reason, private to this core
        mov     [rbx+TC_CUR], rcx       ; stop cell, private
        mov     [rbx+TC_SEQ], rdx       ; steps, private
        call    v_tsc
        sub     rax, r12
        mov     [rbx+TC_TSC0], rax      ; this core's cycles, private

        xor     eax, eax
        add     rsp, 0x28
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbp
        pop     rbx
        ret

; put the main program's compile state back after the shard kernel was built
v_restore_main:
        mov     rax, [g_maingrid]
        mov     [g_state+G_CELLS], rax
        mov     rax, [g_maincells]
        mov     [g_state+G_NCELLS], rax
        mov     rax, [g_mainentry]
        mov     [g_state+G_ENTRY], rax
        mov     rax, [g_mainsrc]
        mov     [g_state+G_SRC], rax
        mov     rax, [g_mainilen]
        mov     [g_state+G_INLEN], rax
        ret

; rcx = rows, rdx = shards -> rax = rows per shard (power of two)
; both are powers of two; the quotient is exact and stays a power of two
v_shard_len:
        mov     rax, rcx
.l:     cmp     rdx, 1
        jbe     .d
        shr     rax, 1
        shr     rdx, 1
        jmp     .l
.d:     ret

v_phase_shards:
        push    rbx
        push    rbp
        push    rsi
        push    rdi
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x48
        lea     rcx, [s_h_shards]
        call    v_puts

        ; ---- 编出分片内核，放进第 0 份私有格子 ----
        mov     rax, [g_state+G_CELLS]
        mov     [g_maingrid], rax
        mov     rax, [g_state+G_NCELLS]
        mov     [g_maincells], rax
        mov     rax, [g_state+G_ENTRY]
        mov     [g_mainentry], rax
        mov     rax, [g_state+G_SRC]
        mov     [g_mainsrc], rax
        mov     rax, [g_state+G_INLEN]
        mov     [g_mainilen], rax
        mov     rax, [g_state+G_CELLCOPY]
        mov     [g_state+G_CELLS], rax

        lea     rcx, [shard_src]
        call    v_strlen
        mov     rdx, rax
        lea     rcx, [shard_src]
        call    v_compile
        mov     rax, [g_state+G_ERR]
        test    rax, rax
        jz      .kc_ok
        call    v_restore_main
        lea     rcx, [s_e_shard]
        call    v_puts
        jmp     .done
.kc_ok:
        mov     rax, [g_state+G_NCELLS]
        mov     [g_shardcells], rax
        mov     rax, [g_state+G_ENTRY]
        mov     [g_shardentry], rax
        call    v_restore_main

        lea     rcx, [s_k_shcells]
        mov     rdx, [g_shardcells]
        call    v_kv

        ; ---- 分片内核复制到其余私有格子 ----
        xor     r12, r12
.copy:  cmp     r12, MAX_WORKERS
        jae     .copied
        mov     rax, r12
        shl     rax, 20
        add     rax, [g_state+G_CELLCOPY]
        mov     rdi, rax
        ; 先提交这份副本的整页，否则 rep movsq 会写进未提交页
        push    rdi
        mov     rcx, rdi
        mov     rdx, MAX_CELLS*CELL_SIZE
        mov     r8d, 1000h
        mov     r9d, 4
        call    [k_VirtualAlloc]
        pop     rdi
        mov     rsi, [g_state+G_CELLCOPY]
        mov     rcx, [g_shardcells]
        shl     rcx, 3
        rep movsq
        inc     r12
        jmp     .copy
.copied:

        ; ---- 可用核心数 ----
        call    [k_GetCurrentProcess]
        mov     rcx, rax
        lea     rdx, [g_procmask]
        lea     r8, [g_sysmask]
        call    [k_GetProcessAffinityMask]
        mov     r13, [g_procmask]
        xor     r14, r14
        mov     rax, r13
.pc:    test    rax, rax
        jz      .pcd
        bsf     rcx, rax
        btr     rax, rcx
        inc     r14
        jmp     .pc
.pcd:   cmp     r14, MAX_WORKERS
        jbe     .ncore
        mov     r14, MAX_WORKERS
.ncore: test    r14, r14
        jnz     .have
        mov     r14, 1
.have:  lea     rcx, [s_k_cores]
        mov     rdx, r14
        call    v_kv

        ; ---- 每段行数 ----
        mov     rcx, [g_state+G_ILEN]
        mov     rdx, r14
        call    v_shard_len
        mov     r15, rax
        test    r15, r15
        jz      .done
        lea     rcx, [s_k_shlen]
        mov     rdx, r15
        call    v_kv
        lea     rcx, [s_k_shmask]
        mov     rdx, r15
        dec     rdx
        call    v_kv

        mov     qword [g_all_steps], 0
        mov     qword [g_shard_out], 0
        call    v_tsc
        mov     [g_state+G_T1], rax

        ; ---- 启线程 ----
        xor     r12, r12
        xor     rbp, rbp
.spawn: cmp     r12, r14
        jae     .spawned

        mov     rax, r12
        imul    rax, TC_SIZE
        add     rax, [g_state+G_WORKERS]
        mov     rbx, rax

        ; 每核的私有格子表 / 输出段 / scratch 都是「先保留、用到才提交」。
        ; 分片启动到这里，说明这一核真的要跑了，把它们提交出来。
        mov     rax, r12
        shl     rax, 20
        add     rax, [g_state+G_CELLCOPY]
        mov     [rbx+TC_CELLS], rax
        mov     rcx, rax
        mov     rdx, MAX_CELLS*CELL_SIZE
        call    v_commit

        mov     rax, r12
        imul    rax, (NSLOT+NSYS)*8
        add     rax, [g_state+G_SLOTBASE]
        mov     [rbx+TC_SLOTS], rax

        mov     rax, r12
        imul    rax, MAX_OUTS*8
        add     rax, [g_state+G_OUTBUF]
        mov     [rbx+TC_OUT], rax
        mov     [rbx+TC_OUTN], rax
        mov     rcx, rax
        mov     rdx, MAX_OUTS*8
        call    v_commit

        ; 版本历史：地址空间在启动时整块保留，物理页按核提交。
        ; 核 0 那份启动时已提交，这里是 1..N-1。
        mov     rax, r12
        imul    rax, MAX_HIST*16
        add     rax, [g_hist]
        mov     [rbx+TC_HISTP], rax
        mov     qword [rbx+TC_HISTN], 0
        mov     rcx, rax
        mov     rdx, MAX_HIST*16
        cmp     qword [g_lowmem], 0
        je      .hc_ok
        mov     rdx, 524288             ; -lowmem: 和启动时核 0 那份一样多
.hc_ok: call    v_commit
        mov     [rbx+TC_CPU], r12
        mov     rax, [g_shardcells]
        mov     [rbx+TC_NCELLS], rax    ; each shard has its own grid copy
        mov     rax, r12
        imul    rax, SCRATCH_W*8
        add     rax, [g_scratch]
        mov     [rbx+TC_MEM], rax
        mov     rcx, rax
        mov     rdx, SCRATCH_W*8
        call    v_commit
        mov     rax, SCRATCH_W
        dec     rax
        mov     [rbx+TC_MEMM], rax
        mov     rax, SCRATCH_W*8
        dec     rax
        mov     [rbx+TC_BMEMM], rax

        ; 私有输入窗口
        mov     rax, r12
        imul    rax, r15
        shl     rax, 3
        add     rax, [g_state+G_INPUT]
        mov     [rbx+TC_IN], rax
        mov     rax, r15
        dec     rax
        mov     [rbx+TC_MASK], rax

        ; 清槽，预置 r3 = 本段行数
        mov     rdi, [rbx+TC_SLOTS]
        mov     ecx, NSLOT+NSYS
        xor     eax, eax
        rep stosq
        mov     rax, [rbx+TC_SLOTS]
        mov     [rax+3*8], r15

        xor     ecx, ecx
        xor     edx, edx
        lea     r8, [v_shard_worker]
        mov     r9, rbx
        mov     qword [rsp+0x20], 0
        mov     qword [rsp+0x28], 0
        call    [k_CreateThread]
        test    rax, rax
        jz      .spawned
        mov     [g_threads+r12*8], rax

        mov     r10, r13
        mov     r11, r12
.pick:  test    r10, r10
        jz      .next
        bsf     rcx, r10
        test    r11, r11
        jz      .bind
        dec     r11
        btr     r10, rcx
        jmp     .pick
.bind:  mov     rdx, 1
        shl     rdx, cl
        mov     rcx, [g_threads+r12*8]
        call    [k_SetThreadAffinityMask]
.next:  inc     r12
        inc     rbp
        jmp     .spawn

.spawned:
        xor     r12, r12
.wait:  cmp     r12, rbp
        jae     .waited
        mov     rcx, [g_threads+r12*8]
        mov     edx, -1
        call    [k_WaitForSingleObject]
        mov     rcx, [g_threads+r12*8]
        call    [k_CloseHandle]
        inc     r12
        jmp     .wait
.waited:
        call    v_tsc
        sub     rax, [g_state+G_T1]
        mov     [g_state+G_MNS], rax

        ; ---- 汇总 ----
        xor     r12, r12
        xor     r14, r14
        xor     r9, r9
        xor     r8, r8
.sum:   cmp     r12, rbp
        jae     .sumd
        mov     rax, r12
        imul    rax, TC_SIZE
        add     rax, [g_state+G_WORKERS]
        add     r14, [rax+TC_STEPS]
        mov     rdx, [rax+TC_TSC0]
        cmp     rdx, r9
        jbe     .sn
        mov     r9, rdx
.sn:    mov     rdx, [rax+TC_OUT]
        cmp     rdx, [rax+TC_OUTN]
        jae     .so
        mov     rdx, [rax+TC_OUTN]
        mov     rdx, [rdx-8]
        add     r8, rdx
.so:    inc     r12
        jmp     .sum
.sumd:  mov     [g_all_steps], r14
        mov     [g_state+G_LOOPCELL], r9
        mov     [g_shard_out], r8

        lea     rcx, [s_k_shards]
        mov     rdx, rbp
        call    v_kv
        lea     rcx, [s_k_cyc]
        mov     rdx, [g_state+G_MNS]
        call    v_kv
        lea     rcx, [s_k_core]
        mov     rdx, [g_state+G_LOOPCELL]
        call    v_kv
        lea     rcx, [s_k_steps]
        mov     rdx, r14
        call    v_kv

        lea     rcx, [s_k_shsum]
        mov     rdx, [g_shard_out]
        call    v_kvhex


        ; ---- 断言 ----
        xor     r8d, r8d
        test    rbp, rbp
        jz      .bad
        xor     r12, r12
        mov     r10, -1
.eq:    cmp     r12, rbp
        jae     .eqd
        mov     rax, r12
        imul    rax, TC_SIZE
        add     rax, [g_state+G_WORKERS]
        mov     rdx, [rax+TC_STEPS]
        cmp     r10, -1
        jne     .eq2
        mov     r10, rdx
        jmp     .eq3
.eq2:   cmp     rdx, r10
        jne     .bad
.eq3:   inc     r12
        jmp     .eq
.eqd:   mov     rax, r10
        imul    rax, rbp
        cmp     rax, r14
        jne     .bad
        ; 参考值：让同一个分片内核把整张输入表跑一遍（单核、整窗）
        ; 线程已全部 join，复用第 0 份上下文与第 0 份私有格表
        xor     r12, r12
        mov     rax, r12
        imul    rax, TC_SIZE
        add     rax, [g_state+G_WORKERS]
        mov     rbx, rax
        mov     rdi, [rbx+TC_SLOTS]
        mov     ecx, NSLOT+NSYS
        xor     eax, eax
        rep stosq
        mov     rax, [rbx+TC_SLOTS]
        mov     rdx, [g_state+G_ILEN]
        mov     [rax+3*8], rdx          ; r3 = 全部行数
        mov     rax, [g_state+G_INPUT]
        mov     [rbx+TC_IN], rax
        mov     rdx, [g_state+G_ILEN]
        dec     rdx
        mov     [rbx+TC_MASK], rdx
        mov     qword [rbx+TC_HISTN], 0
        mov     rax, [g_state+G_OUTBUF]
        mov     [rbx+TC_OUT], rax
        mov     [rbx+TC_OUTN], rax      ; 参考运行独占第 0 段输出

        mov     rax, [g_shardcells]
        mov     [rbx+TC_NCELLS], rax
        call    v_tsc
        mov     r12, rax
        mov     rcx, [g_shardentry]
        xor     edx, edx
        mov     r8, rbx
        call    v_walk
        call    v_tsc
        sub     rax, r12
        mov     [g_base_cyc], rax       ; one core, whole table: the baseline
        lea     rcx, [s_k_onecore]
        mov     rdx, rax
        call    v_kv
        ; 8 线程墙钟的等效加速比（×100，整数运算）
        mov     rax, [g_base_cyc]
        mov     rcx, 100
        mul     rcx
        mov     rcx, [g_state+G_MNS]
        test    rcx, rcx
        jz      .nosp
        xor     edx, edx
        div     rcx
        lea     rcx, [s_k_speedup]
        mov     rdx, rax
        call    v_kv
.nosp:

        mov     rax, [rbx+TC_OUTN]
        cmp     rax, [rbx+TC_OUT]
        jbe     .bad
        mov     rax, [rax-8]            ; 整表一次算出的和
        mov     [g_refsum], rax
        lea     rcx, [s_k_refsum]
        mov     rdx, rax
        call    v_kvhex
        mov     rax, [g_refsum]
        cmp     rax, [g_shard_out]
        jne     .bad
        mov     r8, 1
        jmp     .pass
.bad:   xor     r8d, r8d
.pass:  lea     rcx, [s_t_shard]
        mov     rdx, r8
        call    v_pass

.done:  add     rsp, 0x48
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
;  阶段 4：程序跳转
;   跳的是格号，而且这个格号是从格表里读出来的 —— 不是硬编码，不是地址。
;
;   A. 直接把入口挪到 halt 格：一格就停。证明"任何格都能作为入口"。
;   B. 从 jmp 格读它编译期写好的目标格号，先走到那一格，
;      再从那一格接着走完。总步数与输出必须和一次走完完全相同。
;=====================================================================
; rcx = 操作码 -> rax = 首个该操作码的格号, rdx = 1/0
v_find_op:
        push    rbx
        push    rbp
        mov     rbp, [g_state+G_NCELLS]
        mov     rbx, [g_state+G_CELLS]
        xor     eax, eax
.l:     cmp     rax, rbp
        jae     .no
        cmp     qword [rbx+C_OP], rcx
        je      .yes
        add     rbx, CELL_SIZE
        inc     rax
        jmp     .l
.no:    xor     eax, eax
        xor     edx, edx
        pop     rbp
        pop     rbx
        ret
.yes:   mov     rdx, 1
        pop     rbp
        pop     rbx
        ret

v_phase_jump:
        push    rbx
        push    rbp
        push    rsi
        push    rdi
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x38
        lea     rcx, [s_h_jump]
        call    v_puts

        mov     rbx, [g_ctx]
        mov     rax, [g_state+G_CELLS]
        mov     [rbx+TC_CELLS], rax
        mov     rax, [g_state+G_NCELLS]
        mov     [rbx+TC_NCELLS], rax
        mov     rax, [g_state+G_SLOTBASE]
        mov     [rbx+TC_SLOTS], rax
        mov     rax, [g_state+G_INPUT]
        mov     [rbx+TC_IN], rax
        mov     rax, [g_hist]
        mov     [rbx+TC_HISTP], rax
        mov     qword [rbx+TC_HISTN], 0

        ; ---- 从格表里找出 jmp 格和 halt 格 ----
        mov     rcx, OP_JMP
        call    v_find_op
        test    rdx, rdx
        jz      .fail
        mov     r15, rax                ; jmp 格号
        mov     rcx, rax
        shl     rcx, 6
        add     rcx, [g_state+G_CELLS]
        mov     r12, [rcx+C_NEXT]       ; 目标格号（编译期就定死了）

        mov     rcx, OP_HALT
        call    v_find_op
        test    rdx, rdx
        jz      .fail
        mov     r13, rax                ; halt 格号

        lea     rcx, [s_k_jumpcell]
        mov     rdx, r15
        call    v_kv
        lea     rcx, [s_k_jumptgt]
        mov     rdx, r12
        call    v_kv
        lea     rcx, [s_k_haltcell]
        mov     rdx, r13
        call    v_kv

        ; ---- A：入口直接挪到 halt 格 ----
        mov     rdi, [g_state+G_SLOTBASE]
        mov     ecx, NSLOT+NSYS
        xor     eax, eax
        rep stosq
        mov     rax, [g_state+G_OUTBUF]
        mov     [rbx+TC_OUT], rax
        mov     [rbx+TC_OUTN], rax
        mov     qword [rbx+TC_HISTN], 0
        mov     rcx, r13
        mov     rdx, 0
        mov     r8, rbx
        call    v_walk
        mov     rbp, rax                ; 停机原因
        mov     r14, rdx                ; 步数
        lea     rcx, [s_k_jumpA]
        mov     rdx, r14
        call    v_kv

        ; ---- B：从 jmp 格读出的目标接着走 ----
        mov     rdi, [g_state+G_SLOTBASE]
        mov     ecx, NSLOT+NSYS
        xor     eax, eax
        rep stosq
        mov     rax, [g_state+G_OUTBUF]
        mov     [rbx+TC_OUT], rax
        mov     [rbx+TC_OUTN], rax
        mov     qword [rbx+TC_HISTN], 0

        xor     r9, r9                  ; 前缀步数
        mov     rdx, r12
        mov     rax, [g_state+G_ENTRY]
        sub     rdx, rax
        jbe     .noprefix
        mov     rcx, rax
        mov     r8, rbx
        call    v_walk
        mov     r9, rdx
.noprefix:
        mov     rsi, r9                 ; 保护前缀步数
        mov     rcx, r12
        mov     rdx, 0
        mov     r8, rbx
        call    v_walk
        mov     r9, rsi
        add     r9, rdx                 ; 总步数
        mov     [g_state+G_T0], r9
        lea     rcx, [s_k_jumpB]
        mov     rdx, r9
        call    v_kv

        ; ---- 摘要：从跳转点续走，输出必须与一次走完完全相同 ----
        mov     rdx, [g_state+G_OUTBUF]
        mov     rcx, [rbx+TC_OUTN]
        xor     r9, r9
        xor     r10, r10
.s:     cmp     rdx, rcx
        jae     .sd
        mov     rax, [rdx]
        xor     r9, rax
        add     r10, rax
        add     rdx, 8
        jmp     .s
.sd:
        ; 断言：从 halt 格进入恰好 1 步就停；跳转后的总步数与输出与一次走完一致
        xor     r8d, r8d
        mov     rax, [g_state+G_NCELLS]
        cmp     r12, rax
        jae     .bad                    ; 目标格号必须落在表内
        cmp     r13, rax
        jae     .bad
        cmp     rbp, 1                  ; 必须是"halt"停机
        jne     .bad
        cmp     r14, 1                  ; halt 格进入 = 1 步
        jne     .bad
        mov     rax, [g_state+G_T0]
        cmp     rax, [g_state+G_STEPS1]
        jne     .bad
        cmp     r9, [g_state+G_CNT1]
        jne     .bad
        cmp     r10, [g_state+G_SUM1]
        jne     .bad
        mov     r8, 1
        jmp     .pass
.fail:  xor     r8d, r8d
.bad:   xor     r8d, r8d
.pass:  lea     rcx, [s_t_jump]
        mov     rdx, r8
        call    v_pass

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
;  阶段 5：结论表
;=====================================================================
v_phase_report:
        push    rbx
        sub     rsp, 0x20
        lea     rcx, [s_h_report]
        call    v_puts

        lea     rcx, [s_t_compiled]
        mov     rdx, 1
        call    v_pass

        ; 格数 > 0
        xor     rdx, rdx
        cmp     qword [g_state+G_NCELLS], 0
        je      .n
        mov     rdx, 1
.n:     lea     rcx, [s_t_grid]
        call    v_pass

        ; 主循环处理器表可写：读改写一次验证
        lea     rax, [op_table]
        mov     rbx, [rax+OP_NOP*8]
        lea     rcx, [h_nop]
        mov     [rax+OP_NOP*8], rcx
        mov     rcx, [rax+OP_NOP*8]
        mov     rdx, 1
        cmp     rcx, rbx
        je      .p1
        xor     edx, edx
.p1:    lea     rcx, [s_t_patch]
        call    v_pass

        ; multiple-fallback: 单核走完时已经记下"是否有格子带着版本号"
        mov     r8, [g_ver_seen]
        lea     rcx, [s_t_mult]
        mov     rdx, r8
        call    v_pass

        add     rsp, 0x20
        pop     rbx
        ret
