
;=====================================================================
;  词法
;=====================================================================
v_hash:
        mov     rax, 5381
        xor     r8, r8
.l:     cmp     r8, rdx
        jae     .d
        imul    rax, rax, 33
        movzx   r9d, byte [rcx+r8]
        xor     rax, r9
        inc     r8
        jmp     .l
.d:     ret

; 从 rsi 读标识符 -> rax 起点, rdx 长度
v_ident:
        mov     rax, rsi
        xor     rdx, rdx
.l:     movzx   ecx, byte [rsi]
        cmp     cl, '_'
        je      .take
        cmp     cl, 'a'
        jb      .up
        cmp     cl, 'z'
        jbe     .take
.up:    cmp     cl, '0'
        jb      .up2
        cmp     cl, '9'
        jbe     .take
.up2:   cmp     cl, 'A'
        jb      .done
        cmp     cl, 'Z'
        ja      .done
.take:  inc     rsi
        inc     rdx
        jmp     .l
.done:  ret

; 跳过空格/制表/;注释（不跨行）
v_ws:
.l:     movzx   eax, byte [rsi]
        cmp     al, ' '
        je      .sp
        cmp     al, 9
        je      .sp
        cmp     al, ';'
        je      .cm
        ret
.sp:    inc     rsi
        jmp     .l
.cm:    movzx   eax, byte [rsi]
        test    al, al
        jz      .d
        cmp     al, 10
        je      .d
        inc     rsi
        jmp     .cm
.d:     ret

; 跳到下一行首
v_eol:
.l:     movzx   eax, byte [rsi]
        test    al, al
        jz      .d
        inc     rsi
        cmp     al, 10
        jne     .l
.d:     ret

; 十进制 / 0x 十六进制 -> rax
v_imm:
        xor     rax, rax
        cmp     byte [rsi], '0'
        jne     .dec
        movzx   ecx, byte [rsi+1]
        or      cl, 20h
        cmp     cl, 'x'
        jne     .dec
        add     rsi, 2
.hx:    movzx   ecx, byte [rsi]
        cmp     cl, '0'
        jb      .hd
        cmp     cl, '9'
        jbe     .h1
        or      cl, 20h
        cmp     cl, 'a'
        jb      .hd
        cmp     cl, 'f'
        ja      .hd
        sub     cl, 'a'-10
        jmp     .h2
.h1:    sub     cl, '0'
.h2:    shl     rax, 4
        movzx   ecx, cl
        add     rax, rcx
        inc     rsi
        jmp     .hx
.hd:    ret
.dec:   movzx   ecx, byte [rsi]
        cmp     cl, '0'
        jb      .dd
        cmp     cl, '9'
        ja      .dd
        sub     cl, '0'
        movzx   ecx, cl
        imul    rax, rax, 10
        add     rax, rcx
        inc     rsi
        jmp     .dec
.dd:    ret

; 读一个寄存器名 "rN" -> rax = N, r8 = 1 成功
v_reg:
        movzx   ecx, byte [rsi]
        or      cl, 20h
        cmp     cl, 'r'
        jne     .no
        inc     rsi
        call    v_imm
        mov     r8, 1
        ret
.no:    xor     eax, eax
        xor     r8d, r8d
        ret

;=====================================================================
;  标签表
;=====================================================================
; rcx 名字, rdx 长度 -> rax 格号, r8 = 1/0
v_lookup:
        push    rbx
        push    rbp
        push    r12
        push    r13
        push    r14
        sub     rsp, 0x20
        mov     r12, rcx
        mov     r13, rdx
        call    v_hash
        mov     r14, rax
        xor     ebx, ebx
        mov     rbp, [g_state+G_LBLN]
.l:     cmp     rbx, rbp
        jae     .miss
        mov     rax, rbx
        imul    rax, L_SIZE
        add     rax, [g_state+G_LABELS]
        cmp     [rax+L_HASH], r14
        jne     .n
        mov     rcx, [rax+16]
        cmp     rcx, r13
        jne     .n
        xor     r8, r8
.c:     cmp     r8, r13
        jae     .hit
        movzx   ecx, byte [r12+r8]
        cmp     [rax+r8], cl
        jne     .n
        inc     r8
        jmp     .c
.hit:   mov     rax, [rax+L_CELL]
        mov     r8, 1
        jmp     .out
.n:     inc     rbx
        jmp     .l
.miss:  xor     eax, eax
        xor     r8d, r8d
.out:   add     rsp, 0x20
        pop     r14
        pop     r13
        pop     r12
        pop     rbp
        pop     rbx
        ret

; rcx 名字, rdx 长度, r8 格号
v_define:
        push    rbx
        push    rbp
        push    r12
        push    r13
        push    r14
        sub     rsp, 0x20
        mov     r12, rcx
        mov     r13, rdx
        mov     r14, r8
        mov     rbx, [g_state+G_LBLN]
        cmp     rbx, MAX_LABELS
        jae     .done
        mov     rbp, rbx
        imul    rbp, L_SIZE
        add     rbp, [g_state+G_LABELS]
        mov     qword [rbp+0], 0
        mov     qword [rbp+8], 0
        mov     qword [rbp+16], 0
        mov     qword [rbp+24], 0
        mov     qword [rbp+32], 0
        xor     ecx, ecx
.cp:    cmp     rcx, r13
        jae     .cpd
        cmp     rcx, 15
        jae     .cpd
        movzx   eax, byte [r12+rcx]
        mov     [rbp+L_NAME+rcx], al
        inc     rcx
        jmp     .cp
.cpd:   mov     [rbp+16], r13          ; length
        mov     rcx, r12
        mov     rdx, r13
        call    v_hash
        mov     [rbp+L_HASH], rax
        mov     [rbp+L_CELL], r14
        inc     qword [g_state+G_LBLN]
.done:  add     rsp, 0x20
        pop     r14
        pop     r13
        pop     r12
        pop     rbp
        pop     rbx
        ret

; 助记符 -> rax 操作码（-1 未知）, rdx 形式
v_mnem:
        push    rbx
        push    rbp
        push    r12
        push    r13
        sub     rsp, 0x20
        mov     r12, rcx
        mov     r13, rdx
        lea     rbx, [mnem_table]
.m:     mov     rax, [rbx]
        test    rax, rax
        jz      .bad
        mov     rbp, [rbx+8]
        mov     rcx, rax
        call    v_strlen
        cmp     rax, r13
        jne     .n
        xor     r8, r8
        mov     r9, [rbx]               ; 名字串
.c:     cmp     r8, r13
        jae     .hit
        movzx   ecx, byte [r12+r8]
        cmp     [r9+r8], cl
        jne     .n
        inc     r8
        jmp     .c
.hit:   mov     rax, rbp
        and     rax, 0FFFFh
        mov     rdx, rbp
        shr     rdx, 32
        jmp     .out
.n:     add     rbx, 16
        jmp     .m
.bad:   mov     rax, -1
        xor     edx, edx
.out:   add     rsp, 0x20
        pop     r13
        pop     r12
        pop     rbp
        pop     rbx
        ret

;=====================================================================
;  编译器
;
;  第一遍：数格子、建标签（标签值 = 它后面第一条指令的格号）
;  第二遍：发出格子并重定位标签 -> 格号
;
;  输出后表里不含任何符号，只有格号。
;=====================================================================
v_compile:
        push    rbx
        push    rbp
        push    rsi
        push    rdi
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x38
        mov     [g_state+G_SRC], rcx
        mov     [g_state+G_INLEN], rdx
        mov     qword [g_state+G_LBLN], 0
        mov     qword [g_state+G_ERR], 0
        mov     qword [g_state+G_ENTRY], 0
        mov     rsi, rcx

        ; ---------- 第一遍 ----------
        xor     r14, r14                ; 格号
.p1:    call    v_ws
        movzx   eax, byte [rsi]
        test    al, al
        jz      .p1e
        cmp     al, 10
        je      .p1nl
        ; 标识符
        call    v_ident
        mov     rbx, rax
        mov     rbp, rdx
        test    rbp, rbp
        jz      .p1skip
        mov     r12, rsi
        call    v_ws
        cmp     byte [rsi], ':'
        jne     .p1ins
        inc     rsi
        mov     rcx, rbx
        mov     rdx, rbp
        mov     r8, r14
        call    v_define
        jmp     .p1
.p1ins:
        inc     r14
        cmp     r14, MAX_CELLS
        jbe     .p1skip
        lea     rax, [s_e_big]
        mov     [g_state+G_ERR], rax
        jmp     .cout
.p1skip:
        call    v_eol
        jmp     .p1
.p1nl:  inc     rsi
        jmp     .p1
.p1e:   mov     [g_state+G_NCELLS], r14

        ; ---------- 清表 ----------
        mov     rdi, [g_state+G_CELLS]
        mov     rcx, r14
        shl     rcx, 3
        xor     eax, eax
        rep stosq

        ; ---------- 第二遍 ----------
        mov     rsi, [g_state+G_SRC]
        xor     r14, r14
.p2:    call    v_ws
        movzx   eax, byte [rsi]
        test    al, al
        jz      .p2e
        cmp     al, 10
        je      .p2nl
        call    v_ident
        mov     rbx, rax
        mov     rbp, rdx
        test    rbp, rbp
        jz      .p2skip
        mov     r12, rsi
        call    v_ws
        cmp     byte [rsi], ':'
        jne     .p2ins
        inc     rsi
        jmp     .p2
.p2nl:  inc     rsi
        jmp     .p2
.p2skip:
        call    v_eol
        jmp     .p2

.p2ins:
        ; rbx/rbp = 助记符；r12 = 其后的位置
        mov     rax, r14
        shl     rax, 6
        add     rax, [g_state+G_CELLS]
        mov     r15, rax                ; r15 = 本格
        mov     rcx, rbx
        mov     rdx, rbp
        call    v_mnem
        cmp     rax, -1
        jne     .op_ok
        lea     rax, [s_e_mnem]
        mov     [g_state+G_ERR], rax
        jmp     .cout
.op_ok: mov     [r15+C_OP], rax
        mov     r13, rdx                ; 形式
        lea     rcx, [r14+1]
        mov     [r15+C_NEXT], rcx
        mov     qword [r15+C_VER], 0
        mov     qword [r15+C_TTRUE], 0
        mov     qword [r15+C_TFALSE], 0

        ; 记下程序入口（第一条指令）
        cmp     qword [g_state+G_ENTRY], -1
        jne     .ent_ok
        mov     [g_state+G_ENTRY], r14
.ent_ok:

        cmp     r13, F_NONE
        je      .adv
        ; 第一个操作数
        call    v_ws
        cmp     r13, F_LABEL
        je      .lab
        movzx   eax, byte [rsi]
        cmp     al, '@'
        je      .atlab
        call    v_reg
        test    r8, r8
        jz      .adv                    ; 无操作数
        mov     [r15+C_A], rax
        call    v_ws
        cmp     byte [rsi], ','
        jne     .adv
        inc     rsi
        call    v_ws
        cmp     byte [rsi], '@'
        je      .cond2
        call    v_reg
        test    r8, r8
        jz      .imm2
        mov     [r15+C_B], rax
        ; 可能还有 @true, @false 第三第四个操作数
        call    v_ws
        cmp     byte [rsi], ','
        jne     .adv
        inc     rsi
        call    v_ws
        cmp     byte [rsi], '@'
        je      .cond2
        jmp     .adv
.imm2:  call    v_imm
        mov     [r15+C_B], rax
        jmp     .adv

.cond2: ; reg, reg, @true, @false
        inc     rsi
        call    v_ident
        test    rdx, rdx
        jz      .adv
        mov     rcx, rax
        call    v_lookup
        test    r8, r8
        jz      .bad_lab
        mov     [r15+C_TTRUE], rax
        ; 期望逗号
        call    v_ws
        cmp     byte [rsi], ','
        jne     .adv
        inc     rsi
        call    v_ws
        cmp     byte [rsi], '@'
        jne     .adv
        inc     rsi
        call    v_ident
        test    rdx, rdx
        jz      .adv
        mov     rcx, rax
        call    v_lookup
        test    r8, r8
        jz      .bad_lab
        mov     [r15+C_TFALSE], rax
        jmp     .adv

.lab:   ; 静态跳转：目标格号写进 C_NEXT
        call    v_ident
        test    rdx, rdx
        jz      .adv
        mov     rcx, rax
        call    v_lookup
        test    r8, r8
        jz      .bad_lab
        mov     [r15+C_NEXT], rax
        jmp     .adv

.atlab: ; @name：单个条件目标，真假相同（用于 CMP 后置）
        inc     rsi
        call    v_ident
        test    rdx, rdx
        jz      .adv
        mov     rcx, rax
        call    v_lookup
        test    r8, r8
        jz      .bad_lab
        mov     [r15+C_TTRUE], rax
        mov     [r15+C_TFALSE], rax
        jmp     .adv

.atlab2: ; rN, @name：真/假同一目标（比较型跳转的简化形式）
        inc     rsi
        call    v_ident
        test    rdx, rdx
        jz      .adv
        mov     rcx, rax
        call    v_lookup
        test    r8, r8
        jz      .bad_lab
        mov     [r15+C_TTRUE], rax
        mov     [r15+C_TFALSE], rax
        jmp     .adv

.bad_lab:
        lea     rax, [s_e_label]
        mov     [g_state+G_ERR], rax
        jmp     .cout

.adv:   inc     r14
        call    v_eol
        jmp     .p2
.p2e:   mov     [g_state+G_NCELLS], r14

.cout:  add     rsp, 0x38
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rdi
        pop     rsi
        pop     rbp
        pop     rbx
        ret
