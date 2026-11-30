
;=====================================================================
;  扁平优化遍  hl_opt
;
;  跑在标签解析之后、格号已经固化的时候。此时全表是一串定长
;  64 字节记录，只有格号之间的连线，没有树、没有作用域。
;
;  做两件事：
;    A. 窥孔收缩：识别编译器生成的取模序列
;         ldi T, k ; div X, T ; muli X, k ; sub Y, X
;       折成一条
;         modi Y, k
;       格数 4 -> 1。
;    B. 压实 + 重编号：把删掉的格子挤掉，再把所有跳转目标按
;       「前面被删了几格」一次性平移。B 是一次线性扫描。
;=====================================================================

; 标记位图：每格 1 bit。被折掉的格子在这里置 1。
; 存在 g_opt_dead（MAX_CELLS/64 个 qword）。

;---------------------------------------------------------------------
;  hl_opt 主入口
;---------------------------------------------------------------------
hl_opt:
        push    rbx
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x30

        ; 清标记位图
        lea     rdi, [g_opt_dead]
        mov     rcx, MAX_CELLS/64
        xor     eax, eax
        rep stosq
        mov     qword [g_opt_ndead], 0
        mov     rax, [g_hl_n]
        mov     [g_opt_oldn], rax       ; 压实前总格数，映射表的有效长度

        xor     r12, r12                ; 当前格号
.scan:  mov     rax, [g_hl_n]
        cmp     r12, rax
        jae     .sweep

        ; 需要连续 4 格
        mov     rax, r12
        add     rax, 4
        cmp     rax, [g_hl_n]
        ja      .next

        mov     rax, r12
        shl     rax, 6
        add     rax, [g_state+G_CELLS]
        mov     rbx, rax
        cmp     qword [rbx+C_OP], OP_LDI
        jne     .next
        mov     r8, [rbx+C_A]           ; T
        mov     r9, [rbx+C_B]           ; k

        mov     r13, r12
        inc     r13
        mov     rax, r13
        shl     rax, 6
        add     rax, [g_state+G_CELLS]
        cmp     qword [rax+C_OP], OP_DIV
        jne     .next
        mov     r10, [rax+C_A]          ; X
        cmp     [rax+C_B], r8           ; B 必须是 T
        jne     .next

        mov     r14, r13
        inc     r14
        mov     rax, r14
        shl     rax, 6
        add     rax, [g_state+G_CELLS]
        cmp     qword [rax+C_OP], OP_MULI
        jne     .next
        cmp     [rax+C_A], r10          ; A 必须是 X
        jne     .next
        cmp     [rax+C_B], r9           ; 常数必须相同
        jne     .next

        mov     r15, r14
        inc     r15
        mov     rax, r15
        shl     rax, 6
        add     rax, [g_state+G_CELLS]
        cmp     qword [rax+C_OP], OP_SUB
        jne     .next
        cmp     [rax+C_B], r10          ; 减数必须是 X
        jne     .next

        ; ---- 命中：格3 改成 modi Y, k ----
        mov     r11, [rax+C_A]          ; Y
        mov     qword [rax+C_OP], OP_MODI
        mov     [rax+C_A], r11
        mov     [rax+C_B], r9           ; k

        ; 标记格2、格1 为死格（格0 的 ldi 也死了：modi 自带常数）
        mov     rcx, r12
        call    hl_opt_mark
        mov     rcx, r13
        call    hl_opt_mark
        mov     rcx, r14
        call    hl_opt_mark
        mov     r12, r15                ; 从折叠后的格继续
        jmp     .next

.next:  inc     r12
        jmp     .scan

;---------------------------------------------------------------------
;  压实：按位图把活格往前搬，同时建立 old->new 映射
;---------------------------------------------------------------------
.sweep:
        ; 第一步：建 old->new 映射（新格号 = 前面活格的数量）
        xor     r12, r12                ; 老格号
        xor     r13, r13                ; 新格号
.m1:    cmp     r12, [g_hl_n]
        jae     .m1d
        mov     rax, r12
        shl     rax, 3
        mov     [g_opt_mapbuf+rax], r13 ; old -> new
        ; 死格吗？
        mov     rax, r12
        mov     rcx, rax
        shr     rax, 6
        and     ecx, 63
        bt      [g_opt_dead+rax*8], rcx
        jc      .m1dead
        inc     r13
.m1dead:
        inc     r12
        jmp     .m1
.m1d:   mov     [g_hl_n], r13

        ; 第二步：按映射搬运格子（从前往后，写指针永远 <= 读指针）
        xor     r12, r12                ; 新格号
        xor     r13, r13                ; 老格号
        mov     rbx, [g_state+G_CELLS]
.m2:    cmp     r13, r12
        ; 逐个老格扫，活格写到 r12 位置
        cmp     r13, [g_opt_oldn]
        jae     .m2d
        mov     rax, r13
        mov     rcx, rax
        shr     rax, 6
        and     ecx, 63
        bt      [g_opt_dead+rax*8], rcx
        jc      .m2next
        ; 活格：目标位置 = g_opt_mapbuf[old]
        mov     rax, r13
        shl     rax, 3
        mov     rax, [g_opt_mapbuf+rax]
        shl     rax, 6
        add     rax, rbx
        mov     rdx, r13
        shl     rdx, 6
        add     rdx, rbx
        cmp     rax, rdx
        je      .m2next
        push    rsi
        push    rdi
        push    rcx
        mov     rsi, rdx
        mov     rdi, rax
        mov     rcx, 8
        rep movsq
        pop     rcx
        pop     rdi
        pop     rsi
.m2next:
        inc     r13
        jmp     .m2
.m2d:
.s2:
        ; ---- 平移所有跳转目标，用映射表查 ----
        xor     r12, r12
.r1:    cmp     r12, [g_hl_n]
        jae     .rdone
        mov     rax, r12
        shl     rax, 6
        add     rax, rbx
        mov     r14, rax                ; 本格
        mov     rcx, [r14+C_NEXT]
        call    hl_opt_lookup
        mov     [r14+C_NEXT], rax
        mov     rax, [r14+C_OP]
        cmp     rax, OP_LT
        je      .rst
        cmp     rax, OP_JZ
        je      .rst
        cmp     rax, OP_JNZ
        je      .rst
        cmp     rax, OP_PARFOR
        jne     .rn0
        mov     rcx, [r14+C_TTRUE]
        call    hl_opt_lookup
        mov     [r14+C_TTRUE], rax
        mov     rcx, [r14+C_TFALSE]
        call    hl_opt_lookup
        mov     [r14+C_TFALSE], rax
        jmp     .rnx
.rn0:   cmp     rax, OP_PAREND
        jne     .rnx
        mov     rcx, [r14+C_TTRUE]
        call    hl_opt_lookup
        mov     [r14+C_TTRUE], rax
        jmp     .rnx
.rst:   mov     rcx, [r14+C_TTRUE]
        call    hl_opt_lookup
        mov     [r14+C_TTRUE], rax
        mov     rcx, [r14+C_TFALSE]
        call    hl_opt_lookup
        mov     [r14+C_TFALSE], rax
.rnx:   inc     r12
        jmp     .r1
.rdone:
        add     rsp, 0x30
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        ret

;---------------------------------------------------------------------
;  cell() 的格号在压实后要重映射
;---------------------------------------------------------------------
; g_hl_cellref[i] = 一条 LDI 的格指针（低 3 位存着「+1 偏移」标记）。
; 这些 LDI 的 C_B 里存的是压实前的格号，必须按 g_opt_mapbuf 改。
hl_opt_fixcellrefs:
        push    rbx
        push    r12
        push    r13
        mov     r12, [g_hl_ncellref]
        xor     r13, r13
.l:     cmp     r13, r12
        jae     .d
        mov     rcx, [g_hl_cellref+r13*8]   ; 压实前的格号
        call    hl_opt_lookup
        shl     rax, 6
        add     rax, [g_state+G_CELLS]      ; 压实后的格指针
        mov     rcx, [rax+C_B]              ; 里面还是压实前的格号
        push    rax
        call    hl_opt_lookup
        pop     rdx
        mov     [rdx+C_B], rax
        inc     r13
        jmp     .l
.d:     pop     r13
        pop     r12
        pop     rbx
        ret

; rcx = 老格号 -> rax = 新格号（查映射表）
hl_opt_lookup:
        mov     rax, rcx
        cmp     rax, [g_opt_oldn]
        jae     .oob
        shl     rax, 3
        mov     rax, [g_opt_mapbuf+rax]
        ret
.oob:   mov     rax, [g_hl_n]
        ret

; rcx = 格号 -> 在 g_opt_dead 里置位
hl_opt_mark:
        push    rax
        push    rdx
        mov     rax, rcx
        shr     rax, 6
        mov     rdx, rcx
        and     edx, 63
        bts     [g_opt_dead+rax*8], rdx
        pop     rdx
        pop     rax
        ret

;---------------------------------------------------------------------
;  优化遍的数据
;---------------------------------------------------------------------
