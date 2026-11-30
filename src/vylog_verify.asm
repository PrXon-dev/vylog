
;=====================================================================
;  语义验证遍  hl_verify
;
;  跑在 hl_opt 之后、执行之前。四道防线只查「结构合法」——操作码在
;  范围内、跳转目标在表内、变量落在 scratch 里。它们查不出：
;
;    * 寄存器操作数越界（槽号 >= 16 会读到别的核心的私有槽）
;    * 跳转目标是空格子（表内、但在压实后指向了被删的洞）
;    * ldax/stax 的 (基址<<32)|下标 编码错位
;
;  这个遍按每个操作码的真实语义逐字段校验，一次线性扫描。
;  返回：rax = 1 全过，0 有错误
;        g_vf_badcell = 第一处出错的格号
;        g_vf_kind    = 错误种类
;=====================================================================

hl_verify:
        push    rbx
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x20

        mov     qword [g_vf_badcell], -1
        mov     qword [g_vf_kind], 0
        mov     qword [g_vf_okflag], 1

        ; ---- 先查表尾：必须存在 halt，且它是最后一个可执行格 ----
        ; 「格数被算少」这类错误会让 halt 被截断，而所有跳转目标仍 < n，
        ; 光靠目标越界检查抓不到，所以单独查这一条。
        mov     rax, [g_hl_n]
        test    rax, rax
        jz      .tail_bad
        dec     rax
        mov     rcx, rax
        shl     rcx, 6
        add     rcx, [g_state+G_CELLS]
        cmp     qword [rcx+C_OP], OP_HALT
        jne     .tail_bad

        xor     r12, r12                ; 格号
.scan:  cmp     r12, [g_hl_n]
        jae     .ok

        mov     rax, r12
        shl     rax, 6
        add     rax, [g_state+G_CELLS]
        mov     rbx, rax

        mov     r13, [rbx+C_OP]
        cmp     r13, OP_COUNT
        jae     .badop
        mov     r14, [rbx+C_A]
        mov     r15, [rbx+C_B]

        cmp     r13, OP_LDI
        je      .ri
        cmp     r13, OP_MOV
        je      .rr
        cmp     r13, OP_ADD
        je      .rr
        cmp     r13, OP_SUB
        je      .rr
        cmp     r13, OP_MUL
        je      .rr
        cmp     r13, OP_DIV
        je      .rr
        cmp     r13, OP_MOD
        je      .rr
        cmp     r13, OP_MADD
        je      .rrx
        cmp     r13, OP_MADDI
        je      .rrxi
        cmp     r13, OP_ADDI
        je      .ri
        cmp     r13, OP_MULI
        je      .ri
        cmp     r13, OP_MODI
        je      .ri
        cmp     r13, OP_LDIW
        je      .ri
        cmp     r13, OP_INC
        je      .r
        cmp     r13, OP_DEC
        je      .r
        cmp     r13, OP_OUT
        je      .r
        cmp     r13, OP_LDA
        je      .lda
        cmp     r13, OP_STA
        je      .sta
        cmp     r13, OP_LDW
        je      .rr
        cmp     r13, OP_STW
        je      .rr
        cmp     r13, OP_LDIN
        je      .rr
        cmp     r13, OP_CMP
        je      .rr
        cmp     r13, OP_LDAX
        je      .clob
        cmp     r13, OP_STAX
        je      .clob
        cmp     r13, OP_JMP
        je      .jmp
        cmp     r13, OP_LT
        je      .cond
        cmp     r13, OP_JZ
        je      .cond
        cmp     r13, OP_JNZ
        je      .cond
        cmp     r13, OP_EMIT
        je      .emit
        cmp     r13, OP_PATCH
        je      .patch
        cmp     r13, OP_JMPI
        je      .jmpi
        cmp     r13, OP_SYS
        je      .sys
        cmp     r13, OP_BATCH
        je      .batch
        cmp     r13, OP_PARFOR
        je      .parfor
        cmp     r13, OP_PAREND
        je      .parend
        ; ---- f64 ops: same operand shapes as their integer twins ----
        cmp     r13, OP_FADD
        je      .rr
        cmp     r13, OP_FSUB
        je      .rr
        cmp     r13, OP_FMUL
        je      .rr
        cmp     r13, OP_FDIV
        je      .rr
        cmp     r13, OP_FADDI
        je      .ri
        cmp     r13, OP_FMULI
        je      .ri
        cmp     r13, OP_FSUBI
        je      .ri
        cmp     r13, OP_FDIVI
        je      .ri
        cmp     r13, OP_FTOI
        je      .r
        cmp     r13, OP_ITOF
        je      .r
        cmp     r13, OP_FNEG
        je      .r
        cmp     r13, OP_FSQRT
        je      .r
        cmp     r13, OP_FOUT
        je      .r
        cmp     r13, OP_FLT
        je      .cond
        cmp     r13, OP_FLTI
        je      .cond
        ; fouti takes its value from C_B (an immediate bit pattern) and
        ; has no slot operand, so only the next-cell bound applies.
        cmp     r13, OP_FOUTI
        je      .chknext
        ; nop / save / halt：无操作数约束
        jmp     .chknext

; ---- emit: A=槽 B=槽 TTRUE=槽 TFALSE=槽（四个都是槽）----
.emit:  mov     qword [g_vf_kind], VF_SLOT
        call    vf_slot_a
        jc      .bad
        mov     rax, r15
        call    vf_slot
        jc      .bad
        mov     rax, [rbx+C_TTRUE]
        call    vf_slot
        jc      .bad
        mov     rax, [rbx+C_TFALSE]
        call    vf_slot
        jc      .bad
        jmp     .chknext

; ---- patch: A=槽(格号) B=槽(字段) TTRUE=槽(新值) ----
.patch: mov     qword [g_vf_kind], VF_SLOT
        call    vf_slot_a
        jc      .bad
        mov     rax, r15
        call    vf_slot
        jc      .bad
        mov     rax, [rbx+C_TTRUE]
        call    vf_slot
        jc      .bad
        jmp     .chknext

; ---- sys: A=slot, B/TTRUE/TFALSE=slots ----
.batch: mov     qword [g_vf_kind], VF_SLOT
        call    vf_slot_a
        jc      .bad
        ; B = kernel id, immediate, must name a real kernel.
        mov     rax, r15
        cmp     rax, BF_COUNT
        jae     .bad
        ; TTRUE = descriptor word index, must be inside scratch and
        ; must leave room for the whole 5-qword record.
        mov     rax, [rbx+C_TTRUE]
        add     rax, 5
        cmp     rax, SCRATCH_W
        jae     .badaddr
        jmp     .chknext

.parfor: mov    qword [g_vf_kind], VF_SLOT
        call    vf_slot_a
        jc      .bad
        ; B = 上界槽
        mov     rax, [rbx+C_B]
        call    vf_slot
        jc      .bad
        ; TTRUE / TFALSE 是格号
        mov     rax, [rbx+C_TTRUE]
        call    vf_tgt
        jc      .bad
        mov     rax, [rbx+C_TFALSE]
        call    vf_tgt
        jc      .bad
        jmp     .chknext

.parend: mov    qword [g_vf_kind], VF_SLOT
        call    vf_slot_a
        jc      .bad
        mov     rax, [rbx+C_NEXT]
        call    vf_tgt
        jc      .bad
        mov     rax, [rbx+C_TTRUE]
        call    vf_tgt
        jc      .bad
        jmp     .chknext

.sys:  mov     qword [g_vf_kind], VF_SLOT
        call    vf_slot_a
        jc      .bad
        ; B is the syscall index (an immediate); it must be in range.
        mov     rax, r15
        cmp     rax, SYS_COUNT
        jae     .bad
        ; the three argument slots; -1 means "absent".
        mov     rax, [rbx+C_TTRUE]
        cmp     rax, -1
        je      .sys2
        call    vf_slot
        jc      .bad
.sys2:  mov     rax, [rbx+C_TFALSE]
        cmp     rax, -1
        je      .sys3
        call    vf_slot
        jc      .bad
.sys3:  mov     rax, [rbx+C_AUX]
        cmp     rax, -1
        je      .sys4
        call    vf_slot
        jc      .bad
.sys4:  jmp     .chknext

; ---- jmpi: A=槽 ----
.jmpi:  mov     qword [g_vf_kind], VF_SLOT
        call    vf_slot_a
        jc      .bad
        jmp     .chknext

; ---- A=槽, B=立即数 ----
.ri:    mov     qword [g_vf_kind], VF_SLOT
        call    vf_slot_a
        jc      .bad
        jmp     .chknext
; ---- A=槽, B=槽 ----
.rr:    mov     qword [g_vf_kind], VF_SLOT
        call    vf_slot_a
        jc      .bad
        mov     rax, r15
        call    vf_slot
        jc      .bad
        jmp     .chknext
; ---- A=槽, B=槽, TTRUE=立即数（maddi） ----
.rrxi:  mov     qword [g_vf_kind], VF_SLOT
        call    vf_slot_a
        jc      .bad
        mov     rax, r15
        call    vf_slot
        jc      .bad
        jmp     .chknext
; ---- A=槽, B=槽, TTRUE=槽（三操作数，madd） ----
.rrx:   mov     qword [g_vf_kind], VF_SLOT
        call    vf_slot_a
        jc      .bad
        mov     rax, r15
        call    vf_slot
        jc      .bad
        mov     rax, [rbx+C_TTRUE]
        call    vf_slot
        jc      .bad
        jmp     .chknext
; ---- A=槽 ----
.r:     mov     qword [g_vf_kind], VF_SLOT
        call    vf_slot_a
        jc      .bad
        jmp     .chknext
; ---- A=槽, B=绝对地址 ----
.lda:   mov     qword [g_vf_kind], VF_SLOT
        call    vf_slot_a
        jc      .bad
        mov     rax, [rbx+C_B]
        call    vf_addr
        jc      .bad
        jmp     .chknext
.sta:   mov     qword [g_vf_kind], VF_SLOT
        call    vf_slot_a
        jc      .bad
        mov     rax, [rbx+C_B]
        call    vf_addr
        jc      .bad
        jmp     .chknext
; ---- A=槽, B=(基址<<32)|下标，两半都查 ----
.clob:  mov     qword [g_vf_kind], VF_SLOT
        call    vf_slot_a
        jc      .bad
        mov     rax, r15
        mov     rcx, rax
        shr     rcx, 32
        cmp     rcx, SCRATCH_W
        jae     .badaddr
        and     eax, 0FFFFh
        call    vf_slot
        jc      .bad
        jmp     .chknext
; ---- 无条件跳转 ----
.jmp:   mov     qword [g_vf_kind], VF_TGT
        mov     rax, [rbx+C_NEXT]
        call    vf_tgt
        jc      .bad
        jmp     .chknext
; ---- 条件跳转：A=槽, B=槽, 两个格号目标 ----
.cond:  mov     qword [g_vf_kind], VF_SLOT
        call    vf_slot_a
        jc      .bad
        mov     rax, r15
        call    vf_slot
        jc      .bad
        mov     rax, [rbx+C_TTRUE]
        call    vf_tgt
        jc      .bad
        mov     rax, [rbx+C_TFALSE]
        call    vf_tgt
        jc      .bad

.chknext:
        ; C_NEXT 是顺序下一格：允许等于 n（走到表尾即停机）
        mov     rax, [rbx+C_NEXT]
        cmp     rax, [g_hl_n]
        ja      .badnext
        inc     r12
        jmp     .scan
.badnext:
        mov     qword [g_vf_kind], VF_TGT
        jmp     .fail
        inc     r12
        jmp     .scan

.tail_bad:
        mov     qword [g_vf_kind], VF_TAIL
        jmp     .fail
.badop: mov     qword [g_vf_kind], VF_OP
        jmp     .fail
.badaddr: mov   qword [g_vf_kind], VF_ADDR
        jmp     .fail
.bad:   jmp     .fail
.fail:  mov     [g_vf_badcell], r12
        xor     eax, eax
        jmp     .out
.ok:    mov     eax, 1
.out:   add     rsp, 0x20
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        ret

;=====================================================================
;  下面三个是独立函数（不用局部标签做 call，避免踩自己的返回地址）
;=====================================================================

; rax 是槽号 -> CF=1 表示非法
vf_slot:
        cmp     rax, NSLOT
        jae     vf_slot_bad
        clc
        ret
vf_slot_bad:
        mov     qword [g_vf_kind], VF_SLOT
        stc
        ret

; 取 C_A 再判槽号
vf_slot_a:
        mov     rax, [rbx+C_A]
        jmp     vf_slot

; rax 是绝对地址 -> 必须在 scratch 内
vf_addr:
        cmp     rax, SCRATCH_W
        jae     vf_addr_bad
        clc
        ret
vf_addr_bad:
        mov     qword [g_vf_kind], VF_ADDR
        stc
        ret

; rax 是格号 -> 必须 < n，且该格的操作码合法
vf_tgt:
        cmp     rax, [g_hl_n]
        jae     vf_tgt_bad
        mov     rcx, rax
        shl     rcx, 6
        add     rcx, [g_state+G_CELLS]
        mov     rcx, [rcx+C_OP]
        cmp     rcx, OP_COUNT
        jae     vf_tgt_bad
        clc
        ret
vf_tgt_bad:
        mov     qword [g_vf_kind], VF_TGT
        stc
        ret
