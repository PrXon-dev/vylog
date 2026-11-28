
;=====================================================================
;  文件 I/O：断点状态 (.jxstate) 与版本快照 (.jxsnap)
;
;  只用 kernel32：CreateFileA / WriteFile / ReadFile / GetFileSize /
;                 CloseHandle。全部顺序写，没有随机跳转。
;=====================================================================

; rcx = path -> rax = handle (or -1)
v_fcreate:
        push    rbx
        push    rbp
        sub     rsp, 0x38
        mov     edx, GENERIC_WRITE_
        xor     r8d, r8d
        xor     r9d, r9d
        mov     qword [rsp+0x20], CREATE_ALWAYS_
        mov     qword [rsp+0x28], FILE_ATTR_NORMAL
        mov     qword [rsp+0x30], 0
        call    [k_CreateFileA]
        add     rsp, 0x38
        pop     rbp
        pop     rbx
        ret

; rcx = path -> rax = handle (or -1)
v_fopenr:
        push    rbx
        push    rbp
        sub     rsp, 0x38
        mov     edx, GENERIC_READ_
        mov     r8d, 1
        xor     r9d, r9d
        mov     qword [rsp+0x20], OPEN_EXISTING_
        mov     qword [rsp+0x28], FILE_ATTR_NORMAL
        mov     qword [rsp+0x30], 0
        call    [k_CreateFileA]
        add     rsp, 0x38
        pop     rbp
        pop     rbx
        ret

; rcx = handle, rdx = buf, r8 = size -> rax = bytes transferred (0 = fail)
v_fwrite:
        push    rbx
        push    rbp
        sub     rsp, 0x28
        lea     r9, [g_state+G_IOB]
        mov     qword [rsp+0x20], 0
        call    [k_WriteFile]
        test    rax, rax
        jz      .z
        mov     eax, dword [g_state+G_IOB]
        jmp     .d
.z:     xor     eax, eax
.d:     add     rsp, 0x28
        pop     rbp
        pop     rbx
        ret

; rcx = handle, rdx = buf, r8 = size -> rax = bytes transferred
v_fread:
        push    rbx
        push    rbp
        sub     rsp, 0x28
        lea     r9, [g_state+G_IOB]
        mov     qword [rsp+0x20], 0
        call    [k_ReadFile]
        test    rax, rax
        jz      .z
        mov     eax, dword [g_state+G_IOB]
        jmp     .d
.z:     xor     eax, eax
.d:     add     rsp, 0x28
        pop     rbp
        pop     rbx
        ret

; rcx = handle -> rax = size
v_fsize:
        push    rbx
        sub     rsp, 0x20
        xor     edx, edx
        call    [k_GetFileSize]
        add     rsp, 0x20
        pop     rbx
        ret

; rcx = handle
v_fclose:
        sub     rsp, 0x28
        call    [k_CloseHandle]
        add     rsp, 0x28
        ret

; rcx = a, rdx = b, r8 = len -> rax = 0 same / 1 differ
v_memcmp:
        xor     r9, r9
.l:     cmp     r9, r8
        jae     .s
        mov     al, [rcx+r9]
        cmp     al, [rdx+r9]
        jne     .d1
        inc     r9
        jmp     .l
.s:     xor     eax, eax
        ret
.d1:    mov     eax, 1
        ret

;=====================================================================
;  版本快照落盘 (.jxsnap)
;
;  头部 16 字节，后面是历史条目原样顺序写出：
;     +0  'J','X','S','N'
;     +4  u32 格式版本
;     +8  u64 条目数
;     +16 条目：[格号:u64][版本号:u64] * n
;
;  然后整文件读回，分块与内存历史逐字节比对。
;=====================================================================
v_phase_snap:
        push    rbx
        push    rbp
        push    rsi
        push    rdi
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x38
        lea     rcx, [s_h_snap]
        call    v_puts

        mov     rbx, [g_ctx]
        mov     r15, [rbx+TC_HISTN]
        lea     rcx, [s_k_snent]
        mov     rdx, r15
        call    v_kv
        test    r15, r15
        jz      .fail

        lea     rdi, [g_snhdr]
        mov     dword [rdi+0], 'JXSN'
        mov     dword [rdi+4], 1
        mov     [rdi+8], r15
        mov     r12, r15
        shl     r12, 4

        ; ---- 写：头部 16 字节，然后历史一次性顺序写出 ----
        lea     rcx, [s_snpath]
        call    v_fcreate
        cmp     rax, -1
        je      .fail
        mov     rbp, rax
        mov     rcx, rbp
        lea     rdx, [g_snhdr]
        mov     r8d, 16
        call    v_fwrite
        mov     rcx, rbp
        mov     rdx, [g_hist]
        mov     r8, r12
        call    v_fwrite
        mov     r13, rax
        mov     rcx, rbp
        call    v_fclose
        lea     rcx, [s_k_snbytes]
        mov     rdx, r13
        call    v_kv

        ; ---- 读回 ----
        lea     rcx, [s_snpath]
        call    v_fopenr
        cmp     rax, -1
        je      .fail
        mov     rbp, rax
        mov     rcx, rbp
        call    v_fsize
        mov     r14, rax
        lea     rcx, [s_k_snsize]
        mov     rdx, r14
        call    v_kv

        mov     rcx, rbp
        lea     rdx, [g_snhdr]
        mov     r8d, 16
        call    v_fread

        mov     rax, r12
        add     rax, 16
        cmp     r14, rax
        jne     .closf

        xor     r12, r12
        mov     r13, 1
.cmp:   mov     rax, [rbx+TC_HISTN]
        shl     rax, 4
        cmp     r12, rax
        jae     .cmpd
        mov     r8, rax
        sub     r8, r12
        cmp     r8, MAX_CHUNK
        jbe     .got
        mov     r8d, MAX_CHUNK
.got:   mov     r14, r8
        mov     rcx, rbp
        mov     rdx, [g_chunk]
        call    v_fread
        cmp     rax, r14
        jne     .cmpbad
        mov     rcx, [g_chunk]
        mov     rdx, [g_hist]
        add     rdx, r12
        mov     r8, r14
        call    v_memcmp
        test    rax, rax
        jnz     .cmpbad
        add     r12, r14
        jmp     .cmp
.cmpbad: xor     r13d, r13d
.cmpd:  mov     rcx, rbp
        call    v_fclose
        mov     r8, r13
        jmp     .pass
.closf: mov     rcx, rbp
        call    v_fclose
.fail:  xor     r8d, r8d
.pass:  mov     [g_snap_ok], r8
        lea     rcx, [s_t_snap]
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
;  断点落盘 (.jxstate)，然后从盘上续跑
;
;  .jxstate 布局（208 字节，全部 u64 小端）：
;     +0   'J','X','S','T'
;     +4   u32 格式版本
;     +8   格号        —— RSI 等价物
;     +16  已走步数
;     +24  输出游标（相对输出缓冲起点）
;     +32  历史条目数
;     +40  槽数
;     +48  版本号      —— Version 寄存器状态
;     +56  SAVE 格号
;     +64  程序入口格号
;     +80  16 个槽
;
;  写完把内存里的槽、输出游标、历史长度、版本号全部抹掉，
;  再从文件装回来续走。任何一致都只能来自这个文件。
;=====================================================================
v_phase_ckfile:
        push    rbx
        push    rbp
        push    rsi
        push    rdi
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x38
        lea     rcx, [s_h_ckfile]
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
        mov     rax, [g_state+G_OUTBUF]
        mov     [rbx+TC_OUT], rax
        mov     [rbx+TC_OUTN], rax

        mov     rdi, [rbx+TC_SLOTS]
        mov     ecx, NSLOT+NSYS
        xor     eax, eax
        rep stosq

        ; ---- 版本号归零：这一阶段的版本计数必须从 0 起算 ----
        mov     rcx, OP_SAVE
        call    v_find_op
        mov     r15, -1
        test    rdx, rdx
        jz      .nozero
        mov     r15, rax
        shl     rax, 6
        add     rax, [g_state+G_CELLS]
        mov     qword [rax+C_VER], 0
.nozero:

        ; ---- 走一半 ----
        mov     r12, [g_state+G_STEPS1]
        shr     r12, 1
        mov     rcx, [g_state+G_ENTRY]
        mov     rdx, r12
        mov     r8, rbx
        call    v_walk
        mov     r13, rcx
        mov     r14, rdx
        lea     rcx, [s_k_ckcell]
        mov     rdx, r13
        call    v_kv
        lea     rcx, [s_k_cksteps]
        mov     rdx, r14
        call    v_kv

        ; ---- SAVE 格的版本号（本轮从 0 起算，所以就是本轮 save 次数）----
        xor     r8d, r8d
        cmp     r15, -1
        je      .nover
        mov     rax, r15
        shl     rax, 6
        add     rax, [g_state+G_CELLS]
        mov     r8, [rax+C_VER]
.nover:

        ; ---- 组装 ----
        lea     rdi, [g_ckbuf]
        mov     dword [rdi+0], 'JXST'
        mov     dword [rdi+4], 1
        mov     [rdi+8], r13
        mov     [rdi+16], r14
        mov     rax, [rbx+TC_OUT]
        sub     rax, [g_state+G_OUTBUF]
        mov     [rdi+24], rax
        mov     rax, [rbx+TC_HISTN]
        mov     [rdi+32], rax
        mov     qword [rdi+40], NSLOT
        mov     [rdi+48], r8
        mov     [rdi+56], r15
        mov     rax, [g_state+G_ENTRY]
        mov     [rdi+64], rax
        mov     rsi, [rbx+TC_SLOTS]
        lea     rdi, [g_ckbuf+80]
        mov     ecx, NSLOT
        rep movsq

        ; ---- 写盘 ----
        lea     rcx, [s_ckpath]
        call    v_fcreate
        cmp     rax, -1
        je      .fail
        mov     r12, rax
        mov     rcx, r12
        lea     rdx, [g_ckbuf]
        mov     r8d, JX_CSIZE
        call    v_fwrite
        mov     r13, rax
        mov     rcx, r12
        call    v_fclose
        lea     rcx, [s_k_ckbytes]
        mov     rdx, r13
        call    v_kv
        cmp     r13, JX_CSIZE
        jne     .fail

        ; ---- 把内存状态抹干净 ----
        mov     rdi, [rbx+TC_SLOTS]
        mov     ecx, NSLOT+NSYS
        xor     eax, eax
        rep stosq
        mov     rax, [g_state+G_OUTBUF]
        mov     [rbx+TC_OUT], rax
        mov     [rbx+TC_OUTN], rax
        mov     qword [rbx+TC_HISTN], 0
        cmp     r15, -1
        je      .wiped
        mov     rax, r15
        shl     rax, 6
        add     rax, [g_state+G_CELLS]
        mov     qword [rax+C_VER], 0
.wiped:

        ; ---- 从文件装回来 ----
        lea     rcx, [s_ckpath]
        call    v_fopenr
        cmp     rax, -1
        je      .fail
        mov     r12, rax
        mov     rcx, r12
        lea     rdx, [g_ckbuf]
        mov     r8d, JX_CSIZE
        call    v_fread
        mov     r13, rax
        mov     rcx, r12
        call    v_fclose
        cmp     r13, JX_CSIZE
        jne     .fail
        cmp     dword [g_ckbuf+0], 'JXST'
        jne     .fail

        lea     rsi, [g_ckbuf+80]
        mov     rdi, [rbx+TC_SLOTS]
        mov     ecx, NSLOT
        rep movsq
        mov     rax, [g_ckbuf+24]
        add     rax, [g_state+G_OUTBUF]
        mov     [rbx+TC_OUT], rax
        mov     rax, [g_ckbuf+32]
        mov     [rbx+TC_HISTN], rax
        mov     r15, [g_ckbuf+56]
        cmp     r15, -1
        je      .nover2
        mov     rax, r15
        shl     rax, 6
        add     rax, [g_state+G_CELLS]
        mov     rdx, [g_ckbuf+48]
        mov     [rax+C_VER], rdx
.nover2:

        ; ---- 续走：格号、步数都取自文件 ----
        mov     r14, [g_ckbuf+16]
        mov     rcx, [g_ckbuf+8]
        xor     edx, edx
        mov     r8, rbx
        call    v_walk
        mov     r15, rdx
        add     r15, r14

        ; ---- 摘要 ----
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
.sd:    xor     r8d, r8d
        cmp     r15, [g_state+G_STEPS1]
        jne     .bad
        cmp     r10, [g_state+G_SUM1]
        jne     .bad
        cmp     r9, [g_state+G_CNT1]
        jne     .bad
        mov     r8, 1
        jmp     .pass
.fail:  xor     r8d, r8d
        jmp     .pass
.bad:   xor     r8d, r8d
.pass:  mov     [g_state+G_CKOK], r8
        lea     rcx, [s_t_ckfile]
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
        pop     rdi
        pop     rsi
        pop     rbp
        pop     rbx
        ret
