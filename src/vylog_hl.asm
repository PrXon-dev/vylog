
;=====================================================================
;  高层语法前端  (var / for / if / print / 数组下标)
;
;  原则：不建 AST，不做递归下降建树。
;  源码从左到右扫一遍，看到什么就发什么格子，发完即弃。
;  程序里不存在"变量名"——编译期就把名字换成内存地址常数，
;  和标签换成格号是同一件事。运行期一次符号查找都不做。
;
;  变量住在每核私有的 scratch 内存里（SCRATCH_W 个字）。
;  r0..r15 全部归程序；r10..r15 是代码生成的临时寄存器池。
;
;  四道编译期防线：
;    1. 格号边界 + 已定义检查（所有跳转目标，线性扫描一遍）
;    2. 标签强制化       （语法里根本没有写格号的地方）
;    3. 槽类型标签       （标量 / 数组，用错立即报错）
;    4. 地址越界检查     （变量必须落在 scratch 内）
;
;  每条检查都是 O(1)，因为结构是扁平的：没有作用域树、没有指针图。
;=====================================================================

HL_RECSZ    = 56
HL_NAME     = 0
HL_LEN      = 16
HL_KIND     = 24
HL_ADDR     = 32
HL_SIZE     = 40
HL_FT       = 48            ; 1 = this variable holds an f64 bit pattern

KIND_SCALAR = 1
KIND_ARRAY  = 2
KIND_REG    = 3              ; 常驻寄存器：名字直接就是 r0..r9 之一
KIND_U8     = 4              ; 字节数组：每元素 1 字节，走 ldb/stb
KIND_BIT    = 5              ; 位图：每元素 1 bit，走 bt/bts/btr

NREG        = 6              ; 可分配给变量的寄存器数 r0..r5
;
; 为什么是 6 而不是 10：JIT 原生内核占用 r6/r7/r9 三个寄存器——
;   r6(rsi) = 输出游标   r7(rdi) = 槽数组   r9 = 已执行步数
; 若把变量分配进这三个，原生代码把变量写进 rsi/rdi/r9，等于把输出
; 指针和步数计数器踩烂。表现为「C[0] 读出天文数字」这类随机错误，
; 而且只在变量少、恰好领到这个编号时才出现（变量多时退回内存反而正常）。
; 所以 HL 层只用 r0..r5，把 r6..r9 留给运行期。

FX_SZ       = 24
FX_CELL     = 0
FX_FIELD    = 8
FX_LABEL    = 16

LS_SZ       = 72
LS_TOP      = 0
LS_BT       = 8
LS_BF       = 16
LS_OBT      = 24
LS_OBF      = 32
LS_BRK      = 40            ; break 出口标签（0 = 当前不在循环里）
LS_CNT      = 48            ; continue 入口标签
LS_NSYM     = 56            ; 进块时的符号表长度（出块回滚）
LS_NREG     = 64            ; 进块时的寄存器分配数（出块回收）

HL_MAXSYM   = 256
HL_MAXFIX   = 2048
HL_MAXLABEL = 1024
HL_MAXDEPTH = 16
HL_MAXTMP   = 6
HL_MAXCELLREF = 256
T_REG0      = 10            ; 临时寄存器池 = r10..r15

E_NONE      = 0
E_CELLS     = 1
E_SYMS      = 2
E_MEM       = 3
E_EQ        = 4
E_LBRACE    = 5
E_RBRACE    = 6
E_RBRACK    = 7
E_EXPR      = 8
E_COND      = 9
E_UNDEF     = 10
E_NOTARR    = 11
E_NOTSCA    = 12
E_JUMP      = 13
E_OP        = 14
E_DEPTH     = 15
E_DUP       = 16
E_LBLDUP    = 17
E_LBLCOL    = 18
E_SYSNO     = 19            ; sys() index out of range
E_SEGNAME   = 20
E_SEGFULL   = 21
E_SEGOPEN   = 22
E_SEGDEP    = 23
E_SEGMISMATCH = 24
E_THEN      = 25
E_GOTO      = 26
E_PFVAR     = 27            ; par for loop variable must be a register variable
E_MAX       = 27

;---------------------------------------------------------------------
;  词法
;---------------------------------------------------------------------
; rsi 前进，跳过空白/注释/换行（换行计数）
hl_ws:
.l:     movzx   eax, byte [rsi]
        cmp     al, ' '
        je      .sp
        cmp     al, 9
        je      .sp
        cmp     al, 13
        je      .sp
        cmp     al, 10
        je      .nl
        cmp     al, ';'
        je      .cm
        ret
.sp:    inc     rsi
        jmp     .l
.nl:    inc     qword [g_hl_line]
        inc     rsi
        jmp     .l
.cm:    inc     rsi
.cm2:   movzx   eax, byte [rsi]
        test    al, al
        jz      .d
        cmp     al, 10
        je      .nl
        ; `;` 之后同一行可能还有 `}`（`if c { a; b }`、`done = 1; }`）。
        ; 分号只吃到行尾会把块尾一起吞掉，块再也闭不上。
        ; 这一步必须在跳过空格**之前**判断，否则 `; }` 里的 `}` 会被
        ; 空格分支推进过去，读到行尾才停。
        cmp     al, '}'
        je      .d
        inc     rsi
        jmp     .cm2
.d:     ret

; 跳过空白与换行（但不吞语句）。调用方负责用回退点撤销。
hl_ws_nl:
        jmp     hl_ws

; 只跳空格/Tab，不跨行。用于判断「表达式是否已到行尾」
hl_sp:
        movzx   eax, byte [rsi]
        cmp     al, ' '
        je      .s
        cmp     al, 9
        je      .s
        ret
.s:     inc     rsi
        jmp     hl_sp

; -> rax = 名字起点, rdx = 长度
hl_ident:
        mov     rax, rsi
        xor     edx, edx
.l:     movzx   ecx, byte [rsi]
        cmp     cl, '_'
        je      .t
        cmp     cl, 'a'
        jb      .u
        cmp     cl, 'z'
        jbe     .t
        jmp     .d
.u:     cmp     cl, 'A'
        jb      .u2
        cmp     cl, 'Z'
        jbe     .t
        jmp     .d
.u2:    cmp     cl, '0'
        jb      .d
        cmp     cl, '9'
        ja      .d
.t:     inc     rsi
        inc     rdx
        jmp     .l
.d:     ret

; -> rax = 数值（十进制 / 0x 十六进制）
hl_num:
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
        jb      .d
        cmp     cl, '9'
        jbe     .h1
        or      cl, 20h
        cmp     cl, 'a'
        jb      .d
        cmp     cl, 'f'
        ja      .d
        sub     cl, 'a'-10
        jmp     .h2
.h1:    sub     cl, '0'
.h2:    movzx   ecx, cl
        shl     rax, 4
        add     rax, rcx
        inc     rsi
        jmp     .hx
.dec:   movzx   ecx, byte [rsi]
        cmp     cl, '0'
        jb      .d
        cmp     cl, '9'
        ja      .d
        movzx   ecx, cl
        sub     ecx, '0'
        imul    rax, rax, 10
        add     rax, rcx
        inc     rsi
        jmp     .dec
.d:     ret

; rcx=ptr rdx=len r8=cstr -> rax=1/0     （clobber r9,r10,rax）
hl_kw:
        ; The token length has to match the keyword length exactly.
        ; Without this, `fsumv` matched `sumv`: the loop below compares
        ; only keyword-length bytes, so a longer token whose tail equals
        ; a shorter keyword was accepted and then blew up in the argument
        ; parser with a misleading message.
        xor     r9, r9
        push    r11
        mov     r11, r8
.len:   cmp     byte [r11+r9], 0
        je      .lene
        inc     r9
        jmp     .len
.lene:  pop     r11
        cmp     r9, rdx
        jne     .no
        xor     r9, r9
.c:     cmp     r9, rdx
        jae     .e
        movzx   eax, byte [r8+r9]
        test    al, al
        jz      .no
        movzx   r10d, byte [rcx+r9]
        cmp     r10d, eax
        jne     .no
        inc     r9
        jmp     .c
.e:     cmp     byte [r8+r9], 0
        jne     .no
        mov     eax, 1
        ret
.no:    xor     eax, eax
        ret

;---------------------------------------------------------------------
;  错误记录（只记第一个）
;---------------------------------------------------------------------
; eax = 错误号（不破坏其它寄存器）
hl_err:
        cmp     qword [g_hl_err], 0
        jne     .o
        mov     [g_hl_err], rax
        mov     rcx, [g_hl_line]
        mov     [g_hl_errline], rcx
        mov     [g_hl_errpos], rsi
.o:     ret

;---------------------------------------------------------------------
;  rbx = symbol record, g_hl_fexpr = was the value a float?
;  Records the type so later reads know how to interpret the slot.
;---------------------------------------------------------------------
hl_setft:
        push    rax
        push    rcx
        movzx   eax, byte [g_hl_fexpr]
        movzx   ecx, byte [rbx+HL_FT]
        test    eax, eax
        jnz     .f1
        ; an integer expression assigned to a float variable keeps the
        ; float tag: `x = 0` after `var x = 1.5` must not turn it back
        ; into an integer slot.
        test    ecx, ecx
        jnz     .done
        jmp     .done
.f1:    mov     qword [rbx+HL_FT], 1
.done:  pop     rcx
        pop     rax
        ret

;---------------------------------------------------------------------
;  符号表：名字在编译期就消失，只留地址常数
;---------------------------------------------------------------------
; rcx=名字 rdx=长度 -> rax=记录 或 0
hl_symfind:
        push    rbx
        push    rbp
        push    r12
        push    r13
        push    r14
        mov     r12, rcx
        mov     r13, rdx
        xor     r14, r14
        mov     rbp, [g_hl_nsyms]
        lea     rbx, [g_hl_syms]
.l:     cmp     r14, rbp
        jae     .no
        cmp     [rbx+HL_LEN], r13
        jne     .n
        cmp     qword [rbx+HL_KIND], 0   ; 已出块的残留记录：无效
        je      .n
        xor     r8, r8
.c:     cmp     r8, r13
        jae     .hit
        movzx   eax, byte [r12+r8]
        movzx   edx, byte [rbx+HL_NAME+r8]
        cmp     eax, edx
        jne     .n
        inc     r8
        jmp     .c
.hit:   mov     rax, rbx
        jmp     .o
.n:     add     rbx, HL_RECSZ
        inc     r14
        jmp     .l
.no:    xor     eax, eax
.o:     pop     r14
        pop     r13
        pop     r12
        pop     rbp
        pop     rbx
        ret

; rcx=名字 rdx=长度 r8=kind r9=addr r10=size -> rax=记录 或 0
hl_symdef:
        push    rbx
        push    rbp
        push    r12
        push    r13
        push    r14
        push    r15
        mov     r12, rcx
        mov     r13, rdx
        mov     r14, [g_hl_nsyms]
        cmp     r14, HL_MAXSYM
        jae     .no
        mov     rax, r14
        imul    rax, HL_RECSZ
        lea     rbx, [g_hl_syms]
        add     rbx, rax
        mov     qword [rbx+HL_NAME], 0
        mov     qword [rbx+HL_NAME+8], 0
        xor     eax, eax
.cp:    cmp     rax, 15
        jae     .cpd
        cmp     rax, r13
        jae     .cpd
        movzx   edx, byte [r12+rax]
        mov     [rbx+HL_NAME+rax], dl
        inc     rax
        jmp     .cp
.cpd:   mov     [rbx+HL_LEN], r13
        mov     [rbx+HL_KIND], r8
        mov     [rbx+HL_ADDR], r9
        mov     [rbx+HL_SIZE], r10
        mov     qword [rbx+HL_FT], 0
        inc     qword [g_hl_nsyms]
        mov     rax, rbx
        jmp     .o
.no:    xor     eax, eax
.o:     pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbp
        pop     rbx
        ret

;---------------------------------------------------------------------
;  发格子 / 标签 / 回填
;---------------------------------------------------------------------
; rcx=op r8=A r9=B -> rax=格指针（0 = 溢出）
hl_emit:
        mov     rax, [g_hl_n]
        cmp     rax, MAX_CELLS-1
        jae     .full
        mov     rdx, rax
        shl     rdx, 6
        add     rdx, [g_state+G_CELLS]
        mov     [rdx+C_OP], rcx
        mov     [rdx+C_A], r8
        mov     [rdx+C_B], r9
        mov     qword [rdx+C_VER], 0
        mov     qword [rdx+C_TTRUE], 0
        mov     qword [rdx+C_TFALSE], 0
        mov     qword [rdx+C_AUX], 0
        inc     qword [g_hl_n]
        mov     rcx, [g_hl_n]
        mov     [rdx+C_NEXT], rcx
        mov     rax, rdx
        ret
.full:  mov     eax, E_CELLS
        call    hl_err
        xor     eax, eax
        ret

; rcx=格指针 rdx=字段偏移 r8=标签号
hl_fixup:
        mov     rax, [g_hl_nfix]
        cmp     rax, HL_MAXFIX
        jae     .skip
        imul    rax, FX_SZ
        lea     r9, [g_hl_fix]
        add     r9, rax
        mov     [r9+FX_CELL], rcx
        mov     [r9+FX_FIELD], rdx
        mov     [r9+FX_LABEL], r8
        inc     qword [g_hl_nfix]
.skip:  ret

; -> rax = 新标签号（只碰 rax）
hl_newlabel:
        mov     rax, [g_hl_nlabel]
        cmp     rax, HL_MAXLABEL
        jae     .bad
        inc     qword [g_hl_nlabel]
        mov     qword [g_hl_ltgt+rax*8], -1
        ret
.bad:   mov     eax, E_CELLS
        call    hl_err
        xor     eax, eax
        ret

; rcx=标签号 rdx=格号
hl_bind:
        cmp     rcx, HL_MAXLABEL
        jae     .o
        mov     [g_hl_ltgt+rcx*8], rdx
.o:     ret

;---------------------------------------------------------------------
;  临时寄存器池
;---------------------------------------------------------------------
hl_talloc:
        mov     rax, [g_hl_tmp]
        cmp     rax, HL_MAXTMP
        jb      .ok
        mov     eax, E_DEPTH
        call    hl_err
        mov     eax, T_REG0
        ret
.ok:    inc     qword [g_hl_tmp]
        add     rax, T_REG0
        ret

hl_tfree:
        cmp     qword [g_hl_tmp], 0
        je      .o
        dec     qword [g_hl_tmp]
.o:     ret

; 分配一个常驻寄存器给变量 -> rax = 寄存器号, 或 -1 表示已用完
; rcx = 该变量的别名提示（用在报错里），不用
hl_regalloc:
        mov     rax, [g_hl_nreg]
        cmp     rax, NREG
        jae     .full
        inc     qword [g_hl_nreg]
        ret
.full:  mov     rax, -1
        ret

;---------------------------------------------------------------------
;  表达式    EXPR := TERM (('+'|'-') TERM)*
;            TERM := ATOM ('*' ATOM)*
;            ATOM := 数字 | 变量 | 变量[EXPR] | '(' EXPR ')'
;
;  值一律落在调用方指定的寄存器里，中间结果用临时池，不建树。
;---------------------------------------------------------------------
; 尝试把一个原子解析成「已在某寄存器里」的形式，不发格子。
; 成功 -> rax = 寄存器号 (0..15)；失败 -> rax = -1（不消耗输入）
; 只处理纯标识符；调用方负责回滚 rsi
hl_atom_reg:
        push    rbx
        push    r12
        mov     r12, rsi
        call    hl_ws
        ; 首字符必须是标识符字符（_ / A-Z / a-z），而不是只认小写字母。
        ; 用户变量常写成 N / COUNT 这种，早先只判 'a'..'z'，大写名
        ; 一律当作「不是寄存器」，退回整表达式路径，槽号就对不上了。
        movzx   eax, byte [rsi]
        cmp     al, '_'
        je      .go
        cmp     al, 'A'
        jb      .no
        cmp     al, 'Z'
        jbe     .go
        cmp     al, 'a'
        jb      .no
        cmp     al, 'z'
        ja      .no
.go:    call    hl_ident
        test    rdx, rdx
        jz      .no
        mov     rcx, rax
        call    hl_symfind
        test    rax, rax
        jz      .no
        mov     rbx, rax
        cmp     qword [rbx+HL_KIND], KIND_REG
        jne     .no
        call    hl_ws
        cmp     byte [rsi], '['
        je      .no                     ; 数组下标不是纯寄存器
        mov     rax, [rbx+HL_ADDR]
        jmp     .o
.no:    mov     rsi, r12
        mov     rax, -1
.o:     pop     r12
        pop     rbx
        ret

; rdi = 目标寄存器
hl_expr:
        push    rbx
        push    r12
        push    r13
        push    r14
        sub     rsp    , 0x20
        mov     r12, rdi
        ; hl_term's own cleanup can rewind the pool past what the caller
        ; allocated (it frees its temporaries with hl_tfree, which is a
        ; bare decrement). Remember the depth we were called at and
        ; restore it on the way out, so a caller's live temp is never
        ; handed out again.
        mov     rax, [g_hl_tmp]
        mov     [rsp+0x18], rax
        ; 表达式类型从零开始推断：hl_atom 遇到浮点字面量会把它置 1。
        ; 用栈帧保存，是为了支持嵌套表达式（a = (b + 1.5) * 2）——
        ; 内层结束时恢复外层的判断，不能互相污染。
        mov     rax, [g_hl_fexpr]
        mov     [rsp+0x10], rax
        mov     qword [g_hl_fexpr], 0
        call    hl_term
        call    hl_ws
.l:     cmp     qword [g_hl_err], 0
        jne     .out
        movzx   eax, byte [rsi]
        cmp     al, '+'
        je      .bin
        cmp     al, '-'
        je      .bin
        jmp     .out
.bin:   mov     r13d, eax
        inc     rsi
        call    hl_ws
        ; 累积形状 x = x + v * k 直接折成一条 madd/maddi
        cmp     r13b, '+'
        jne     .nofold
        mov     rdi, r12
        call    hl_try_madd
        cmp     rax, 1
        je      .l
.nofold:
        ; 右操作数如果是常驻寄存器，直接用
        mov     r14, rsi
        call    hl_atom_reg
        cmp     rax, -1
        je      .gen
        mov     [rsp+0x08], rax          ; 先存起来，hl_ws 会破坏 rax
        call    hl_ws
        movzx   eax, byte [rsi]
        cmp     al, '*'
        je      .regback
        cmp     al, '/'
        je      .regback
        cmp     al, '%'
        je      .regback
        mov     rcx, OP_ADD
        cmp     r13b, '-'
        jne     .e1
        mov     rcx, OP_SUB
.e1:    cmp     qword [g_hl_fexpr], 0
        je      .e1i
        mov     rcx, OP_FADD
        cmp     r13b, '-'
        jne     .e1i
        mov     rcx, OP_FSUB
.e1i:   mov     r8, r12
        mov     r9, [rsp+0x08]
        call    hl_emit
        call    hl_ws
        jmp     .l
.regback: mov   rsi, r14
.gen:   ; 右边是立即数？（只有 '+' 能走 ADDI）
        movzx   eax, byte [rsi]
        cmp     al, '0'
        jb      .gt
        cmp     al, '9'
        ja      .gt
        mov     r14, rsi
        ; 先试浮点字面量：x + 2.25 必须是一次 faddi，
        ; 而不是把 2.25 截成 2（那正是「静默错误结果」的典型来源）。
        call    hl_fnum
        test    rdx, rdx
        jz      .intimm
        mov     rbx, rax                ; f64 位模式
        mov     qword [g_hl_fexpr], 1
        call    hl_ws
        movzx   eax, byte [rsi]
        cmp     al, '*'
        je      .rollback
        cmp     al, '/'
        je      .rollback
        mov     rcx, OP_FADDI
        cmp     r13b, '-'
        jne     .fimm1
        mov     rcx, OP_FSUBI
.fimm1: mov     r8, r12
        mov     r9, rbx
        call    hl_emit
        jmp     .l
.intimm:
        mov     rsi, r14
        call    hl_num
        mov     rbx, rax                ; 立即数
        call    hl_ws
        movzx   eax, byte [rsi]
        cmp     al, '*'
        je      .rollback
        cmp     al, '/'
        je      .rollback
        cmp     r13b, '-'
        je      .subimm
        mov     rcx, OP_ADDI
        cmp     qword [g_hl_fexpr], 0
        je      .e3i
        mov     rcx, OP_FADDI
.e3i:   mov     r8, r12
        mov     r9, rbx
        call    hl_emit
        jmp     .l
.subimm: ; dst -= n  =>  ldi t,n ; sub dst,t
        call    hl_talloc
        mov     rcx, OP_LDI
        mov     r8, rax
        mov     r9, rbx
        push    rax
        call    hl_emit
        pop     rax
        mov     rcx, OP_SUB
        mov     r8, r12
        mov     r9, rax
        call    hl_emit
        call    hl_tfree
        jmp     .l
.rollback:
        ; ---- strength reduction: dst / K  and  dst % K with K = 2^k ----
        ; `/` and `%` are unsigned (TUTORIAL), so 2^k is a shift / mask.
        ; Without this every `s/4096` costs a div (30+ cycles). Note this
        ; must live here, in hl_expr's binary path: hl_term never sees the
        ; operator because hl_expr consumes it first.
        mov     rsi, r14
        movzx   eax, byte [rsi]
        cmp     al, '0'
        jb      .gt
        cmp     al, '9'
        ja      .gt
        mov     rbx, rsi
        call    hl_num                  ; rbx keeps the start, rax = K
        mov     r14, rax                ; K
        call    hl_sp                   ; 只跳空格，理由同 hl_term
        ; K must be followed by an expression boundary, else fall back
        movzx   ecx, byte [rsi]
        cmp     cl, 13
        je      .sr_bnd
        cmp     cl, 10
        je      .sr_bnd
        cmp     cl, ')'
        je      .sr_bnd
        cmp     cl, '}'
        je      .sr_bnd
        cmp     cl, 0
        je      .sr_bnd
        cmp     cl, '+'
        je      .sr_bnd
        cmp     cl, '-'
        je      .sr_bnd
        jmp     .sr_no
.sr_bnd:
        cmp     r14, 2
        jb      .sr_no
        mov     rdx, 0x4000000000000000
        cmp     r14, rdx
        ja      .sr_no
        mov     rdx, r14
        dec     rdx
        test    rdx, r14                ; power of two?
        jnz     .sr_no
        xor     ecx, ecx
        mov     rdx, r14
.sr_l:  shr     rdx, 1
        jz      .sr_d
        inc     ecx
        jmp     .sr_l
.sr_d:  cmp     r13b, '%'
        je      .sr_and
        mov     r9, rcx
        mov     r8, r12
        mov     rcx, OP_SHRI
        call    hl_emit
        jmp     .l
.sr_and:
        mov     r9, r14
        dec     r9
        mov     r8, r12
        mov     rcx, OP_ANDI
        call    hl_emit
        jmp     .l
.sr_no: mov     rsi, rbx
.gt:    call    hl_talloc
        mov     rbx, rax
        mov     rdi, rbx
        call    hl_term
        call    hl_ws
        mov     rcx, OP_ADD
        cmp     r13b, '-'
        jne     .e2
        mov     rcx, OP_SUB
.e2:    cmp     qword [g_hl_fexpr], 0
        je      .e2i
        mov     rcx, OP_FADD
        cmp     r13b, '-'
        jne     .e2i
        mov     rcx, OP_FSUB
.e2i:   mov     r8, r12
        mov     r9, rbx
        call    hl_emit
        call    hl_tfree
        jmp     .l
.out:   mov     rax, [rsp+0x18]
        mov     [g_hl_tmp], rax
        ; 恢复调用方的表达式类型（嵌套表达式的层次语义）
        mov     rax, [rsp+0x10]
        cmp     qword [g_hl_fexpr], 0
        jne     .keepf
        mov     [g_hl_fexpr], rax
.keepf:
        add     rsp, 0x20
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        ret

;---------------------------------------------------------------------
;  累加式折叠：dst = dst + X * K
;    X 是寄存器变量，K 是常驻寄存器或立即数 -> 一条 madd/maddi 搞定
;    in : rdi = 目标寄存器, rsi 指向 '+' 之后的第一个非空白字符
;    out: rax = 1 表示已折叠（rsi 前进），0 表示不匹配（rsi 不动）
;---------------------------------------------------------------------
hl_try_madd:
        push    rbx
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x20
        mov     r12, rdi                ; dst
        mov     r13, rsi                ; 回滚点
        call    hl_atom_reg
        cmp     rax, 16
        jae     .no
        mov     r14, rax                ; 被乘数所在寄存器
        mov     [rsp+0x08], rsi         ; hl_ws 会破坏 rax
        call    hl_ws
        movzx   eax, byte [rsi]
        cmp     al, '*'
        je      .mul
        cmp     al, '/'
        je      .no
        jmp     .no
.mul:   inc     rsi
        call    hl_ws
        mov     rbx, rsi
        ; 右边是立即数？
        movzx   eax, byte [rsi]
        cmp     al, '0'
        jb      .regk
        cmp     al, '9'
        ja      .regk
        call    hl_num
        mov     r15, rsi                ; 立即数之后的位置
        mov     [rsp+0x10], rax         ; 立即数
        call    hl_sp                   ; 只跳空格，跨行表示表达式结束
        movzx   eax, byte [rsi]
        cmp     al, '+'
        je      .back
        cmp     al, '-'
        je      .back
        cmp     al, ')'
        je      .okimm
        cmp     al, 13
        je      .okimm
        cmp     al, 10
        je      .okimm
        cmp     al, '}'
        je      .okimm
        cmp     al, 0
        je      .okimm
        jmp     .no
.regk:  ; 手动解析标识符：hl_atom_reg 内部会跳换行，这里不能跨行
        mov     rsi, rbx
        call    hl_ident
        test    rdx, rdx
        jz      .no
        mov     rcx, rax
        call    hl_symfind
        test    rax, rax
        jz      .no
        cmp     qword [rax+HL_KIND], KIND_REG
        jne     .no
        mov     r15, rsi
        mov     r10, [rax+HL_ADDR]
        mov     [rsp+0x10], r10
        call    hl_sp
        movzx   eax, byte [rsi]
        cmp     al, '+'
        je      .back
        cmp     al, '-'
        je      .back
        cmp     al, ')'
        je      .okreg
        cmp     al, 13
        je      .okreg
        cmp     al, 10
        je      .okreg
        cmp     al, '}'
        je      .okreg
        cmp     al, 0
        je      .okreg
        jmp     .no
.back:  ; 后面还有 +/-
        mov     rsi, r13
        jmp     .no
.okimm: mov     rcx, OP_MADDI
        jmp     .emit
.okreg: mov     rcx, OP_MADD
.emit:  mov     r8, r12
        mov     r9, r14
        call    hl_emit
        test    rax, rax
        jz      .no
        mov     r10, [rsp+0x10]
        mov     [rax+C_TTRUE], r10      ; 第三个操作数借 TTRUE
        mov     rsi, r15
        call    hl_ws
        mov     rax, 1
        jmp     .out
.no:    mov     rsi, r13
        xor     eax, eax
.out:   add     rsp, 0x20
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        ret

; rdi = 目标寄存器
hl_term:
        push    rbx
        push    r12
        push    r13
        sub     rsp, 0x20
        mov     r12, rdi
        call    hl_atom
        call    hl_ws
.l:     cmp     qword [g_hl_err], 0
        jne     .out
        movzx   eax, byte [rsi]
        mov     r13, OP_MUL
        cmp     al, '*'
        je      .gotop
        mov     r13, OP_DIV
        cmp     al, '/'
        je      .gotop
        mov     r13, OP_MOD
        cmp     al, '%'
        jne     .out
.gotop: inc     rsi
        call    hl_ws
        call    hl_atom_reg
        cmp     rax, -1
        je      .gen
        cmp     qword [g_hl_fexpr], 0
        je      .mulr
        mov     rcx, OP_FMUL
        cmp     r13, OP_DIV
        jne     .mulrd
        mov     rcx, OP_FDIV
.mulrd: mov     r8, r12
        mov     r9, rax
        call    hl_emit
        call    hl_ws
        jmp     .l
.mulr:  mov     rcx, r13
        mov     r8, r12
        mov     r9, rax
        call    hl_emit
        call    hl_ws
        jmp     .l
.gen:   ; 右边是立即数？ 先试 2^k 强度削减，再退 muli/modi
        jmp     .strength_check
.geni:  mov     qword [rsp+0x18], OP_MULI
        cmp     r13, OP_MUL
        je      .timm
        mov     qword [rsp+0x18], OP_MODI
        cmp     r13, OP_MOD
        jne     .genfull
.timm:  movzx   eax, byte [rsi]
        cmp     al, '0'
        jb      .genfull
        cmp     al, '9'
        ja      .genfull
        mov     rbx, rsi
        call    hl_num
        push    rax
        mov     r10, rsi
        call    hl_sp
        movzx   eax, byte [rsi]
        cmp     al, 13
        je      .okmi
        cmp     al, 10
        je      .okmi
        cmp     al, ')'
        je      .okmi
        cmp     al, '}'
        je      .okmi
        cmp     al, 0
        je      .okmi
        ; 后面接 + / - 也说明乘法在这里收尾，可以安全用 muli。
        ; 少了这两条，`a * k + c` 会退回 ldi + mul 两格。
        cmp     al, '+'
        je      .okmi
        cmp     al, '-'
        je      .okmi
        cmp     al, '*'
        je      .nomimul
        cmp     al, '/'
        je      .nomimul
        cmp     al, '%'
        je      .nomimul
        pop     rax
        mov     rsi, rbx
        jmp     .genfull
.nomimul:
        pop     rax
        mov     rsi, rbx
        jmp     .genfull
.okmi:  pop     rax
        mov     rcx, [rsp+0x18]
        cmp     qword [g_hl_fexpr], 0
        je      .okmii
        mov     rcx, OP_FMULI
.okmii: mov     r8, r12
        mov     r9, rax
        call    hl_emit
        call    hl_ws
        jmp     .l
.strength_check:
        ; ---- 强度削减：A / 2^k 与 A % 2^k ----
        ; 语言规定 `/` 与 `%` 是无符号的（TUTORIAL「/ 和 % 是无符号的」），
        ; 所以对 2 的幂就是移位与掩码。不折的话每个 `s/4096` 要发一条
        ; div（30+ 周期）；chase 的 Fisher-Yates 内层一轮两次除法。
        ; C 编译器三十年前就在做这件事。
        ; 只处理 2..2^62：右移位数落在 1..62，2^63 交给通用路径。
        cmp     r13, OP_MUL
        je      .geni
        mov     rbx, rsi                ; 记住项首：失败时原样退回
        movzx   eax, byte [rsi]
        cmp     al, '0'
        jb      .strength_no
        cmp     al, '9'
        ja      .strength_no
        call    hl_num                  ; rsi 前进到数字之后；rax = 值
        cmp     rax, 2
        jb      .strength_no
        mov     rdx, 0x4000000000000000
        cmp     rax, rdx
        ja      .strength_no
        mov     rdx, rax
        dec     rdx
        test    rdx, rax                ; 2 的幂？K-1 与 K 无交集
        jnz     .strength_no
        mov     [rsp+0x10], rax         ; 保下 K，下面边界复查会前进 rsi
        ; 数字后面必须就是语句/表达式边界，否则 `s/4*x` 这类不能折
        mov     rsi, rbx
        call    hl_num
        call    hl_sp                 ; 只跳空格：hl_ws 会把换行也吞掉，
                                      ; 边界复查就跑到下一行去了（恒退回 div）
        movzx   ecx, byte [rsi]
        cmp     cl, 13
        je      .strength_ok
        cmp     cl, 10
        je      .strength_ok
        cmp     cl, ')'
        je      .strength_ok
        cmp     cl, '}'
        je      .strength_ok
        cmp     cl, 0
        je      .strength_ok
        cmp     cl, '+'
        je      .strength_ok
        cmp     cl, '-'
        je      .strength_ok
        jmp     .strength_no
.strength_ok:
        ; log2(K)。K 必须从 [rsp+0x10] 取：hl_ws 会把 rax 覆盖成当前字符。
        xor     ecx, ecx
        mov     rdx, [rsp+0x10]
.sh_l:  shr     rdx, 1
        jz      .sh_d
        inc     ecx
        jmp     .sh_l
.sh_d:  cmp     r13, OP_MOD
        je      .strength_and
        mov     r9, rcx
        mov     r8, r12
        mov     rcx, OP_SHRI
        call    hl_emit
        jmp     .l
.strength_and:
        mov     r9, [rsp+0x10]
        dec     r9
        mov     r8, r12
        mov     rcx, OP_ANDI
        call    hl_emit
        jmp     .l
.strength_no:
        mov     rsi, rbx
.genf:
        ; 通用生成：ldi K + mul/div。C_B 已经被 hl_num 前进过，
        ; 这里必须回到数字开头，否则 hl_atom 会从空格开始。
        mov     rsi, rbx
        jmp     .genfull
.genfull:
        call    hl_talloc
        mov     rbx, rax
        mov     rdi, rbx
        call    hl_atom
        call    hl_ws
        mov     rcx, r13
        cmp     qword [g_hl_fexpr], 0
        je      .gfi
        mov     rcx, OP_FMUL
        cmp     r13, OP_DIV
        jne     .gfi
        mov     rcx, OP_FDIV
.gfi:   mov     r8, r12
        mov     r9, rbx
        call    hl_emit
        call    hl_tfree
        jmp     .l
.out:   add     rsp, 0x20
        pop     r13
        pop     r12
        pop     rbx
        ret

; rdi = 目标寄存器
hl_atom:
        push    rbx
        push    r12
        push    r13
        push    r14
        sub     rsp, 0x28
        mov     r12, rdi
        call    hl_ws
        movzx   eax, byte [rsi]
        cmp     al, '('
        je      .paren
        cmp     al, '-'
        je      .uneg
        cmp     al, '0'
        jb      .ident
        cmp     al, '9'
        ja      .ident
        ; ---- 数字：先试浮点，带小数点/指数才算 ----
        ; hl_fnum 在不是浮点字面量时回退 rsi，所以这里可以无条件先问它。
        mov     rbx, rsi
        call    hl_fnum
        test    rdx, rdx
        jz      .intlit
        ; 浮点字面量：直接以位模式写进槽，一格 ldi 完成。
        ; 不需要「先装常量再转换」——位模式本身就是最终表示。
        mov     rcx, OP_LDI
        mov     r8, r12
        mov     r9, rax
        call    hl_emit
        movzx   eax, r12b
        mov     byte [g_hl_ftype+rax], 1
        mov     qword [g_hl_fexpr], 1
        jmp     .out
.intlit:
        mov     rsi, rbx
        ; ---- 整数 ----
        call    hl_num
        mov     rcx, OP_LDI
        mov     r8, r12
        mov     r9, rax
        call    hl_emit
        jmp     .out
; ---- unary minus ----
; -x is not an operator in the cell table for integers: two cells
; (ldi t,0 / sub t,x) express it without a new opcode, so the opcode
; numbering and op_table stay untouched. For floats a single fneg
; does it, and fneg is also the correct form for -0.0.
.uneg:  inc     rsi
        call    hl_ws
        cmp     byte [rsi], '0'
        jb      .unegx
        cmp     byte [rsi], '9'
        ja      .unegx
        ; negative literal: parse it as a positive one, then negate
        mov     rbx, rsi
        call    hl_fnum
        test    rdx, rdx
        jz      .unegi
        mov     rcx, 0x8000000000000000
        xor     rax, rcx
        mov     rcx, OP_LDI
        mov     r8, r12
        mov     r9, rax
        call    hl_emit
        movzx   eax, r12b
        mov     byte [g_hl_ftype+rax], 1
        mov     qword [g_hl_fexpr], 1
        jmp     .out
.unegi: mov     rsi, rbx
        call    hl_num
        neg     rax
        mov     rcx, OP_LDI
        mov     r8, r12
        mov     r9, rax
        call    hl_emit
        jmp     .out
.unegx: ; -<expr>: compute into the destination, then negate in place
        mov     rdi, r12
        call    hl_atom
        cmp     qword [g_hl_err], 0
        jne     .out
        cmp     qword [g_hl_fexpr], 0
        je      .unegin
        mov     rcx, OP_FNEG
        mov     r8, r12
        xor     r9d, r9d
        call    hl_emit
        jmp     .out
.unegin:
        mov     rcx, OP_LDI
        mov     r8, r12
        xor     r9d, r9d
        call    hl_emit
        ; dst = 0 - dst, so the operand has to be the destination
        ; while it is still live: build a temp that aliases it.
        mov     rcx, OP_SUB
        mov     r8, r12
        mov     r9, r12
        call    hl_emit
        jmp     .out
.paren: inc     rsi
        call    hl_ws
        mov     rdi, r12
        call    hl_expr
        cmp     qword [g_hl_err], 0
        jne     .out
        call    hl_ws
        cmp     byte [rsi], ')'
        jne     .badbrack
        inc     rsi
        jmp     .out
.ident:
        call    hl_ident
        test    rdx, rdx
        jz      .badexpr
        mov     [g_hl_tname], rax
        mov     [g_hl_tlen], rdx
        ; cell() -> 当前发射点的格号。程序可以在编译期「点名」自己的格子。
        mov     rcx, rax
        mov     rdx, [g_hl_tlen]
        lea     r8, [kw_cellw]
        call    hl_kw
        test    rax, rax
        jz      .notcell
        call    hl_ws
        cmp     byte [rsi], '('
        jne     .notcell
        inc     rsi
        call    hl_ws
        ; cell()        -> 本语句结束之后的那一格
        ; cell(@name)   -> 名为 @name 的标签绑定的格（可前向引用）
        cmp     byte [rsi], ')'
        jne     .celllbl
        inc     rsi
        mov     rcx, OP_LDI
        mov     r8, r12
        xor     r9d, r9d
        call    hl_emit
        test    rax, rax
        jz      .out
        mov     rdx, [g_hl_n]
        dec     rdx
        mov     [g_hl_pendcell], rdx
        jmp     .out
.celllbl:
        cmp     byte [rsi], '@'
        jne     .badexpr
        inc     rsi
        call    hl_ident
        test    rdx, rdx
        jz      .badexpr
        mov     rcx, rax
        mov     r13, rdx
        call    hl_namelabel          ; -> rax = 该名字的标签号（没有就新开）
        mov     r13, rax
        call    hl_ws
        cmp     byte [rsi], ')'
        jne     .badexpr
        inc     rsi
        mov     rcx, OP_LDI
        mov     r8, r12
        xor     r9d, r9d
        call    hl_emit
        test    rax, rax
        jz      .out
        ; 直接登记成回填：标签在哪由 @name: 语句绑定
        mov     rcx, rax
        add     rcx, C_B
        xor     edx, edx
        mov     r8, r13
        call    hl_fixup
        ; 回填写进去的是「压实前」的格号，而 hl_opt 会重编号。
        ; 所以这一格必须和 cell() 一样登记进 cellref，让 fixcellrefs 重映射。
        mov     rdx, [g_hl_ncellref]
        cmp     rdx, HL_MAXCELLREF
        jae     .out
        mov     rcx, [g_hl_n]
        dec     rcx
        mov     [g_hl_cellref+rdx*8], rcx
        inc     qword [g_hl_ncellref]
        jmp     .out
.notcell:
        call    hl_try_batch
        cmp     rax, 1
        je      .out
        ; `emit(op, a, b)` 是运行期造格子的原子，不是变量名
        mov     rcx, [g_hl_tname]
        mov     rdx, [g_hl_tlen]
        lea     r8, [kw_emit]
        call    hl_kw
        test    rax, rax
        jz      .nosys
        call    hl_ws
        cmp     byte [rsi], '('
        jne     .nosys
        mov     rdi, r12
        call    hl_genatom
        jmp     .out
.nosys: mov     rcx, [g_hl_tname]
        mov     rdx, [g_hl_tlen]
        lea     r8, [kw_sys]
        call    hl_kw
        test    rax, rax
        jz      .nogen
        call    hl_ws
        cmp     byte [rsi], '('
        jne     .nogen
        mov     rdi, r12
        call    hl_sysatom
        jmp     .out
.nogen:
        ; len(a)：数组长度在编译期已知，直接折成立即数，零额外格
        mov     rcx, [g_hl_tname]
        mov     rdx, [g_hl_tlen]
        lea     r8, [kw_len]
        call    hl_kw
        test    rax, rax
        jz      .nolen
        call    hl_ws
        cmp     byte [rsi], '('
        jne      .notcell
        inc     rsi
        call    hl_ws
        call    hl_ident
        test    rdx, rdx
        jz      .badexpr
        mov     rcx, rax
        call    hl_symfind
        test    rax, rax
        jz      .undef
        mov     rbx, rax
        call    hl_ws
        cmp     byte [rsi], ')'
        jne     .badbrack
        inc     rsi
        mov     rax, [rbx+HL_SIZE]
        mov     rcx, OP_LDI
        mov     r8, r12
        mov     r9, rax
        call    hl_emit
        jmp     .out
.nolen:
        mov     rcx, [g_hl_tname]
        mov     rdx, [g_hl_tlen]
        call    hl_symfind
        test    rax, rax
        jz      .undef
        mov     rbx, rax
        ; Reading a variable that holds an f64 bit pattern makes the
        ; whole expression float. Without this, `b = b / a` (two plain
        ; variables, no literal) falls into the integer branch and
        ; emits div on bit patterns -- 4.0 came out as 4.9e-324.
        cmp     qword [rbx+HL_FT], 0
        je      .notfvar
        mov     qword [g_hl_fexpr], 1
.notfvar:
        call    hl_ws
        cmp     qword [rbx+HL_KIND], KIND_REG
        je      .regv
        cmp     byte [rsi], '['
        je      .idx
        ; 数组名作为右值 = 它的基址。没有这条，
        ; 数组就无法传给库（库只能接收一个存在槽里的基址）。
        cmp     qword [rbx+HL_KIND], KIND_ARRAY
        je      .arrbase
        cmp     qword [rbx+HL_KIND], KIND_U8
        je      .arrbase
        cmp     qword [rbx+HL_KIND], KIND_BIT
        je      .arrbase
        cmp     qword [rbx+HL_KIND], KIND_SCALAR
        jne     .notsca
        ; 标量读：变量名就是地址常数，一格 lda 直接读
        mov     rcx, OP_LDA
        mov     r8, r12
        mov     r9, [rbx+HL_ADDR]
        call    hl_emit
        jmp     .out
.arrbase: ; 数组名当值：发一条 ldi，值就是基址
        mov     rcx, OP_LDI
        mov     r8, r12
        mov     r9, [rbx+HL_ADDR]
        call    hl_emit
        jmp     .out
.regv:  ; 常驻寄存器：直接 mov（除非已经在目标里）
        cmp     byte [rsi], '['
        je      .notsca
        mov     rax, [rbx+HL_ADDR]
        cmp     rax, r12
        je      .out                    ; already in the destination
        mov     rcx, OP_MOV
        mov     r8, r12
        mov     r9, rax
        call    hl_emit
        jmp     .out
.idx:   cmp     qword [rbx+HL_KIND], KIND_ARRAY
        je      .idx64
        cmp     qword [rbx+HL_KIND], KIND_U8
        je      .sidx
        cmp     qword [rbx+HL_KIND], KIND_BIT
        je      .sidx
        jmp     .notarr
        ; ---- 小元素数组（u8 / bit）读取 ----
        ; 两者寻址形状相同（base<<32|idx），只有 opcode 不同，
        ; 所以共用一段代码，按 KIND 选 opcode 三元组。
.sidx:  mov     r15d, OP_LDB            ; 寄存器下标
        mov     r13d, OP_LDBI           ; 常量下标
        cmp     qword [rbx+HL_KIND], KIND_U8
        je      .sidxk
        mov     r15d, OP_BT
        mov     r13d, OP_BTI
.sidxk: mov     [g_hl_sop], r15         ; 暂存：寄存器下标版
        mov     [g_hl_sop2], r13        ; 常量下标版
        inc     rsi
        call    hl_ws
        mov     r14, rsi
        movzx   eax, byte [rsi]
        cmp     al, '0'
        jb      .uidxgen
        cmp     al, '9'
        ja      .uidxgen
        call    hl_num
        mov     r13, rax
        call    hl_ws
        cmp     byte [rsi], ']'
        jne     .uidxback
        inc     rsi
        mov     rcx, [g_hl_sop2]
        mov     r8, r12
        mov     r9, [rbx+HL_ADDR]
        call    hl_emit
        mov     [rax+C_TTRUE], r13      ; 常量下标的立即数走 TTRUE 位
        jmp     .out
.uidxback: mov  rsi, r14
.uidxgen:
        mov     r14, rsi
        call    hl_atom_reg
        cmp     rax, 16
        jae     .uidxfull
        mov     r13, rax
        call    hl_ws
        cmp     byte [rsi], ']'
        jne     .uidxfull2
        inc     rsi
        mov     rax, [rbx+HL_ADDR]
        shl     rax, 32
        or      rax, r13
        mov     rcx, [g_hl_sop]
        mov     r8, r12
        mov     r9, rax
        call    hl_emit
        jmp     .out
.uidxfull2: mov rsi, r14
.uidxfull:
        ; 下标是复杂表达式：算进临时寄存器，再 ldb(base<<32|idx)
        mov     rsi, r14
        call    hl_talloc
        mov     r13, rax
        mov     rdi, r13
        call    hl_expr
        cmp     qword [g_hl_err], 0
        jne     .out
        call    hl_ws
        cmp     byte [rsi], ']'
        jne     .badbrack
        inc     rsi
        mov     rax, [rbx+HL_ADDR]
        shl     rax, 32
        or      rax, r13
        mov     rcx, [g_hl_sop]
        mov     r8, r12
        mov     r9, rax
        call    hl_emit
        call    hl_tfree
        jmp     .out
.idx64: inc     rsi
        call    hl_ws
        mov     r14, rsi
        ; 下标是立即数？ 一格 lda 直接算绝对地址
        movzx   eax, byte [rsi]
        cmp     al, '0'
        jb      .idxgen
        cmp     al, '9'
        ja      .idxgen
        call    hl_num
        mov     r13, rax
        call    hl_ws
        cmp     byte [rsi], ']'
        jne     .idxback
        inc     rsi
        mov     rax, [rbx+HL_ADDR]
        add     rax, r13
        mov     rcx, OP_LDA
        mov     r8, r12
        mov     r9, rax
        call    hl_emit
        jmp     .out
.idxback: mov    rsi, r14
.idxgen:
        ; 下标是常驻寄存器？ 一格 ldax 完成
        mov     r14, rsi
        call    hl_atom_reg
        cmp     rax, 16
        jae     .idxfull
        mov     r13, rax
        call    hl_ws
        cmp     byte [rsi], ']'
        jne     .idxfull2
        inc     rsi
        mov     rax, [rbx+HL_ADDR]
        shl     rax, 32
        or      rax, r13
        mov     rcx, OP_LDAX
        mov     r8, r12
        mov     r9, rax
        call    hl_emit
        jmp     .out
.idxfull2: mov   rsi, r14
.idxfull:
        mov     rsi, r14
        call    hl_talloc
        mov     r13, rax
        mov     rdi, r12           ; 下标算进 dst
        call    hl_expr
        cmp     qword [g_hl_err], 0
        jne     .out
        call    hl_ws
        cmp     byte [rsi], ']'
        jne     .badbrack
        inc     rsi
        ; 下标是复杂表达式时原本发三格：ldi base / add / ldw。但「基址 +
        ; 下标」本来就是一条 lea 能做完的事，ldax 正是为此设的操作码，
        ; 改发一格 ldax（base<<32 | idx）。下标算在 r12 里，临时槽 r13
        ; 只是占位，不再需要。
        mov     rcx, OP_LDAX
        mov     r8, r12
        mov     rax, [rbx+HL_ADDR]
        shl     rax, 32
        or      rax, r12
        mov     r9, rax
        call    hl_emit
        call    hl_tfree
        jmp     .out
.undefined:
.undef: mov     eax, E_UNDEF
        jmp     .err
.notarr: mov    eax, E_NOTARR
        jmp     .err
.notsca: mov    eax, E_NOTSCA
        jmp     .err
.badbrack: mov  eax, E_RBRACK
        jmp     .err
.badexpr: mov   eax, E_EXPR
.err:   call    hl_err
.out:   add     rsp, 0x28
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        ret

;---------------------------------------------------------------------
;  emit(op, a, b) 原子：运行期往表尾追加一格
;    in : rsi -> '('   rdi = 收「新格号」的目标槽
;  生成三格 LDI 把 op/a/b 装进临时槽，再一格 OP_EMIT 交给运行时；
;  运行时把新格号写回 rdi 指定的槽。这就是「程序在跑的时候长出新格子」。
;---------------------------------------------------------------------
hl_genatom:
        push    rbx
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x20
        mov     r12, rdi                ; 目标槽
        inc     rsi                     ; 跳过 '('
        call    hl_ws
        movzx   eax, byte [rsi]
        cmp     al, '0'
        jb      .ganame
        cmp     al, '9'
        ja      .ganame
        call    hl_num
        mov     r13, rax
        jmp     .gaop
.ganame:
        call    hl_ident
        test    rdx, rdx
        jz      .gbexpr
        mov     rcx, rax
        call    hl_opname
        cmp     rax, -1
        je      .gbopbad
        mov     r13, rax
.gaop:  call    hl_ws
        cmp     byte [rsi], ','
        jne     .gbbrack
        inc     rsi
        call    hl_ws

        call    hl_talloc
        mov     rbx, rax                ; 槽：操作码
        mov     rcx, OP_LDI
        mov     r8, rbx
        mov     r9, r13
        call    hl_emit

        call    hl_ws
        call    hl_talloc
        mov     r14, rax                ; 槽：A 操作数
        mov     rdi, r14
        call    hl_expr
        cmp     qword [g_hl_err], 0
        jne     .gbout
        call    hl_ws
        cmp     byte [rsi], ','
        jne     .gbbrack
        inc     rsi
        call    hl_ws
        call    hl_talloc
        mov     r15, rax                ; 槽：B 操作数
        mov     rdi, r15
        call    hl_expr
        cmp     qword [g_hl_err], 0
        jne     .gbout
        call    hl_ws
        xor     r13d, r13d              ; 第 4 参数（新格的 next）还没有
        cmp     byte [rsi], ','
        jne     .gbclose
        inc     rsi
        call    hl_ws
        call    hl_talloc
        mov     r13, rax
        mov     rdi, r13
        call    hl_expr
        cmp     qword [g_hl_err], 0
        jne     .gbout
        inc     r13                     ; 槽号+1，0 表示「没给」
        call    hl_ws
.gbclose:
        cmp     byte [rsi], ')'
        jne     .gbbrack
        inc     rsi

        mov     rcx, OP_EMIT
        mov     r8, rbx
        mov     r9, r14
        call    hl_emit
        test    rax, rax
        jz      .gbout
        mov     [rax+C_TTRUE], r15
        mov     [rax+C_TFALSE], r12
        mov     [rax+C_VER], r13
        call    hl_tfree
        call    hl_tfree
        call    hl_tfree
        jmp     .gbout
.gbopbad: mov   eax, E_OP
        jmp     .gberr
.gbbrack: mov  eax, E_RBRACK
        jmp     .gberr
.gbexpr: mov   eax, E_EXPR
.gberr:   call    hl_err
.gbout:   add     rsp, 0x20
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        ret

;---------------------------------------------------------------------
;  sys(n, a, b, c) atom -- the one cell that reaches the OS
;    in : rsi -> '('   rdi = destination slot
;   out: the whole syscall lives in exactly one cell
;
;  Shape: A=dest slot, B=index(immediate), TTRUE/TFALSE/AUX=argument slots.
;  An absent argument is -1: slot 0 is a perfectly good slot and cannot
;  double as "missing".
;
;  The index must be a literal -- the verifier range-checks it. A computed
;  index would make a cell's meaning depend on runtime data, and a table
;  whose rows change meaning is no longer a table.
;---------------------------------------------------------------------
hl_sysatom:
        push    rbx
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x20
        mov     r12, rdi                ; destination slot
        xor     r14, r14                ; argument temps allocated
        inc     rsi                     ; skip '('
        call    hl_ws
        movzx   eax, byte [rsi]
        cmp     al, '0'
        jb      .sbad
        cmp     al, '9'
        ja      .sbad
        call    hl_num
        cmp     rax, SYS_COUNT
        jae     .sbadsys
        mov     r15, rax                ; syscall index
        mov     rbx, -1                 ; arg0
        mov     r13, -1                 ; arg1
        mov     qword [g_hl_sq], -1     ; arg2

        call    hl_ws
        cmp     byte [rsi], ','
        jne     .sclose
        inc     rsi
        call    hl_ws
        call    hl_talloc
        inc     r14
        mov     rbx, rax
        mov     rdi, rbx
        call    hl_expr
        cmp     qword [g_hl_err], 0
        jne     .sout
        call    hl_ws
        cmp     byte [rsi], ','
        jne     .sclose
        inc     rsi
        call    hl_ws
        call    hl_talloc
        inc     r14
        mov     r13, rax
        mov     rdi, r13
        call    hl_expr
        cmp     qword [g_hl_err], 0
        jne     .sout
        call    hl_ws
        cmp     byte [rsi], ','
        jne     .sclose
        inc     rsi
        call    hl_ws
        call    hl_talloc
        inc     r14
        mov     [g_hl_sq], rax
        mov     rdi, rax
        call    hl_expr
        cmp     qword [g_hl_err], 0
        jne     .sout
        call    hl_ws
.sclose:
        cmp     byte [rsi], ')'
        jne     .sbrack
        inc     rsi

        mov     rcx, OP_SYS
        mov     r8, r12
        mov     r9, r15
        call    hl_emit
        test    rax, rax
        jz      .sout
        mov     [rax+C_TTRUE], rbx
        mov     [rax+C_TFALSE], r13
        mov     rcx, [g_hl_sq]
        mov     [rax+C_AUX], rcx
        jmp     .sout
.sbad:  mov     eax, E_EXPR
        jmp     .serr
.sbadsys:
        mov     eax, E_SYSNO
        jmp     .serr
.sbrack:
        mov     eax, E_RBRACK
        jmp     .serr
.serr:  call    hl_err
.sout:  test    r14, r14
        jz      .sfree
        push    rax
        call    hl_tfree
        pop     rax
        dec     r14
        jmp     .sout
.sfree: add     rsp, 0x20
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        ret

;---------------------------------------------------------------------
;  Array builtins -- the batch core's language surface
;
;    sumv(a,n)  dotv(a,b,n)  addv(c,a,b,n)  am2v(c,a,b,n)  mulv(c,a,b,n)
;    axpyv(c,a,k,n)  maddv(c,a,b,n)  matmul(c,a,b,n)
;    minv(a,n)  maxv(a,n)  absv(c,a,n)
;
;  Each emits ONE cell: allocate five scratch words for the descriptor,
;  fill them with ldi, then a single OP_BATCH. A loop over 50k elements
;  becomes one grid step -- the vector unit does the walking.
;
;  Base addresses must be array names. A computed base still works via
;  emit(batch, ...), but the descriptor has to be filled by hand then;
;  this is the fast path for the common shape.
;
;  Sets rax = 1 when handled, 0 when the name is not a builtin (the
;  caller then falls through to emit / sys / variable).
;---------------------------------------------------------------------
hl_try_batch:
        push    rbx
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x20
        mov     r12, rdi                ; destination slot
        xor     r15, r15                ; kernel id
        ; Every temp allocated below is released by .ret, which rewinds the
        ; pool to this depth. It lives in the frame, not in a global:
        ; hl_batch_n -> hl_expr -> hl_atom -> hl_try_batch re-enters this
        ; routine, and a global would be overwritten by the nested call,
        ; leaking two temps per `batch` whose length is an expression.
        mov     rax, [g_hl_tmp]
        mov     [rsp+0x08], rax
        lea     rbx, [kw_sumv]
        mov     rcx, [g_hl_tname]
        mov     rdx, [g_hl_tlen]
        mov     r8, rbx
        call    hl_kw
        test    rax, rax
        jnz     .have
        mov     r15, 1
        mov     rcx, [g_hl_tname]
        mov     rdx, [g_hl_tlen]
        lea     r8, [kw_dotv]
        call    hl_kw
        test    rax, rax
        jnz     .have
        mov     r15, 2
        mov     rcx, [g_hl_tname]
        mov     rdx, [g_hl_tlen]
        lea     r8, [kw_addv]
        call    hl_kw
        test    rax, rax
        jnz     .have
        mov     r15, 3
        mov     rcx, [g_hl_tname]
        mov     rdx, [g_hl_tlen]
        lea     r8, [kw_am2v]
        call    hl_kw
        test    rax, rax
        jnz     .have
        mov     r15, 4
        mov     rcx, [g_hl_tname]
        mov     rdx, [g_hl_tlen]
        lea     r8, [kw_mulv]
        call    hl_kw
        test    rax, rax
        jnz     .have
        mov     r15, 5
        mov     rcx, [g_hl_tname]
        mov     rdx, [g_hl_tlen]
        lea     r8, [kw_axpyv]
        call    hl_kw
        test    rax, rax
        jnz     .have
        mov     r15, 6
        mov     rcx, [g_hl_tname]
        mov     rdx, [g_hl_tlen]
        lea     r8, [kw_matmul]
        call    hl_kw
        test    rax, rax
        jnz     .have
        mov     r15, 7
        mov     rcx, [g_hl_tname]
        mov     rdx, [g_hl_tlen]
        lea     r8, [kw_minv]
        call    hl_kw
        test    rax, rax
        jnz     .have
        mov     r15, 8
        mov     rcx, [g_hl_tname]
        mov     rdx, [g_hl_tlen]
        lea     r8, [kw_maxv]
        call    hl_kw
        test    rax, rax
        jnz     .have
        mov     r15, 10
        mov     rcx, [g_hl_tname]
        mov     rdx, [g_hl_tlen]
        lea     r8, [kw_maddv]
        call    hl_kw
        test    rax, rax
        jnz     .have
        mov     r15, 9
        mov     rcx, [g_hl_tname]
        mov     rdx, [g_hl_tlen]
        lea     r8, [kw_absv]
        call    hl_kw
        test    rax, rax
        jnz     .have
        ; ---- f64 kernels: the same five descriptor shapes as the
        ; integer ones, only the numbers differ. kf_* read the same D_*
        ; layout, so the front end needs nothing float-specific beyond
        ; the names and one form per signature.
        mov     rcx, [g_hl_tname]
        mov     rdx, [g_hl_tlen]
        lea     r8, [kw_fsumv]
        call    hl_kw
        test    rax, rax
        jz      .nkd11
        mov     r15, 11
        jmp     .have
.nkd11:
        mov     rcx, [g_hl_tname]
        mov     rdx, [g_hl_tlen]
        lea     r8, [kw_fdotv]
        call    hl_kw
        test    rax, rax
        jz      .nkd12
        mov     r15, 12
        jmp     .have
.nkd12:
        mov     rcx, [g_hl_tname]
        mov     rdx, [g_hl_tlen]
        lea     r8, [kw_faddv]
        call    hl_kw
        test    rax, rax
        jz      .nkd13
        mov     r15, 13
        jmp     .have
.nkd13:
        mov     rcx, [g_hl_tname]
        mov     rdx, [g_hl_tlen]
        lea     r8, [kw_fmulv]
        call    hl_kw
        test    rax, rax
        jz      .nkd14
        mov     r15, 14
        jmp     .have
.nkd14:
        mov     rcx, [g_hl_tname]
        mov     rdx, [g_hl_tlen]
        lea     r8, [kw_fsaxpy]
        call    hl_kw
        test    rax, rax
        jz      .nkd15
        mov     r15, 15
        jmp     .have
.nkd15:
        mov     rcx, [g_hl_tname]
        mov     rdx, [g_hl_tlen]
        lea     r8, [kw_fscalev]
        call    hl_kw
        test    rax, rax
        jz      .nkd16
        mov     r15, 16
        jmp     .have
.nkd16:
        mov     rcx, [g_hl_tname]
        mov     rdx, [g_hl_tlen]
        lea     r8, [kw_fmaddv]
        call    hl_kw
        test    rax, rax
        jz      .nkd17
        mov     r15, 17
        jmp     .have
.nkd17:
        lea     r8, [kw_gsumv]
        call    hl_kw
        test    rax, rax
        jz      .nkd18
        mov     r15, BK_GSUM
        jmp     .have
.nkd18:
        xor     eax, eax
        jmp     .ret
.have:
        call    hl_ws
        cmp     byte [rsi], '('
        jne     .no
        inc     rsi
        ; ---- five descriptor words, then the argument list ----
        ; The descriptor lives in scratch, so every field is written with
        ; `sta`, whose operands are  A = source slot,  B = absolute word.
        ; Getting those two the other way round is silent: the cell stays
        ; structurally legal, the descriptor just holds slot numbers.
        mov     rax, [g_hl_word]
        lea     rcx, [rax+5]
        cmp     rcx, SCRATCH_W-1
        jae     .nomem
        mov     [g_hl_word], rcx
        mov     [g_hl_desc], rax

        ; ---- pick the argument shape of this kernel ----
        ;   A  (a, n)        sumv minv maxv
        ;   B  (a, b, n)     dotv
        ;   C  (c, a, b, n)  addv am2v mulv matmul maddv
        ;   D  (c, a, k, n)  axpyv
        ;   E  (c, a, n)     absv
        cmp     r15, 1
        je      .formB
        cmp     r15, 5
        je      .formD
        cmp     r15, 9
        je      .formE
        cmp     r15, 0
        je      .formA
        cmp     r15, 7
        je      .formA
        cmp     r15, 8
        je      .formA
        cmp     r15, BK_GSUM            ; gsumv(a, n)
        je      .formA
        cmp     r15, 11              ; fsumv   (a, n)
        je      .formA
        cmp     r15, 12              ; fdotv   (a, b, n)
        je      .formB
        cmp     r15, 15              ; fsaxpy  (c, a, k, n)
        je      .formD
        cmp     r15, 16              ; fscalev (c, a, k, n)
        je      .formD
        jmp     .formC               ; faddv fmulv fmaddv

;--------------------------- shape parsing ---------------------------
.formA: call    hl_desc_base
        test    rax, rax
        jz      .no
        xor     edx, edx
        call    hl_desc_put            ; D_A
        call    hl_comma
        test    rax, rax
        jz      .no
        call    hl_batch_n
        test    rax, rax
        jz      .no
        mov     edx, 3
        call    hl_desc_put            ; D_N
        jmp     .emit

.formB: call    hl_desc_base
        test    rax, rax
        jz      .no
        xor     edx, edx
        call    hl_desc_put            ; D_A
        call    hl_comma
        test    rax, rax
        jz      .no
        call    hl_desc_base
        test    rax, rax
        jz      .no
        mov     edx, 1
        call    hl_desc_put            ; D_B
        call    hl_comma
        test    rax, rax
        jz      .no
        call    hl_batch_n
        test    rax, rax
        jz      .no
        mov     edx, 3
        call    hl_desc_put            ; D_N
        jmp     .emit

.formC: call    hl_desc_base
        test    rax, rax
        jz      .no
        mov     edx, 2
        call    hl_desc_put            ; D_C
        call    hl_comma
        test    rax, rax
        jz      .no
        call    hl_desc_base
        test    rax, rax
        jz      .no
        xor     edx, edx
        call    hl_desc_put            ; D_A
        call    hl_comma
        test    rax, rax
        jz      .no
        call    hl_desc_base
        test    rax, rax
        jz      .no
        mov     edx, 1
        call    hl_desc_put            ; D_B
        call    hl_comma
        test    rax, rax
        jz      .no
        call    hl_batch_n
        test    rax, rax
        jz      .no
        mov     edx, 3
        call    hl_desc_put            ; D_N
        jmp     .emit

.formD: mov     qword [g_hl_bkf], 0
        cmp     r15, 15                 ; fsaxpy
        je      .formDf
        cmp     r15, 16                 ; fscalev
        je      .formDf
        jmp     .formDg
.formDf: mov    qword [g_hl_bkf], 1
.formDg: call   hl_desc_base
        test    rax, rax
        jz      .no
        mov     edx, 2
        call    hl_desc_put            ; D_C
        call    hl_comma
        test    rax, rax
        jz      .no
        call    hl_desc_base
        test    rax, rax
        jz      .no
        xor     edx, edx
        call    hl_desc_put            ; D_A
        call    hl_comma
        test    rax, rax
        jz      .no
        call    hl_batch_n             ; the scalar k
        test    rax, rax
        jz      .no
        mov     edx, 4
        call    hl_desc_put            ; D_K
        call    hl_comma
        test    rax, rax
        jz      .no
        call    hl_batch_n
        test    rax, rax
        jz      .no
        mov     edx, 3
        call    hl_desc_put            ; D_N
        jmp     .emit

.formE: call    hl_desc_base
        test    rax, rax
        jz      .no
        mov     edx, 2
        call    hl_desc_put            ; D_C
        call    hl_comma
        test    rax, rax
        jz      .no
        call    hl_desc_base
        test    rax, rax
        jz      .no
        xor     edx, edx
        call    hl_desc_put            ; D_A
        call    hl_comma
        test    rax, rax
        jz      .no
        call    hl_batch_n
        test    rax, rax
        jz      .no
        mov     edx, 3
        call    hl_desc_put            ; D_N
        jmp     .emit

.emit:          call    hl_ws
        cmp     byte [rsi], ')'
        jne     .brack
        inc     rsi
        mov     rcx, OP_BATCH
        mov     r8, r12
        mov     r9, r15
        call    hl_emit
        test    rax, rax
        jz      .no
        mov     rcx, [g_hl_desc]
        mov     [rax+C_TTRUE], rcx
        mov     eax, 1
        jmp     .ret
.no:    xor     eax, eax
        jmp     .ret
.brack: mov     eax, E_RBRACK
        call    hl_err
        xor     eax, eax
        jmp     .ret
.nomem: mov     eax, E_MEM
        call    hl_err
        xor     eax, eax
.ret:           mov     rcx, [rsp+0x08]
        mov     [g_hl_tmp], rcx
        add     rsp, 0x20
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        ret

;---------------------------------------------------------------------
;  hl_comma -- skip a ',' and the whitespace around it.
;  rax = 1 on success, 0 when the argument list ends early.
;---------------------------------------------------------------------
hl_comma:
        call    hl_ws
        cmp     byte [rsi], ','
        jne     .no
        inc     rsi
        call    hl_ws
        mov     eax, 1
        ret
.no:    xor     eax, eax
        ret

;---------------------------------------------------------------------
;  hl_desc_base -- read an array NAME at rsi.
;  rax = 1 and r13 = its word index on success; 0 without consuming
;  input otherwise.
;
;  Deliberately name-only: `a[i]` is a load, not a base. A computed base
;  still works through emit(batch, ...), with the descriptor filled by
;  hand.
;---------------------------------------------------------------------
hl_desc_base:
        push    rbx
        mov     r13, rsi
        call    hl_ws
        call    hl_ident
        test    rdx, rdx
        jz      .no
        mov     rcx, rax
        call    hl_symfind
        test    rax, rax
        jz      .no
        mov     rbx, rax
        call    hl_ws
        cmp     byte [rsi], '['
        je      .no
        mov     rax, [rbx+HL_KIND]
        cmp     rax, KIND_ARRAY
        jne     .no
        mov     r13, [rbx+HL_ADDR]
        mov     qword [g_hl_nlit], 1    ; a base is always a constant
        mov     eax, 1
        pop     rbx
        ret
.no:    mov     rsi, r13
        xor     eax, eax
        pop     rbx
        ret

;---------------------------------------------------------------------
;  hl_batch_n -- read a length or scalar operand.
;  Value lands in r13; g_hl_nlit = 1 when r13 is a literal, 0 when it is
;  the number of a slot that already holds the value.
;
;  Anything that is not a bare literal goes through the normal expression
;  path into a temp slot, so `sumv(a, N)`, `sumv(a, n+n)` and
;  `sumv(a, 50000)` all work. The temp goes back to the pool at .ret.
;---------------------------------------------------------------------
hl_batch_n:
        push    rbx
        push    r15
        mov     r14, rsi
        call    hl_ws
        ; 字面量，允许一个前导负号：axpyv(c, a, -5, n)
        ; 负斜率是这个内核的常规用法（反向累加、递减），没理由为了一个
        ; 常数逼用户先写 `var k = -5`。回退点 r14 在跳过负号之前，
        ; 所以解析失败时整段（含负号）原样回滚。
        xor     r15d, r15d              ; 负号标记
        cmp     byte [rsi], '-'
        jne     .nk
        mov     r15d, 1
        inc     rsi
        call    hl_ws
.nk:    movzx   eax, byte [rsi]
        cmp     al, '0'
        jb      .gen
        cmp     al, '9'
        ja      .gen
        ; a literal -- but only if nothing follows that would make it part
        ; of a larger expression (a+1, 3*N, ...)
        ; fsaxpy/fscalev take k as an f64, so their scalar literal
        ; must be parsed as one. hl_num would read `2.0` as the integer
        ; 2 and the kernel would then use 5e-324 as the multiplier --
        ; silently, because the bit pattern is a perfectly good double.
        mov     rbx, rsi
        cmp     qword [g_hl_bkf], 0
        je      .intlit
        call    hl_fnum
        test    rdx, rdx
        jz      .intlit
        mov     r13, rax
        test    r15d, r15d
        jz      .lit
        mov     rcx, 0x8000000000000000
        xor     r13, rcx
        jmp     .lit
.intlit:
        mov     rsi, rbx
        call    hl_num
        mov     r13, rax
        test    r15d, r15d
        jz      .lit
        neg     r13
.lit:
        call    hl_ws
        movzx   eax, byte [rsi]
        cmp     al, '+'
        je      .back
        cmp     al, '-'
        je      .back
        cmp     al, '*'
        je      .back
        cmp     al, '/'
        je      .back
        cmp     al, '%'
        je      .back
        mov     qword [g_hl_nlit], 1
        mov     eax, 1
        pop     r15
        pop     rbx
        ret
.back:  mov     rsi, r14
.gen:   mov     rsi, r14
        call    hl_talloc
        mov     rbx, rax
        mov     rdi, rbx
        call    hl_expr
        cmp     qword [g_hl_err], 0
        jne     .no
        ; rbx holds the temp that carries the value. It has to survive
        ; until hl_desc_put stores it, so record the pool depth at that
        ; point and let .ret rewind to it -- hl_expr inside allocated its
        ; own nested temps, and every one of those is dead by now.
        mov     r13, rbx
        mov     qword [g_hl_nlit], 0
        mov     eax, 1
        pop     r15
        pop     rbx
        ret
.no:    mov     rsi, r14
        xor     eax, eax
        pop     r15
        pop     rbx
        ret

;---------------------------------------------------------------------
;  hl_desc_put -- write one descriptor field.
;
;  in: rdx = field offset (0..4), r13 = value, g_hl_nlit says whether the
;  value is a constant or a slot number. The descriptor word is always
;  g_hl_desc.
;
;  `sta` is  mem[B] = slot[A].  So a constant needs an `ldi` into a temp
;  first, and a value that already sits in a slot is a single `sta`.
;---------------------------------------------------------------------
hl_desc_put:
        push    rbx
        push    r12
        push    r14
        mov     r12, rdx                ; field offset
        cmp     qword [g_hl_nlit], 0
        je      .slot
        ; ---- constant: ldi t, value ; sta t -> [desc+field] ----
        call    hl_talloc
        mov     r14, rax
        mov     rcx, OP_LDI
        mov     r8, r14
        mov     r9, r13
        call    hl_emit
        mov     rcx, OP_STA
        mov     r8, r14                 ; A = source slot
        mov     r9, [g_hl_desc]
        add     r9, r12                 ; B = address word
        call    hl_emit
        jmp     .done
.slot:  ; ---- already in a slot: one sta ----
        mov     rcx, OP_STA
        mov     r8, r13                 ; A = source slot
        mov     r9, [g_hl_desc]
        add     r9, r12                 ; B = address word
        call    hl_emit
.done:  pop     r14
        pop     r12
        pop     rbx
        ret

; 操作码名字 -> 操作码编号（emit/patch 用）。找不到返回 -1
; rcx=名字 rdx=长度 -> rax
hl_opname:
        push    rbx
        push    r12
        push    r13
        push    r14
        push    r15
        mov     r12, rcx
        mov     r13, rdx
        xor     r14, r14
.l:     cmp     r14, OP_COUNT
        jae     .no
        lea     rbx, [op_names]
        mov     rbx, [rbx+r14*8]
        xor     r15, r15
.c:     cmp     r15, r13
        jae     .end
        movzx   eax, byte [r12+r15]
        movzx   ecx, byte [rbx+r15]
        cmp     eax, ecx
        jne     .nx
        inc     r15
        jmp     .c
.end:   cmp     byte [rbx+r13], 0
        jne     .nx
        mov     rax, r14
        jmp     .o
.nx:    inc     r14
        jmp     .l
.no:    mov     rax, -1
.o:     pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        ret

;---------------------------------------------------------------------
;  复合赋值右半：dst = dst <op> EXPR
;    in : rdi = 已经持有左值的寄存器, g_hl_copch = 运算符字符
;    左值在寄存器里，所以「+=」可以直接折成 addi/madd，零搬运。
;---------------------------------------------------------------------
hl_copnd:
        push    rbx
        push    r12
        push    r13
        push    r14
        sub     rsp, 0x20
        mov     r12, rdi
        call    hl_ws
        mov     r13, [g_hl_copch]
        ; '+' 先试累计折叠： x += a*b  一条 madd
        cmp     r13b, '+'
        jne     .nofold
        mov     rdi, r12
        call    hl_try_madd
        cmp     rax, 1
        je      .out
.nofold:
        ; 右操作数是常驻寄存器、后面不接 * / % 时直接用，零临时
        mov     r14, rsi
        call    hl_atom_reg
        cmp     rax, -1
        je      .gen
        mov     [rsp+0x08], rax
        call    hl_ws
        movzx   eax, byte [rsi]
        cmp     al, '*'
        je      .back
        cmp     al, '/'
        je      .back
        cmp     al, '%'
        je      .back
        mov     rcx, OP_ADD
        cmp     r13b, '+'
        je      .e1
        mov     rcx, OP_SUB
        cmp     r13b, '-'
        je      .e1
        mov     rcx, OP_MUL
        cmp     r13b, '*'
        je      .e1
        mov     rcx, OP_DIV
        cmp     r13b, '/'
        je      .e1
        mov     rcx, OP_MOD
.e1:    mov     r8, r12
        mov     r9, [rsp+0x08]
        call    hl_emit
        jmp     .out
.back:  mov     rsi, r14
.gen:   ; 立即数：+ * % 有单格形式，- / 退两格
        movzx   eax, byte [rsi]
        cmp     al, '0'
        jb      .full
        cmp     al, '9'
        ja      .full
        mov     r14, rsi
        call    hl_num
        mov     rbx, rax
        call    hl_sp
        movzx   eax, byte [rsi]
        cmp     al, '*'
        je      .roll
        cmp     al, '/'
        je      .roll
        cmp     al, '%'
        je      .roll
        mov     rcx, OP_ADDI
        cmp     r13b, '+'
        je      .imm
        mov     rcx, OP_MULI
        cmp     r13b, '*'
        je      .imm
        mov     rcx, OP_MODI
        cmp     r13b, '%'
        je      .imm
        call    hl_talloc
        mov     r15, rax
        mov     rcx, OP_LDI
        mov     r8, r15
        mov     r9, rbx
        call    hl_emit
        mov     rcx, OP_SUB
        cmp     r13b, '-'
        je      .imm2
        mov     rcx, OP_DIV
.imm2:  mov     r8, r12
        mov     r9, r15
        call    hl_emit
        call    hl_tfree
        jmp     .out
.imm:   mov     r8, r12
        mov     r9, rbx
        call    hl_emit
        jmp     .out
.roll:  mov     rsi, r14
.full:  call    hl_talloc
        mov     rbx, rax
        mov     rdi, rbx
        call    hl_term
        call    hl_ws
        mov     rcx, OP_ADD
        cmp     r13b, '+'
        je      .e2
        mov     rcx, OP_SUB
        cmp     r13b, '-'
        je      .e2
        mov     rcx, OP_MUL
        cmp     r13b, '*'
        je      .e2
        mov     rcx, OP_DIV
        cmp     r13b, '/'
        je      .e2
        mov     rcx, OP_MOD
.e2:    mov     r8, r12
        mov     r9, rbx
        call    hl_emit
        call    hl_tfree
.out:   add     rsp, 0x20
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        ret

;---------------------------------------------------------------------
;  条件： EXPR (<|>|==|!=) EXPR
;  结果格写进 C_TTRUE/C_TFALSE，指向当前块的 g_hl_lbt / g_hl_lbf
;---------------------------------------------------------------------
hl_cond:
        push    rbx
        push    r12
        push    r13
        sub     rsp, 0x20
        ; 一个条件里可能串联多个比较（&& / ||）。每一次比较用
        ; g_hl_clbt / g_hl_clbf 作为自己的真/假落点：链尾那一次直接
        ; 落到块的真/假标签，中间那几次落到下一格比较（短路）。
        mov     rax, [g_hl_lbt]
        mov     [g_hl_clbt], rax
        mov     rax, [g_hl_lbf]
        mov     [g_hl_clbf], rax
.parse: mov     r12, rsi
        call    hl_atom_reg
        cmp     rax, -1
        je      .lhsgen
        ; 左边只是「一个名字」还不够：后面若跟着算术运算符（k % 2 == 0、
        ; a + b > c），那这个名字不是整个左值，退回去走完整表达式路径。
        movzx   ecx, byte [rsi]
        cmp     cl, '*'
        je      .lhsgen
        cmp     cl, '/'
        je      .lhsgen
        cmp     cl, '%'
        je      .lhsgen
        cmp     cl, '+'
        je      .lhsgen
        cmp     cl, '-'
        je      .lhsgen
        mov     [g_hl_cl], rax          ; 左边已经在寄存器里
        mov     qword [g_hl_lreg], 1
        jmp     .op
.lhsgen:
        mov     rsi, r12
        mov     qword [g_hl_lreg], 0
        call    hl_talloc
        mov     r12, rax
        mov     rdi, r12
        call    hl_expr
        cmp     qword [g_hl_err], 0
        jne     .out
        mov     [g_hl_cl], r12
.op:    call    hl_ws
        movzx   eax, byte [rsi]
        cmp     al, '<'
        je      .lt
        cmp     al, '>'
        je      .gt
        cmp     al, '='
        je      .eq
        cmp     al, '!'
        je      .ne
        mov     eax, E_COND
        call    hl_err
        jmp     .out
        ; <= 就是 !(b < a)：不新增指令，借 lt 交换两边 + 交换真假落点
        ; >= 就是 !(a < b)：只交换真假落点
.lt:    mov     r13d, 1
        inc     rsi
        cmp     byte [rsi], '='
        jne     .rhs
        mov     r13d, 5
        inc     rsi
        jmp     .rhs
.gt:    mov     r13d, 2
        inc     rsi
        cmp     byte [rsi], '='
        jne     .rhs
        mov     r13d, 6
        inc     rsi
        jmp     .rhs
.eq:    cmp     byte [rsi+1], '='
        jne     .badc
        mov     r13d, 3
        add     rsi, 2
        jmp     .rhs
.ne:    cmp     byte [rsi+1], '='
        jne     .badc
        mov     r13d, 4
        add     rsi, 2
.rhs:   call    hl_ws
        mov     rbx, rsi
        mov     qword [g_hl_rreg], 0
        call    hl_atom_reg
        mov     [rsp+0x08], rax          ; r13 存着比较类型，不能借用
        cmp     rax, -1
        je      .rhsgen
        cmp     rax, 16
        jae     .rhsback                 ; 不是合法寄存器号
        call    hl_ws
        cmp     byte [rsi], '{'
        jne     .rhsback
        mov     rbx, [rsp+0x08]
        mov     qword [g_hl_rreg], 1
        jmp     .emit
.rhsback: mov   rsi, rbx
.rhsgen:
        mov     rsi, rbx
        call    hl_talloc
        mov     rbx, rax
        mov     rdi, rbx
        call    hl_expr
        cmp     qword [g_hl_err], 0
        jne     .out
        call    hl_ws
.emit:  mov     r12, [g_hl_cl]
        mov     rcx, OP_LT
        mov     r8, r12
        mov     r9, rbx
        mov     qword [g_hl_flip], 0    ; 交换真/假落点？
        cmp     r13d, 3
        je      .isjz
        cmp     r13d, 4
        je      .isjnz
        jmp     .pick
.isjz:  mov     rcx, OP_JZ
        jmp     .pick
.isjnz: mov     rcx, OP_JNZ
.pick:  cmp     r13d, 2
        je      .swapop
        cmp     r13d, 5
        je      .swapall
        cmp     r13d, 6
        je      .swapneg
        jmp     .sc
.swapop: mov    r8, rbx                 ; '>' 交换两边
        mov     r9, r12
        jmp     .sc
.swapall: mov   r8, rbx                 ; '<=' 交换两边 + 交换落点
        mov     r9, r12
.swapneg: mov   qword [g_hl_flip], 1
.sc:    ; ---- 短路：先看后面有没有 && / || ----
        ; 必须在登记 fixup 之前决定，否则这一格的落点已经钉死了。
        ; rcx/r8/r9 是 hl_emit 的操作数，先存进全局，等下原样还原。
        mov     [g_hl_cop], rcx
        mov     [g_hl_cea], r8
        mov     [g_hl_ceb], r9
        mov     r9, [g_hl_clbt]
        mov     r10, [g_hl_clbf]
        mov     qword [g_hl_chain], 0
        call    hl_ws
        cmp     byte [rsi], '&'
        je      .scand
        cmp     byte [rsi], '|'
        jne     .fix
        cmp     byte [rsi+1], '|'
        jne     .badc
        ; A || B ：A 真 -> 块真，A 假 -> 继续判 B
        call    hl_newlabel
        mov     rcx, rax
        mov     rdx, [g_hl_n]
        inc     rdx                     ; 本格还没发出，n 就是本格号
        call    hl_bind
        mov     r10, rax
        mov     r9, [g_hl_lbt]
        add     rsi, 2
        mov     qword [g_hl_chain], 1
        jmp     .fix
.scand: cmp     byte [rsi+1], '&'
        jne     .badc
        ; A && B ：A 假 -> 块假，A 真 -> 继续判 B
        call    hl_newlabel
        mov     rcx, rax
        mov     rdx, [g_hl_n]
        inc     rdx
        call    hl_bind
        mov     r9, rax
        mov     r10, [g_hl_lbf]
        add     rsi, 2
        mov     qword [g_hl_chain], 1
.fix:   cmp     qword [g_hl_flip], 0
        je      .noflip
        xchg    r9, r10                 ; <= / >=：真值落「假」标签
.noflip:
        mov     [g_hl_clbt], r9         ; 本格最终的真/假落点
        mov     [g_hl_clbf], r10
        mov     rcx, [g_hl_cop]         ; 还原 op / A / B
        mov     r8, [g_hl_cea]
        mov     r9, [g_hl_ceb]
        call    hl_emit
        test    rax, rax
        jz      .out
        mov     r12, rax
        mov     rcx, r12
        add     rcx, C_TTRUE
        xor     edx, edx
        mov     r8, [g_hl_clbt]
        call    hl_fixup
        mov     rcx, r12
        add     rcx, C_TFALSE
        xor     edx, edx
        mov     r8, [g_hl_clbf]
        call    hl_fixup
        ; 释放本条件表达式借用的临时寄存器
        cmp     qword [g_hl_lreg], 0
        jne     .f1
        call    hl_tfree
.f1:    cmp     qword [g_hl_rreg], 0
        jne     .f2
        call    hl_tfree
.f2:    cmp     qword [g_hl_chain], 0
        je      .out
        ; 后面还有条件：恢复块级落点，接着解析下一个比较
        mov     rax, [g_hl_lbt]
        mov     [g_hl_clbt], rax
        mov     rax, [g_hl_lbf]
        mov     [g_hl_clbf], rax
        call    hl_ws
        jmp     .parse
.badc:  mov     eax, E_COND
        call    hl_err
.out:   add     rsp, 0x20
        pop     r13
        pop     r12
        pop     rbx
        ret

;---------------------------------------------------------------------
;  块 / 语句
;---------------------------------------------------------------------
hl_block:
        push    rbx
        sub     rsp, 0x20
.l:     call    hl_ws
        cmp     qword [g_hl_err], 0
        jne     .out
        movzx   eax, byte [rsi]
        test    al, al
        jz      .eof
        cmp     al, '}'
        je      .rb
        call    hl_stmt
        jmp     .l
.rb:    inc     rsi
        jmp     .out
.eof:   mov     eax, E_RBRACE
        call    hl_err
.out:   add     rsp, 0x20
        pop     rbx
        ret

; 顶层：读到文件尾为止
;=====================================================================
;  段：<name requires a, b>  ...  </name>
;
;  段 = 一张网格里的一段连续格子 + 一份显式的前置依赖清单。
;  它解决的不是「怎么写」，是「怎么看」：一个几千行的程序，想看某段在
;  干什么、依赖谁、改了会影响谁，不用从头读到尾。
;
;  三条约束，都是为了让段不变成第二个运行时：
;
;  1. 段是纯编译期的。只产生一张表（起始格、长度、依赖），运行时不
;     多一格。没有入口、没有返回地址、没有生命周期。所以它不会把
;     速度换成结构。
;
;  2. 依赖是声明的，不是推导的。编译器不去分析数据流猜「这段用了谁
;     的变量」——那需要真实的别名分析，而现在这块地是空的。写
;     requires 就是写注释，只不过这条注释能被检查。
;
;  3. 依赖不改变执行顺序。格子还是从 0 走到尾。requires 只回答「如果
;     我改了这段，谁要重看」，不生成任何跳转。
;
;  开启 -seg 时在结尾打印整张段表。
;=====================================================================
;  -> rax = 段号；出错时置 g_hl_err 并返回 -1
hl_segopen:
        push    rbx
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x20
        inc     rsi                     ; skip '<'
        call    hl_ws
        call    hl_ident
        test    rdx, rdx
        jz      .ebadname
        mov     r12, rax
        mov     r13, rdx
        call    hl_ws

        mov     rax, [g_hl_nseg]
        cmp     rax, HL_MAXSEG
        jae     .efull
        mov     r14, rax
        imul    rbx, rax, SEG_SZ
        lea     rbx, [g_hl_segtab+rbx]

        mov     [rbx+SEG_NAME], r12
        mov     [rbx+SEG_NLEN], r13
        mov     rax, [g_hl_n]
        mov     [rbx+SEG_START], rax
        mov     rax, [g_hl_line]
        mov     [rbx+SEG_LINE], rax
        mov     qword [rbx+SEG_NDEP], 0
        mov     qword [rbx+SEG_XJMP], 0
        mov     qword [rbx+SEG_END], 0
        xor     eax, eax
.dp:    cmp     rax, HL_MAXDEP
        jae     .dpd
        mov     qword [rbx+SEG_DEPS+rax*8], -1
        inc     rax
        jmp     .dp
.dpd:

        ; ---- 可选 requires ----
        xor     r15, r15                ; 依赖条数
        cmp     byte [rsi], '>'
        je      .push
        mov     rcx, rsi
        lea     r8, [kw_requires]
        call    hl_kw_here
        test    rax, rax
        jz      .eropn
        lea     rsi, [rsi+8]            ; len('requires')
        call    hl_ws
.dl:    call    hl_ident
        test    rdx, rdx
        jz      .eropn
        mov     rcx, rax
        mov     r8, rdx
        ; 'none' 表示「没有前置依赖」，不记条数
        mov     r9, 4
        cmp     r8, r9
        jne     .drec
        cmp     byte [rcx], 'n'
        jne     .drec
        cmp     byte [rcx+1], 'o'
        jne     .drec
        cmp     byte [rcx+2], 'n'
        jne     .drec
        cmp     byte [rcx+3], 'e'
        jne     .drec
        jmp     .dnext
.drec:  cmp     r15, HL_MAXDEP
        jae     .edep
        mov     [rbx+SEG_DEPS+r15*8], rcx       ; 先存名字指针
        mov     [g_hl_segtmpl+r15*8], r8        ; 和长度
        inc     r15
.dnext: call    hl_ws
        cmp     byte [rsi], ','
        jne     .dsep
        inc     rsi
        call    hl_ws
        jmp     .dl
.dsep:  mov     [rbx+SEG_NDEP], r15
        cmp     byte [rsi], '>'
        jne     .eropn

.push:  inc     rsi                     ; skip '>'
        mov     rax, [g_hl_depth]
        cmp     rax, 16
        jae     .edep
        lea     rcx, [g_hl_segstack]
        mov     [rcx+rax*8], r14
        mov     [g_hl_seg], r14
        inc     qword [g_hl_nseg]
        inc     qword [g_hl_depth]
        mov     rax, r14
        jmp     .out

.ebadname: mov  eax, E_SEGNAME
        jmp     .err
.efull: mov     eax, E_SEGFULL
        jmp     .err
.eropn: mov     eax, E_SEGOPEN
        jmp     .err
.edep:  mov     eax, E_SEGDEP
.err:   call    hl_err
        mov     rax, -1
.out:   add     rsp, 0x20
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        ret

;---------------------------------------------------------------------
;  </name>  —— 关段。名字必须和开段时一致，不一致是错误，不是警告：
;  段名对不上通常意味着复制粘贴之后改了头没改尾，而这种错误在
;  「只是注释」的语法里会静默留下一个错位的区间。
;---------------------------------------------------------------------
hl_segclose:
        push    rbx
        push    r12
        push    r13
        push    r14
        sub     rsp, 0x20
        inc     rsi                     ; skip '<'
        inc     rsi                     ; skip '/'
        call    hl_ws
        call    hl_ident
        test    rdx, rdx
        jz      .eropn
        mov     r12, rax
        mov     r13, rdx
        call    hl_ws
        cmp     byte [rsi], '>'
        jne     .eropn
        inc     rsi

        cmp     qword [g_hl_depth], 0
        je      .eropn
        dec     qword [g_hl_depth]
        mov     rax, [g_hl_depth]
        lea     rcx, [g_hl_segstack]
        mov     r14, [rcx+rax*8]

        imul    rbx, r14, SEG_SZ
        lea     rbx, [g_hl_segtab+rbx]
        mov     r8, [rbx+SEG_NLEN]
        cmp     r8, r13
        jne     .emism
        mov     r9, [rbx+SEG_NAME]
        xor     rax, rax
.c:     cmp     rax, r13
        jae     .cok
        movzx   edx, byte [r9+rax]
        movzx   ecx, byte [r12+rax]
        cmp     edx, ecx
        jne     .emism
        inc     rax
        jmp     .c
.cok:   mov     rax, [g_hl_n]
        mov     [rbx+SEG_END], rax

        ; 回到外层段
        cmp     qword [g_hl_depth], 0
        je      .root
        mov     rax, [g_hl_depth]
        dec     rax
        lea     rcx, [g_hl_segstack]
        mov     rax, [rcx+rax*8]
        mov     [g_hl_seg], rax
        jmp     .ok
.root:  mov     qword [g_hl_seg], 0
.ok:    xor     eax, eax
        jmp     .out
.eropn: mov     eax, E_SEGOPEN
        jmp     .err
.emism: mov     eax, E_SEGMISMATCH
.err:   call    hl_err
        mov     rax, -1
.out:   add     rsp, 0x20
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        ret

;---------------------------------------------------------------------
;  rcx = 当前位置, r8 = 关键字 -> rax = 1/0。不吃掉任何输入。
;  与 hl_kw 的区别：hl_kw 要求长度完全相等，这里已经在调用点
;  保证了关键字后面跟的是空白，所以直接比对固定 8 个字节。
;---------------------------------------------------------------------
hl_kw_here:
        xor     eax, eax
        xor     r9, r9
.c:     cmp     r9, 8
        jae     .y
        movzx   r10d, byte [r8+r9]
        test    r10d, r10d
        jz      .tail
        movzx   r11d, byte [rcx+r9]
        cmp     r10d, r11d
        jne     .n
        inc     r9
        jmp     .c
.tail:  ; 关键字已到尾部：后面必须是空白或 '>'
        movzx   r10d, byte [rcx+r9]
        cmp     r10d, ' '
        je      .y
        cmp     r10d, '>'
        je      .y
        cmp     r10d, 9
        je      .y
        jmp     .n
.y:     mov     eax, 1
.n:     ret

;=====================================================================
;  段表报表（-seg）
;
;  一屏看完：哪段、从第几格到第几格、依赖谁。这就是分段的全部价值。
;  依赖名在这一步才解析成段号——顺序写在前面的段可以依赖后面的段，
;  因为整张表已经收完了。
;=====================================================================
v_seg_report:
        push    rbx
        push    rbp
        push    rsi
        push    rdi
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x28

        cmp     qword [g_hl_nseg], 0
        je      .out

        lea     rcx, [s_seg_head]
        call    v_puts

        xor     r12, r12                ; 段号
.sl:    cmp     r12, [g_hl_nseg]
        jae     .sld
        imul    rbx, r12, SEG_SZ
        lea     rbx, [g_hl_segtab+rbx]

        lea     rcx, [s_seg_ind]
        call    v_puts
        mov     rcx, r12
        call    v_u64
        lea     rcx, [s_seg_name]
        call    v_puts
        mov     rcx, [rbx+SEG_NAME]
        mov     rdx, [rbx+SEG_NLEN]
        call    v_write

        lea     rcx, [s_seg_span]
        call    v_puts
        mov     rcx, [rbx+SEG_START]
        call    v_u64
        lea     rcx, [s_seg_dash]
        call    v_puts
        mov     rcx, [rbx+SEG_END]
        call    v_u64
        lea     rcx, [s_seg_cells]
        call    v_puts
        mov     rcx, [rbx+SEG_END]
        sub     rcx, [rbx+SEG_START]
        call    v_u64

        ; ---- 依赖 ----
        lea     rcx, [s_seg_req]
        call    v_puts
        xor     r13, r13
        cmp     qword [rbx+SEG_NDEP], 0
        jne     .dl
        lea     rcx, [s_seg_none]
        call    v_puts
        jmp     .dle
.dl:    cmp     r13, [rbx+SEG_NDEP]
        jae     .dle
        test    r13, r13
        jz      .dnc
        lea     rcx, [s_seg_comma]
        call    v_puts
.dnc:
        mov     rdi, [rbx+SEG_DEPS+r13*8]   ; 名字指针
        mov     r15, [g_hl_segtmpl+r13*8]   ; 长度
        ; 按名查段号
        xor     r14, r14
.fl:    cmp     r14, [g_hl_nseg]
        jae     .fmiss
        imul    rbp, r14, SEG_SZ
        lea     rbp, [g_hl_segtab+rbp]
        cmp     [rbp+SEG_NLEN], r15
        jne     .fnx
        xor     rax, rax
.fc:    cmp     rax, r15
        jae     .fhit
        mov     rcx, [rbp+SEG_NAME]
        movzx   edx, byte [rcx+rax]
        movzx   ecx, byte [rdi+rax]
        cmp     edx, ecx
        jne     .fnx
        inc     rax
        jmp     .fc
.fnx:   inc     r14
        jmp     .fl
.fhit:  ; 依赖找到：打印名字
        mov     rcx, rdi
        mov     rdx, r15
        call    v_write
        jmp     .dn
.fmiss: ; 依赖找不到：说明拼错了，或者依赖的段名不存在
        mov     rcx, rdi
        mov     rdx, r15
        call    v_write
        lea     rcx, [s_seg_umark]
        call    v_puts
.dn:    inc     r13
        jmp     .dl
.dle:   lea     rcx, [s_nl]
        call    v_puts
        inc     r12
        jmp     .sl
.sld:
.out:   add     rsp, 0x28
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rdi
        pop     rsi
        pop     rbp
        pop     rbx
        ret

s_seg_head  db 13,10,'  ---- segments ----',13,10,0
s_seg_ind   db '  #',0
s_seg_name  db '  <',0
s_seg_span  db '>  cells ',0
s_seg_dash  db '..',0
s_seg_cells db '  (',0
s_seg_req   db ')  requires ',0
s_seg_none  db 'none',0
s_seg_comma db ', ',0
s_seg_umark db '?',0

hl_program:
        push    rbx
        sub     rsp, 0x20
.l:     call    hl_ws
        cmp     qword [g_hl_err], 0
        jne     .out
        cmp     byte [rsi], 0
        je      .out
        cmp     byte [rsi], '}'
        je      .stray
        ; æ®µåªçè¡é¦ç¬¬ä¸ä¸ªéç©ºç½å­ç¬¦ï¼è¡¨è¾¾å¼éç < æ°¸è¿å¨è¯­å¥åé¨ï¼
        ; ä¸ä¼è¢« hl_program çå°ï¼æä»¥ä¸ä¼æè½¦ã
        cmp     byte [rsi], '<'
        jne     .stmt
        cmp     byte [rsi+1], '/'
        je      .segclose
        call    hl_segopen
        jmp     .l
.segclose: call hl_segclose
        jmp     .l
.stmt:  call    hl_stmt
        jmp     .l
.stray: mov     eax, E_RBRACE
        call    hl_err
.out:   add     rsp, 0x20
        pop     rbx
        ret

hl_stmt:
        push    rbx
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x20
        mov     rax, [g_hl_line]
        mov     [g_hl_errline], rax

        ; ---- @name: 具名标签，绑定到此刻的格号 ----
        ; cell(@name) 编译期拿到的就是这个格号，可前向引用。
        ; 有了它，「块头在哪」不用靠 cell() 猜（cell() 是语句结束之后那一格）。
        cmp     byte [rsi], '@'
        jne     .notlbl
        inc     rsi
        call    hl_ident
        test    rdx, rdx
        jz      .badexpr
        mov     [g_hl_tname], rax
        mov     [g_hl_tlen], rdx
        mov     rcx, rax
        call    hl_namelabel
        mov     r14, rax
        call    hl_ws
        cmp     byte [rsi], ':'
        jne     .badlblcol
        inc     rsi
        cmp     r14, [g_hl_nlabel]
        jae     .badlblcol
        ; 已绑定不算错，只要绑的还是同一个格号：
        ; `if c then @a else @b` 会在比较格处把 @b 绑到回落格，
        ; 下一行再写 @b: 是同一个位置，属于正常写法。
        mov     rdx, [g_hl_n]
        cmp     qword [g_hl_ltgt+r14*8], -1
        je      .bindlbl
        cmp     [g_hl_ltgt+r14*8], rdx
        jne     .badlbldup
        jmp     .out
.bindlbl:
        mov     rcx, r14
        call    hl_bind
        jmp     .out
.notlbl:

        call    hl_ident
        test    rdx, rdx
        jz      .badexpr
        mov     r12, rax
        mov     r13, rdx

        mov     rcx, r12
        mov     rdx, r13
        lea     r8, [kw_par]
        call    hl_kw
        test    rax, rax
        jnz     .par
        mov     rcx, r12
        mov     rdx, r13
        lea     r8, [kw_var]
        call    hl_kw
        test    rax, rax
        jnz     .var
        mov     rcx, r12
        mov     rdx, r13
        lea     r8, [kw_for]
        call    hl_kw
        test    rax, rax
        jnz     .for
        mov     rcx, r12
        mov     rdx, r13
        lea     r8, [kw_if]
        call    hl_kw
        test    rax, rax
        jnz     .if
        mov     rcx, r12
        mov     rdx, r13
        lea     r8, [kw_print]
        call    hl_kw
        test    rax, rax
        jnz     .print
        mov     rcx, r12
        mov     rdx, r13
        lea     r8, [kw_patch]
        call    hl_kw
        test    rax, rax
        jnz     .patch
        mov     rcx, r12
        mov     rdx, r13
        lea     r8, [kw_jump]
        call    hl_kw
        test    rax, rax
        jnz     .jump
        mov     rcx, r12
        mov     rdx, r13
        lea     r8, [kw_goto]
        call    hl_kw
        test    rax, rax
        jnz     .goto
        mov     rcx, r12
        mov     rdx, r13
        lea     r8, [kw_else]
        call    hl_kw
        test    rax, rax
        jnz     .else
        mov     rcx, r12
        mov     rdx, r13
        lea     r8, [kw_while]
        call    hl_kw
        test    rax, rax
        jnz     .for
        mov     rcx, r12
        mov     rdx, r13
        lea     r8, [kw_break]
        call    hl_kw
        test    rax, rax
        jnz     .brk
        mov     rcx, r12
        mov     rdx, r13
        lea     r8, [kw_cont]
        call    hl_kw
        test    rax, rax
        jnz     .cont
        ; sys(...) 单独成句：结果丢弃。解释器类程序（把缓冲写 stdout）
        ; 不需要每次都 `n = sys(...)` 白占一个槽。
        lea     r8, [kw_sys]
        call    hl_kw
        test    rax, rax
        jnz     .systs
        jmp     .asg

;--------------------------- var ---------------------------
.systs: call    hl_ws
        cmp     byte [rsi], '('
        jne     .badexpr
        ; 借 hl_sysatom 分配一个临时槽当目标，用完立刻还
        call    hl_talloc
        mov     rdi, rax
        mov     [g_hl_sq], rax
        call    hl_sysatom
        cmp     qword [g_hl_err], 0
        jne     .out
        call    hl_tfree
        jmp     .out

.var:   call    hl_ws
        call    hl_ident
        test    rdx, rdx
        jz      .badexpr
        mov     [g_hl_tname], rax
        mov     [g_hl_tlen], rdx
        mov     [g_hl_vname], rax       ; 初值解析会重写 g_hl_tname，单独存
        mov     [g_hl_vlen], rdx
        mov     rcx, rax
        call    hl_symfind
        test    rax, rax
        jnz     .dup
        call    hl_ws
        cmp     byte [rsi], '='
        jne     .badeq
        inc     rsi
        call    hl_ws
        cmp     byte [rsi], '['
        je      .varr
        ; ---- 64 位定长零数组： var a = w[n] ----
        ; [n] 是「一个元素 n」的字面量，不是 n 个零。文档一直把
        ; [n] 写成 n 元素零数组，实现里从来没有这个形式——补上 w[n]。
        ; scratch 由 VirtualAlloc 提交，天然全 0，不用显式清零。
        cmp     byte [rsi], 'w'
        jne     .tryu8w
        cmp     byte [rsi+1], '['
        jne     .tryu8w
        add     rsi, 2
        mov     r13d, KIND_ARRAY
        xor     r15d, r15d              ; 64 位字：元素数就是 word 数
        jmp     .allocw
.tryu8w:
        ; ---- 字节数组 / 位图： var a = u8[n] 或 var a = bit[n] ----
        ; 不引入 [u8; N] 这种新语法，避免和老数组字面量冲突。
        ; 元素区不需要显式清零：scratch 由 VirtualAlloc 提交，天然全 0。
        cmp     byte [rsi], 'u'
        jne     .trybit
        cmp     byte [rsi+1], '8'
        jne     .trybit
        cmp     byte [rsi+2], '['
        jne     .trybit
        add     rsi, 3
        mov     r13d, KIND_U8
        mov     r15d, 7                 ; 元素 -> word 的进位常量
        jmp     .allocsmall
.trybit:
        cmp     byte [rsi], 'b'
        jne     .notu8
        cmp     byte [rsi+1], 'i'
        jne     .notu8
        cmp     byte [rsi+2], 't'
        jne     .notu8
        cmp     byte [rsi+3], '['
        jne     .notu8
        add     rsi, 4
        mov     r13d, KIND_BIT
        mov     r15d, 63                ; 每 word 装 64 位
.allocw:
        call    hl_ws
        call    hl_num
        mov     r14, rax                ; 元素个数
        test    r14, r14
        jz      .badexpr
        call    hl_ws
        cmp     byte [rsi], ']'
        jne     .badbrack
        inc     rsi
        mov     r15, r14                ; 64 位：1 元素 = 1 word
        jmp     .allocdone
.allocsmall:
        call    hl_ws
        call    hl_num
        mov     r14, rax                ; 元素个数
        test    r14, r14
        jz      .badexpr
        call    hl_ws
        cmp     byte [rsi], ']'
        jne     .badbrack
        inc     rsi
        ; 按 word 记账：u8 是 ceil(n/8)，bit 是 ceil(n/64)，
        ; 两种数组与 64 位数组共用同一个游标，混用不会重叠
        mov     rax, r14
        add     rax, r15
        mov     cl, 3
        cmp     r13d, KIND_U8
        je      .sh8
        mov     cl, 6
.sh8:   shr     rax, cl
        mov     r15, rax
.allocdone:
        mov     rax, [g_hl_word]
        mov     rcx, rax
        add     rcx, r15
        cmp     rcx, SCRATCH_W-1
        jae     .badmem
        mov     [g_hl_word], rcx
        mov     rcx, [g_hl_vname]
        mov     rdx, [g_hl_vlen]
        mov     r8, r13
        mov     r9, rax                 ; 基址（word 号）
        mov     r10, r14                ; 逻辑长度（元素）
        call    hl_symdef
        test    rax, rax
        jz      .badsym
        jmp     .out
        test    rax, rax
        jz      .badsym
        jmp     .out
.notu8:

        ; ---- 标量：优先领一个常驻寄存器 ----
        call    hl_regalloc
        cmp     rax, -1
        je      .vsmem
        mov     r14, rax                ; 寄存器号
        mov     rdi, r14
        call    hl_expr                 ; 初值直接算进这个寄存器
        cmp     qword [g_hl_err], 0
        jne     .out
        mov     rcx, [g_hl_vname]
        mov     rdx, [g_hl_vlen]
        mov     r8d, KIND_REG
        mov     r9, r14
        mov     r10d, 1
        call    hl_symdef
        test    rax, rax
        jz      .badsym
        mov     rbx, rax
        call    hl_setft
        jmp     .out
.vsmem: ; 寄存器用完，退回内存
        call    hl_talloc
        mov     rbx, rax                ; 值寄存器
        mov     rdi, rbx
        call    hl_expr
        cmp     qword [g_hl_err], 0
        jne     .out
        mov     rax, [g_hl_word]
        cmp     rax, SCRATCH_W-1
        jae     .badmem
        inc     qword [g_hl_word]
        mov     r14, rax                ; 地址
        mov     rcx, OP_STA
        mov     r8, rbx
        mov     r9, r14
        call    hl_emit
        mov     rcx, [g_hl_vname]
        mov     rdx, [g_hl_vlen]
        mov     r8d, KIND_SCALAR
        mov     r9, r14
        mov     r10d, 1
        call    hl_symdef
        test    rax, rax
        jz      .badsym
        mov     rbx, rax
        call    hl_setft
        mov     rax, rbx
        call    hl_tfree
        jmp     .out

        ; ---- 数组字面量 [e, e, ...] ----
.varr:  inc     rsi
        call    hl_ws
        mov     rax, [g_hl_word]
        mov     [g_hl_base], rax
        xor     ebx, ebx                ; 元素个数
.v1:    call    hl_talloc
        mov     r12, rax
        mov     rdi, r12
        call    hl_expr
        cmp     qword [g_hl_err], 0
        jne     .out
        mov     rax, [g_hl_base]
        add     rax, rbx
        cmp     rax, SCRATCH_W-1
        jae     .badmem
        mov     r14, rax
        mov     rcx, OP_STA
        mov     r8, r12
        mov     r9, r14
        call    hl_emit
        call    hl_tfree
        inc     rbx
        cmp     rbx, SCRATCH_W
        jae     .badmem
        call    hl_ws
        cmp     byte [rsi], ','
        jne     .v2
        inc     rsi
        jmp     .v1
.v2:    cmp     byte [rsi], ']'
        jne     .badbrack
        inc     rsi
        mov     rax, [g_hl_base]
        add     rax, rbx
        mov     [g_hl_word], rax
        mov     rcx, [g_hl_vname]
        mov     rdx, [g_hl_vlen]
        mov     r8d, KIND_ARRAY
        mov     r9, [g_hl_base]
        mov     r10, rbx
        call    hl_symdef
        test    rax, rax
        jz      .badsym
        jmp     .out

;--------------------------- print -------------------------
; print e[, e]*   —— 每个表达式一格 out，逗号分隔可输出多个值
.print: call    hl_ws
.p1:    call    hl_talloc
        mov     r12, rax
        mov     rdi, r12
        call    hl_expr
        cmp     qword [g_hl_err], 0
        jne     .out
        mov     rcx, OP_OUT
        cmp     qword [g_hl_fexpr], 0
        je      .p2
        mov     rcx, OP_FOUT
.p2:    mov     r8, r12
        xor     r9d, r9d
        call    hl_emit
        call    hl_tfree
        call    hl_ws
        cmp     byte [rsi], ','
        jne     .out
        inc     rsi
        call    hl_ws
        jmp     .p1

;--------------------------- if ----------------------------
.if:    call    hl_ifline
        test    rax, rax
        jnz     .out
        call    hl_enter
        cmp     qword [g_hl_err], 0
        jne     .out
        mov     r14, [g_hl_lsp]
        call    hl_newlabel
        mov     [r14+LS_BT], rax
        mov     [g_hl_lbt], rax
        call    hl_newlabel
        mov     [r14+LS_BF], rax
        mov     [g_hl_lbf], rax
        call    hl_cond
        cmp     qword [g_hl_err], 0
        jne     .out
        call    hl_ws
        cmp     byte [rsi], '{'
        jne     .badbrace
        inc     rsi
        mov     rcx, [r14+LS_BT]
        mov     rdx, [g_hl_n]
        call    hl_bind
        call    hl_block
        mov     r14, [g_hl_lsp]

        ; ---- else ----
        ; 有 else 时，真分支末尾要一条 jmp 越过假分支，假分支的落点改到
        ; else 块之后。没有 else 时这一格不产生，判定全在编译期。
        ;
        ; `}` 之后可能跟着分号、空白、换行、注释——先把它们跳干净，再看
        ; 下一个 token 是不是 else。跳过之后若不是 else，游标就停在
        ; 下一条语句的起点上；不能退回 `}` 后面，否则那些空白会被
        ; 再跳一次，而语句边界就对不齐了。
        call    hl_ws
        cmp     byte [rsi], 'e'
        je      .ifel
        mov     rcx, [r14+LS_BF]
        mov     rdx, [g_hl_n]
        call    hl_bind
        call    hl_leave
        jmp     .out
.ifel:  mov     r15, rsi
        mov     rcx, rsi
        mov     edx, 4
        lea     r8, [kw_else]
        call    .kwat
        test    rax, rax
        jz      .ifnoel
        mov     rsi, r15
        add     rsi, 4
        ; 真分支末尾跳过假分支
        call    hl_newlabel
        mov     r15, rax                ; 跳过假分支的落点
        mov     rcx, OP_JMP
        xor     r8d, r8d
        xor     r9d, r9d
        call    hl_emit
        test    rax, rax
        jz      .out
        mov     rcx, rax
        add     rcx, C_NEXT
        xor     edx, edx
        mov     r8, r15
        call    hl_fixup
        ; 假分支从这里开始
        mov     rcx, [r14+LS_BF]
        mov     rdx, [g_hl_n]
        call    hl_bind
        call    hl_ws
        cmp     byte [rsi], '{'
        jne     .badbrace
        inc     rsi
        call    hl_block
        mov     r14, [g_hl_lsp]
        mov     rcx, r15
        mov     rdx, [g_hl_n]
        call    hl_bind
        call    hl_leave
        jmp     .out
.ifnoel:
        mov     rcx, [r14+LS_BF]
        mov     rdx, [g_hl_n]
        call    hl_bind
        call    hl_leave
        jmp     .out

;--------------------------- for / while ---------------------------
.for:   call    hl_enter
        cmp     qword [g_hl_err], 0
        jne     .out
        mov     r14, [g_hl_lsp]
        call    hl_newlabel
        mov     [r14+LS_TOP], rax
        mov     rcx, rax
        mov     rdx, [g_hl_n]
        call    hl_bind              ; 循环顶 = 条件求值的第一格
        call    hl_newlabel
        mov     [r14+LS_BT], rax
        mov     [g_hl_lbt], rax
        call    hl_newlabel
        mov     [r14+LS_BF], rax
        mov     [g_hl_lbf], rax
        ; continue 回到条件求值的第一格（LS_TOP）；break 落到循环之后。
        ; 这两处存的都是**标签号**（fixup 要的），不是格号。
        mov     rcx, [r14+LS_TOP]
        mov     [r14+LS_CNT], rcx
        mov     [g_hl_lcnt], rcx
        mov     rcx, [r14+LS_BF]
        mov     [r14+LS_BRK], rcx
        mov     [g_hl_lbrk], rcx
        call    hl_cond
        cmp     qword [g_hl_err], 0
        jne     .out
        call    hl_ws
        cmp     byte [rsi], '{'
        jne     .badbrace
        inc     rsi
        mov     rcx, [r14+LS_BT]
        mov     rdx, [g_hl_n]
        call    hl_bind
        call    hl_block
        mov     r14, [g_hl_lsp]
        mov     rcx, OP_JMP
        xor     r8d, r8d
        xor     r9d, r9d
        call    hl_emit
        test    rax, rax
        jz      .out
        mov     rcx, rax
        add     rcx, C_NEXT
        xor     edx, edx
        mov     r8, [r14+LS_TOP]
        call    hl_fixup
        mov     rcx, [r14+LS_BF]
        mov     rdx, [g_hl_n]
        call    hl_bind
        call    hl_leave
        jmp     .out




;--------------------------- par for -------------------------------
;  par for i < n { ... } [step k]
;
;  编成：
;     cell p   : LDI    i, 0
;     cell p+1 : PARFOR i, n -> body, exit
;     cell p+2 : (exit = 循环之后)
;     body..   : ...体...
;     cell e   : PAREND  i, step ; NEXT = body ; TTRUE = exit
;
;  主线程走到 PARFOR 就把整个循环交给线程池，然后直接落在 exit。
;  每个 worker 从 body 跑，靠 PAREND 的轮计数收工，收工后接着领下一块。
;
;  「轮」的定义是「体 + PAREND」这一整段，所以 worker 永远停在轮边界，
;  不会停在体中间——这比按格数切预算精确，因为体里若有 if，
;  每轮格数并不固定。
;-------------------------------------------------------------------
.par:   call    hl_ws
        call    hl_ident
        test    rdx, rdx
        jz      .badexpr
        mov     r13, rdx
        mov     r12, rax
        lea     r8, [kw_for]
        mov     rcx, r12
        mov     rdx, r13
        call    hl_kw
        test    rax, rax
        jz      .parwant

        ; ---- 循环变量 ----
        call    hl_ws
        call    hl_ident
        test    rdx, rdx
        jz      .badexpr
        mov     [g_hl_tname], rax
        mov     [g_hl_tlen], rdx
        mov     rcx, rax
        call    hl_symfind
        test    rax, rax
        jz      .parundef
        mov     rbx, rax
        cmp     qword [rbx+HL_KIND], KIND_REG
        je      .parvok
        cmp     qword [rbx+HL_KIND], KIND_SCALAR
        jne     .parbadvar
.parvok: mov     r13, [rbx+HL_ADDR]      ; 循环变量槽号

        call    hl_ws
        cmp     byte [rsi], '<'
        jne     .parbadcond
        inc     rsi

        ; ---- 上界 → 一个临时槽 ----
        call    hl_talloc
        mov     r15, rax
        mov     rdi, r15
        call    hl_expr
        cmp     qword [g_hl_err], 0
        jne     .out

        call    hl_enter
        cmp     qword [g_hl_err], 0
        jne     .out
        mov     r14, [g_hl_lsp]

        ; ---- LDI i, 0 ----
        mov     rcx, OP_LDI
        mov     r8, r13
        xor     r9d, r9d
        call    hl_emit
        test    rax, rax
        jz      .out

        ; ---- 两个标签 ----
        call    hl_newlabel
        mov     [r14+LS_BT], rax         ; 体入口
        call    hl_newlabel
        mov     [r14+LS_BF], rax         ; 循环之后
        mov     [r14+LS_BRK], rax        ; break 也落这里

        ; ---- PARFOR 格 ----
        mov     rcx, OP_PARFOR
        mov     r8, r13
        mov     r9, r15
        call    hl_emit
        test    rax, rax
        jz      .out
        mov     r12, rax                 ; PARFOR 格指针，AUX 待填
        mov     rcx, r12
        add     rcx, C_TTRUE
        xor     edx, edx
        mov     r8, [r14+LS_BT]
        call    hl_fixup
        mov     rcx, r12
        add     rcx, C_TFALSE
        xor     edx, edx
        mov     r8, [r14+LS_BF]
        call    hl_fixup

        ; ---- 可选 step k ----
        call    hl_ws
        mov     qword [g_hl_pf_k], 1
        cmp     byte [rsi], 's'
        jne     .parnok
        cmp     byte [rsi+1], 't'
        jne     .parnok
        cmp     byte [rsi+2], 'e'
        jne     .parnok
        cmp     byte [rsi+3], 'p'
        jne     .parnok
        add     rsi, 4
        call    hl_ws
        call    hl_num
        test    rax, rax
        jz      .parbadcond
        mov     [g_hl_pf_k], rax
.parnok: mov     rax, [g_hl_pf_k]
        mov     [r12+C_AUX], rax

        ; ---- 体 ----
        mov     rcx, [r14+LS_BT]
        mov     rdx, [g_hl_n]
        call    hl_bind
        mov     rcx, [r14+LS_BRK]
        mov     [g_hl_lbrk], rcx
        mov     qword [g_hl_lcnt], -1    ; continue 不适用于 par for

        call    hl_ws
        cmp     byte [rsi], '{'
        jne     .parbrace
        inc     rsi
        mov     rax, [g_hl_n]
        mov     [r14+LS_TOP], rax        ; 体起始格号
        call    hl_block
        cmp     qword [g_hl_err], 0
        jne     .out
        mov     r14, [g_hl_lsp]

        ; ---- PAREND ----
        mov     rcx, OP_PAREND
        mov     r8, r13
        mov     r9, [g_hl_pf_k]
        call    hl_emit
        test    rax, rax
        jz      .out
        mov     r12, rax
        ; NEXT = 体首。LS_BT 在体开始时已经绑定到体首格，
        ; 这里只挂 fixup，不要再 bind 一次——rebind 会把它改成当前格号。
        mov     rcx, r12
        add     rcx, C_NEXT
        xor     edx, edx
        mov     r8, [r14+LS_BT]
        call    hl_fixup
        mov     rcx, r12
        add     rcx, C_TTRUE
        xor     edx, edx
        mov     r8, [r14+LS_BF]
        call    hl_fixup
        ; 记下 PAREND 的格号：JIT 要编 [体起始, PAREND] 这一段
        mov     rax, [g_hl_n]
        dec     rax
        mov     [g_hl_parend], rax
        ; 出口 = PAREND 的下一格
        mov     rcx, [r14+LS_BF]
        mov     rdx, [g_hl_n]
        call    hl_bind

        call    hl_tfree                   ; 归还上界临时槽
        call    hl_leave
        jmp     .out

.parwant: mov    eax, E_EXPR
        call    hl_err
        jmp     .out
.parbrace: mov  eax, E_LBRACE
        call    hl_err
        jmp     .out
.parundef: mov   eax, E_UNDEF
        call    hl_err
        jmp     .out
.parbadvar: mov  eax, E_PFVAR
        call    hl_err
        jmp     .out
.parbadcond: mov eax, E_COND
        call    hl_err
        jmp     .out

; else 只在 if 的块尾被消费。走到语句分派说明它前面没有 if。
.else:  mov     eax, E_COND
        call    hl_err
        jmp     .out

; rcx=ptr rdx=len r8=cstr -> rax=1/0；只看 rcx，不依赖 rsi
.kwat:  xor     r9, r9
.kc:    cmp     r9, rdx
        jae     .ke
        movzx   eax, byte [r8+r9]
        test    al, al
        jz      .kno
        movzx   r10d, byte [rcx+r9]
        cmp     r10d, eax
        jne     .kno
        inc     r9
        jmp     .kc
.ke:    cmp     byte [r8+r9], 0
        jne     .kno
        mov     eax, 1
        ret
.kno:   xor     eax, eax
        ret

;--------------------------- break / continue ---------------------------
; 都编成一条 jmp，复用循环已有的标签：零新增格。
.brk:   cmp     qword [g_hl_lbrk], 0
        je      .notloop
        mov     rcx, OP_JMP
        xor     r8d, r8d
        xor     r9d, r9d
        call    hl_emit
        test    rax, rax
        jz      .out
        mov     rcx, rax
        add     rcx, C_NEXT
        xor     edx, edx
        mov     r8, [g_hl_lbrk]
        call    hl_fixup
        jmp     .out
.cont:  cmp     qword [g_hl_lcnt], -1
        je      .notloop
        mov     rcx, OP_JMP
        xor     r8d, r8d
        xor     r9d, r9d
        call    hl_emit
        test    rax, rax
        jz      .out
        mov     rcx, rax
        add     rcx, C_NEXT
        xor     edx, edx
        mov     r8, [g_hl_lcnt]
        call    hl_fixup
        jmp     .out
.notloop: mov    eax, E_COND
        call    hl_err
        jmp     .out

;--------------------------- patch / jump ---------------------------
; patch <格号表达式>, <字段>, <值表达式>
; 字段号就是格内的 qword 下标：0=op 1=A 2=B 3=next 4=ver 5=true 6=false 7=aux
.patch: call    hl_ws
        call    hl_talloc
        mov     rbx, rax                ; 槽：格号
        mov     rdi, rbx
        call    hl_expr
        cmp     qword [g_hl_err], 0
        jne     .out
        call    hl_ws
        cmp     byte [rsi], ','
        jne     .badeq
        inc     rsi
        call    hl_ws
        call    hl_talloc
        mov     r14, rax                ; 槽：字段号
        mov     rdi, r14
        call    hl_expr
        cmp     qword [g_hl_err], 0
        jne     .out
        call    hl_ws
        cmp     byte [rsi], ','
        jne     .badeq
        inc     rsi
        call    hl_ws
        call    hl_talloc
        mov     r15, rax                ; 槽：新值
        mov     rdi, r15
        call    hl_expr
        cmp     qword [g_hl_err], 0
        jne     .out
        mov     rcx, OP_PATCH
        mov     r8, rbx
        mov     r9, r14
        call    hl_emit
        test    rax, rax
        jz      .out
        mov     [rax+C_TTRUE], r15
        call    hl_tfree
        call    hl_tfree
        call    hl_tfree
        jmp     .out

; jump <格号表达式>：跳到表上的位置，不是内存地址
.jump:  call    hl_ws
        call    hl_talloc
        mov     rbx, rax
        mov     rdi, rbx
        call    hl_expr
        cmp     qword [g_hl_err], 0
        jne     .out
        mov     rcx, OP_JMPI
        mov     r8, rbx
        xor     r9d, r9d
        call    hl_emit
        call    hl_tfree
        jmp     .out

;--------------------------- goto @label ---------------------------
; 一条 jmp，零额外格。目标标签可前向引用（fixup 在最后统一解析）。
.goto:  call    hl_ws
        cmp     byte [rsi], '@'
        jne     .badgoto
        inc     rsi
        call    hl_ident
        test    rdx, rdx
        jz      .badgoto
        mov     rcx, rax
        call    hl_namelabel
        mov     r14, rax
        mov     rcx, OP_JMP
        xor     r8d, r8d
        xor     r9d, r9d
        call    hl_emit
        test    rax, rax
        jz      .out
        mov     rcx, rax
        add     rcx, C_NEXT
        xor     edx, edx
        mov     r8, r14
        call    hl_fixup
        jmp     .out
.badgoto: mov   eax, E_GOTO
        jmp     .err

;--------------------------- 赋值 --------------------------
.asg:   movzx   eax, byte [r12]
        cmp     al, '0'
        jb      .asg1
        cmp     al, '9'
        ja      .asg1
        mov     eax, E_JUMP           ; 语句不能以数字开头
        call    hl_err
        jmp     .out
.asg1:  mov     rcx, r12
        mov     rdx, r13
        call    hl_symfind
        test    rax, rax
        jz      .maybeemit
        mov     rbx, rax
        call    hl_ws
        ; ---- 复合赋值 x += e / -= / *= / /= / %= ----
        movzx   eax, byte [rsi]
        mov     r15d, eax
        cmp     al, '+'
        je      .ckcop
        cmp     al, '-'
        je      .ckcop
        cmp     al, '*'
        je      .ckcop
        cmp     al, '/'
        je      .ckcop
        cmp     al, '%'
        jne     .notcop
.ckcop: cmp     byte [rsi+1], '='
        jne     .notcop
        mov     [g_hl_copch], r15
        add     rsi, 2
        cmp     qword [rbx+HL_KIND], KIND_REG
        je      .copreg
        cmp     qword [rbx+HL_KIND], KIND_SCALAR
        jne     .notsca
        ; 内存标量：读出来 -> 复合算 -> 写回去
        call    hl_talloc
        mov     r15, rax
        mov     rcx, OP_LDA
        mov     r8, r15
        mov     r9, [rbx+HL_ADDR]
        call    hl_emit
        mov     rdi, r15
        call    hl_copnd
        cmp     qword [g_hl_err], 0
        jne     .out
        mov     rcx, OP_STA
        mov     r8, r15
        mov     r9, [rbx+HL_ADDR]
        call    hl_emit
        call    hl_tfree
        jmp     .out
.copreg:
        mov     rdi, [rbx+HL_ADDR]
        call    hl_copnd
        jmp     .out
.notcop:
        cmp     qword [rbx+HL_KIND], KIND_REG
        je      .asgreg
        cmp     byte [rsi], '['
        je      .asgx
        cmp     qword [rbx+HL_KIND], KIND_SCALAR
        jne     .notsca
        cmp     byte [rsi], '='
        jne     .badeq
        inc     rsi
        call    hl_ws
        call    hl_talloc
        mov     r12, rax
        mov     rdi, r12
        call    hl_expr
        cmp     qword [g_hl_err], 0
        jne     .out
        mov     rcx, OP_STA
        mov     r8, r12
        mov     r9, [rbx+HL_ADDR]
        call    hl_emit
        call    hl_tfree
        cmp     qword [g_hl_fexpr], 0
        je      .out
        mov     qword [rbx+HL_FT], 1
        jmp     .out
.asgreg: ; 常驻寄存器：直接算进去，零格子（表达式本身就是最终值）
        cmp     byte [rsi], '['
        je      .notsca
        cmp     byte [rsi], '='
        jne     .badeq
        inc     rsi
        call    hl_ws
        mov     rdi, [rbx+HL_ADDR]
        call    hl_expr
        ; keep the slot's float tag in step with what was just stored:
        ; `var a = 0` followed by `a = 1.5` must make later `b / a`
        ; a float divide, not an integer one.
        cmp     qword [g_hl_fexpr], 0
        je      .out
        mov     qword [rbx+HL_FT], 1
        jmp     .out
.asgx:  cmp     qword [rbx+HL_KIND], KIND_ARRAY
        je      .asg64
        cmp     qword [rbx+HL_KIND], KIND_U8
        je      .asgu8
        cmp     qword [rbx+HL_KIND], KIND_BIT
        je      .asgu8
        jmp     .notarr
.asg64: inc     rsi
        call    hl_ws
        ; 下标是常驻寄存器？ 用 stax 一格写回
        mov     r14, rsi
        call    hl_atom_reg
        cmp     rax, 16
        jae     .asgxs
        mov     r15, rax
        call    hl_ws
        cmp     byte [rsi], ']'
        jne     .asgxr
        inc     rsi
        call    hl_ws
        ; ---- 数组元素复合赋值： a[i] += v 等 ----
        ; 先读出来（ldax），在寄存器里原地算，再写回去（stax）。
        ; 三格，比 `t = a[i]; t = t + v; a[i] = t` 少一次中间变量。
        movzx   eax, byte [rsi]
        cmp     al, '+'
        je      .xck
        cmp     al, '-'
        je      .xck
        cmp     al, '*'
        je      .xck
        cmp     al, '/'
        je      .xck
        cmp     al, '%'
        jne     .xplain
.xck:   cmp     byte [rsi+1], '='
        jne     .xplain
        mov     [g_hl_copch], rax
        add     rsi, 2
        call    hl_ws
        call    hl_talloc
        mov     r12, rax                ; 同时充当读出的值和结果
        mov     rax, [rbx+HL_ADDR]
        shl     rax, 32
        or      rax, r15
        mov     rcx, OP_LDAX
        mov     r8, r12
        mov     r9, rax
        call    hl_emit
        mov     rdi, r12
        call    hl_copnd
        cmp     qword [g_hl_err], 0
        jne     .out
        mov     rax, [rbx+HL_ADDR]
        shl     rax, 32
        or      rax, r15
        mov     rcx, OP_STAX
        mov     r8, r12
        mov     r9, rax
        call    hl_emit
        call    hl_tfree
        jmp     .out
.xplain:
        cmp     byte [rsi], '='
        jne     .badeq
        inc     rsi
        call    hl_ws
        call    hl_talloc
        mov     r12, rax
        mov     rdi, r12
        call    hl_expr
        cmp     qword [g_hl_err], 0
        jne     .out
        mov     rax, [rbx+HL_ADDR]
        shl     rax, 32
        or      rax, r15
        mov     rcx, OP_STAX
        mov     r8, r12
        mov     r9, rax
        call    hl_emit
        call    hl_tfree
        jmp     .out
.asgxr: mov     rsi, r14
.asgxs: mov     rsi, r14
        call    hl_talloc
        mov     r12, rax                 ; T1 = 地址
        mov     rdi, r12
        call    hl_expr                  ; 下标 -> T1
        cmp     qword [g_hl_err], 0
        jne     .out
        call    hl_ws
        cmp     byte [rsi], ']'
        jne     .badbrack
        inc     rsi
        call    hl_talloc
        mov     r13, rax
        mov     rcx, OP_LDI
        mov     r8, r13
        mov     r9, [rbx+HL_ADDR]
        call    hl_emit
        mov     rcx, OP_ADD
        mov     r8, r12
        mov     r9, r13
        call    hl_emit
        ; r13 (the array base temp) is dead from here on, but r12 (the
        ; address) must stay live until the store. Freeing with hl_tfree
        ; rewinds the pool to the *last* temp, which hands the next
        ; hl_talloc r12's number and overwrites the address -- so release
        ; by rewinding to the depth that still keeps r12.
        mov     rax, [g_hl_tmp]
        dec     rax
        mov     [g_hl_tmp], rax
        call    hl_ws
        cmp     byte [rsi], '='
        jne     .badeq
        inc     rsi
        call    hl_ws
        call    hl_talloc
        mov     r13, rax
        mov     rdi, r13
        call    hl_expr
        cmp     qword [g_hl_err], 0
        jne     .out
        mov     rcx, OP_STW
        mov     r8, r12
        mov     r9, r13
        call    hl_emit
        call    hl_tfree
        call    hl_tfree
        jmp     .out

;--------------- u8 数组元素写 ----------------
; 形式与 64 位数组完全同构，只是 opcode 换成 stb / stbi。
; 下标是常驻寄存器时一格 stb 完成；常量下标走 stbi。
.asgu8: mov     r10d, OP_LDB           ; 读版的 opcode：复合赋值先读再写
        mov     r11d, OP_LDBI
        mov     r15d, OP_STB           ; 寄存器下标写
        mov     r13d, OP_STBI          ; 常量下标写
        cmp     qword [rbx+HL_KIND], KIND_U8
        je      .asgu8k
        mov     r15d, OP_BTS
        mov     r13d, OP_BTSI
.asgu8k: mov    [g_hl_sto], r15
        mov     [g_hl_sto2], r13
        mov     [g_hl_sop], r10
        mov     [g_hl_sop2], r11
        inc     rsi
        call    hl_ws
        mov     r14, rsi
        call    hl_atom_reg
        cmp     rax, 16
        jae     .asgu8c
        mov     r15, rax
        mov     [g_hl_stx], rax        
        call    hl_ws
        cmp     byte [rsi], ']'
        jne     .asgu8r
        ; 下标在寄存器：检查是不是复合赋值
        inc     rsi
        call    hl_ws
        movzx   eax, byte [rsi]
        cmp     al, '+'
        je      .u8cop
        cmp     al, '-'
        je      .u8cop
        cmp     al, '*'
        je      .u8cop
        cmp     al, '/'
        je      .u8cop
        cmp     al, '%'
        jne     .u8plain
.u8cop: cmp     byte [rsi+1], '='
        jne     .u8plain
        mov     [g_hl_copch], rax
        add     rsi, 2
        call    hl_ws
        call    hl_talloc
        mov     r12, rax
        mov     rax, [rbx+HL_ADDR]
        shl     rax, 32
        or      rax, [g_hl_stx]
        mov     rcx, [g_hl_sop]        ; 读版
        mov     r8, r12
        mov     r9, rax
        call    hl_emit
        mov     rdi, r12
        call    hl_copnd
        cmp     qword [g_hl_err], 0
        jne     .out
        mov     rax, [rbx+HL_ADDR]
        shl     rax, 32
        or      rax, [g_hl_stx]
        mov     rcx, [g_hl_sto]
        mov     r8, r12
        mov     r9, rax
        call    hl_emit
        call    hl_tfree
        jmp     .out
.u8plain:
        cmp     byte [rsi], '='
        jne     .badeq
        inc     rsi
        call    hl_ws
        call    hl_talloc
        mov     r12, rax
        mov     rdi, r12
        call    hl_expr
        cmp     qword [g_hl_err], 0
        jne     .out
        mov     rax, [rbx+HL_ADDR]
        shl     rax, 32
        or      rax, [g_hl_stx]
        mov     rcx, [g_hl_sto]
        mov     r8, r12
        mov     r9, rax
        call    hl_emit
        call    hl_tfree
        jmp     .out
.asgu8r: mov    rsi, r14
.asgu8c:
        ; 复杂下标表达式：先算下标，再 stb(base<<32|idx)
        mov     rsi, r14
        call    hl_talloc
        mov     r15, rax
        mov     rdi, r15
        call    hl_expr
        cmp     qword [g_hl_err], 0
        jne     .out
        mov     [g_hl_stx], r15           
        call    hl_ws
        cmp     byte [rsi], ']'
        jne     .badbrack
        inc     rsi
        call    hl_ws
        cmp     byte [rsi], '='
        jne     .badeq
        inc     rsi
        call    hl_ws
        call    hl_talloc
        mov     r12, rax
        mov     rdi, r12
        call    hl_expr
        cmp     qword [g_hl_err], 0
        jne     .out
        mov     rax, [rbx+HL_ADDR]
        shl     rax, 32
        or      rax, [g_hl_stx]
        mov     rcx, [g_hl_sto]
        mov     r8, r12
        mov     r9, rax
        call    hl_emit
        call    hl_tfree
        call    hl_tfree
        jmp     .out

.maybeemit:
        ; 语句位置直接写 emit(...)：造一格，丢掉格号
        mov     rcx, r12
        mov     rdx, r13
        lea     r8, [kw_emit]
        call    hl_kw
        test    rax, rax
        jz      .maybev
        call    hl_ws
        call    hl_talloc
        mov     r12, rax
        mov     rdi, rax
        call    hl_genatom
        cmp     qword [g_hl_err], 0
        jne     .out
        call    hl_tfree
        jmp     .out

.maybev:
        ; 语句位置裸调向量内核： matmul(c, a, b, N)
        ; 归约类内核返回值没人要，写成语句才是自然形态；
        ; 逼用户先接一个占位变量，等于强迫他给每次调用多写一格。
        mov     rcx, r12
        mov     rdx, r13
        mov     [g_hl_tname], rcx
        mov     [g_hl_tlen], rdx
        call    hl_ws
        cmp     byte [rsi], '('
        jne     .undefined
        call    hl_talloc
        mov     rdi, rax
        push    rax
        call    hl_try_batch
        pop     rcx
        cmp     rax, 1
        je      .vdone
        call    hl_tfree
        jmp     .undefined
.vdone: call    hl_tfree
        jmp     .out

.undefined:
.undef: mov     eax, E_UNDEF
        jmp     .err
.dup:   mov     eax, E_DUP
        jmp     .err
.badeq: mov     eax, E_EQ
        jmp     .err
.badmem: mov    eax, E_MEM
        jmp     .err
.badbrace: mov  eax, E_LBRACE
        jmp     .err
.badbrack: mov  eax, E_RBRACK
        jmp     .err
.badsym: mov    eax, E_SYMS
        jmp     .err
.notsca: mov    eax, E_NOTSCA
        jmp     .err
.notarr: mov    eax, E_NOTARR
        jmp     .err
.badexpr: mov   eax, E_EXPR
        jmp     .err
.badlbldup: mov eax, E_LBLDUP
        jmp     .err
.badlblcol: mov eax, E_LBLCOL
        jmp     .err
.err:   call    hl_err
.out:
        ; 语句结束：cell() 的占位格这时才知道自己是「下一格」
        call    hl_resolve_cell
        add     rsp, 0x20
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        ret

;=====================================================================
;  单行 if： if <cond> then @a else @b
;
;  这种形式在格子模型里最省：条件本身**就是**那一条比较格，它的
;  C_TTRUE / C_TFALSE 直接填 @a / @b 的格号，不产生任何中间跳格。
;  块形式的 if 需要一条额外 jmp（真分支末尾跳过假分支），行形式不需要。
;
;  做法：先向前扫出 then 之后的两个标签（可前向引用），再回退到条件
;  起点交给 hl_cond 正常解析。标签在 hl_cond 之前就已经存在，所以
;  fixup 记下的是正确的标签号。
;=====================================================================
hl_skipwsx:
        movzx   eax, byte [rsi]
        cmp     al, ' '
        je      .s
        cmp     al, 9
        je      .s
        cmp     al, 13
        je      .s
        cmp     al, 10
        je      .s
        ret
.s:     inc     rsi
        jmp     hl_skipwsx

; 找独立的 then（括号深度 0）-> rax=1 且 rsi 越过 then；否则 rax=0
hl_scan_then:
        push    rbx
        mov     rbx, rsi
        xor     edx, edx
.l:     movzx   eax, byte [rbx]
        test    al, al
        jz      .no
        cmp     al, '('
        jne     .n1
        inc     edx
        inc     rbx
        jmp     .l
.n1:    cmp     al, ')'
        jne     .n2
        dec     edx
        inc     rbx
        jmp     .l
.n2:    test    edx, edx
        jnz     .n3
        cmp     al, 't'
        jne     .n3
        cmp     byte [rbx+1], 'h'
        jne     .n3
        cmp     byte [rbx+2], 'e'
        jne     .n3
        cmp     byte [rbx+3], 'n'
        jne     .n3
        movzx   eax, byte [rbx+4]
        cmp     al, '_'
        je      .n3
        cmp     al, 'a'
        jb      .b1
        cmp     al, 'z'
        jbe     .n3
.b1:    cmp     al, 'A'
        jb      .b2
        cmp     al, 'Z'
        jbe     .n3
.b2:    cmp     al, '0'
        jb      .hit
        cmp     al, '9'
        jbe     .n3
.hit:   lea     rsi, [rbx+4]
        mov     eax, 1
        jmp     .o
.n3:    inc     rbx
        jmp     .l
.no:    xor     eax, eax
.o:     pop     rbx
        ret

; -> rax = 1 已处理行式 if；0 不是这种形式（rsi 复原）
hl_ifline:
        push    rbx
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x20
        mov     r15, rsi
        call    hl_scan_then
        test    rax, rax
        jz      .notline
        call    hl_skipwsx
        cmp     byte [rsi], '@'
        jne     .thenbad
        inc     rsi
        call    hl_ident
        test    rdx, rdx
        jz      .thenbad
        mov     rcx, rax
        call    hl_namelabel
        mov     r12, rax
        call    hl_skipwsx
        mov     r14, rsi
        cmp     byte [rsi], 'e'
        jne     .mkfalse
        cmp     byte [rsi+1], 'l'
        jne     .mkfalse
        cmp     byte [rsi+2], 's'
        jne     .mkfalse
        cmp     byte [rsi+3], 'e'
        jne     .mkfalse
        movzx   eax, byte [rsi+4]
        cmp     al, '_'
        je      .mkfalse
        cmp     al, 'a'
        jb      .e1
        cmp     al, 'z'
        jbe     .mkfalse
.e1:    cmp     al, 'A'
        jb      .e2
        cmp     al, 'Z'
        jbe     .mkfalse
.e2:    cmp     al, '0'
        jb      .haselse
        cmp     al, '9'
        jbe     .mkfalse
.haselse:
        add     rsi, 4
        call    hl_skipwsx
        cmp     byte [rsi], '@'
        jne     .thenbad
        inc     rsi
        call    hl_ident
        test    rdx, rdx
        jz      .thenbad
        mov     rcx, rax
        call    hl_namelabel
        mov     r13, rax
        mov     r14, rsi
        jmp     .emit
.mkfalse:
        call    hl_newlabel
        mov     r13, rax
.emit:
        mov     [rsp+0x08], r14
        mov     rsi, r15
        mov     [g_hl_lbt], r12
        mov     [g_hl_lbf], r13
        call    hl_cond
        cmp     qword [g_hl_err], 0
        jne     .out
        mov     rcx, r13
        mov     rdx, [g_hl_n]
        call    hl_bind
        mov     rsi, [rsp+0x08]
        mov     eax, 1
        jmp     .out
.thenbad:
        mov     eax, E_THEN
        call    hl_err
        xor     eax, eax
        jmp     .out
.notline:
        mov     rsi, r15
        xor     eax, eax
.out:   add     rsp, 0x20
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        ret

; 语句收尾：cell() 的占位 LDI 现在才知道自己的值
hl_resolve_cell:
        push    rax
        push    rcx
        push    rdx
        mov     rcx, [g_hl_pendcell]
        cmp     rcx, -1
        je      .rc_done
        mov     qword [g_hl_pendcell], -1
        mov     qword [g_hl_nnl], 0
        mov     rax, rcx
        shl     rax, 6
        add     rax, [g_state+G_CELLS]
        mov     rdx, [g_hl_n]
        mov     [rax+C_B], rdx
        mov     rdx, [g_hl_ncellref]
        cmp     rdx, HL_MAXCELLREF
        jae     .rc_done
        mov     [g_hl_cellref+rdx*8], rcx
        inc     qword [g_hl_ncellref]
.rc_done:
        pop     rdx
        pop     rcx
        pop     rax
        ret

;---------------------------------------------------------------------
;  具名标签：@loop: 定义一个位置，cell(@loop) 取值就是它的格号
;  名字表按「名字 + 长度」线性查，编译期用，运行时不留痕迹
;---------------------------------------------------------------------
; rcx=名字 rdx=长度 -> rax=标签号（没有就新开）
hl_namelabel:
        push    rbx
        push    r12
        push    r13
        push    r14
        push    r15
        mov     r12, rcx
        mov     r13, rdx
        xor     r14, r14
        mov     r15, [g_hl_nnl]
.nl:    cmp     r14, r15
        jae     .mk
        mov     rax, r14
        imul    rax, 24
        lea     rbx, [g_hl_nl]
        add     rbx, rax
        cmp     [rbx+8], r13
        jne     .nx
        xor     r8, r8
.nc:    cmp     r8, r13
        jae     .hit
        movzx   eax, byte [r12+r8]
        movzx   edx, byte [rbx+r8]
        cmp     eax, edx
        jne     .nx
        inc     r8
        jmp     .nc
.hit:   mov     rax, [rbx+16]
        jmp     .o
.nx:    inc     r14
        jmp     .nl
.mk:    cmp     r15, 256
        jae     .full
        mov     rax, r15
        imul    rax, 24
        lea     rbx, [g_hl_nl]
        add     rbx, rax
        mov     qword [rbx], 0
        mov     qword [rbx+8], 0
        xor     eax, eax
.cp:    cmp     rax, 15
        jae     .cpd
        cmp     rax, r13
        jae     .cpd
        movzx   edx, byte [r12+rax]
        mov     [rbx+rax], dl
        inc     rax
        jmp     .cp
.cpd:   mov     [rbx+8], r13
        call    hl_newlabel
        mov     [rbx+16], rax
        inc     qword [g_hl_nnl]
        jmp     .o
.full:  mov     eax, E_SYMS
        call    hl_err
        xor     eax, eax
.o:     pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        ret

;=====================================================================
;  块栈：进入/离开一层，保存外层的 lbt/lbf
;=======================================================================
hl_enter:
        mov     rax, [g_hl_depth]
        cmp     rax, HL_MAXDEPTH
        jb      .ok
        mov     eax, E_DEPTH
        call    hl_err
        ret
.ok:    imul    rax, LS_SZ
        lea     rdx, [g_hl_ls]
        add     rdx, rax
        mov     [g_hl_lsp], rdx
        mov     rcx, [g_hl_lbt]
        mov     [rdx+LS_OBT], rcx
        mov     rcx, [g_hl_lbf]
        mov     [rdx+LS_OBF], rcx
        ; 块作用域：记下进块时的符号表长度和寄存器分配数。
        ; 出块时回滚这两个游标，块内声明的名字和领到的 r0..r5
        ; 一起作废——这就是内存回收，编译期完成，运行时零成本。
        mov     rcx, [g_hl_nsyms]
        mov     [rdx+LS_NSYM], rcx
        mov     rcx, [g_hl_nreg]
        mov     [rdx+LS_NREG], rcx
        ; 注意：lbrk / lcnt 不压栈。它们表示「最近一层循环」，
        ; 进 if 块不该把它们清掉，否则 if 里的 break 会找不到循环。
        inc     qword [g_hl_depth]
        ret

hl_leave:
        cmp     qword [g_hl_depth], 0
        je      .o
        dec     qword [g_hl_depth]
        ; 本层记录 = 深度减一之后的那一条。注意这条记录恒存在，
        ; 即使回到深度 0（顶层的 if/for 块）也要走回滚。
        mov     rax, [g_hl_depth]
        imul    rax, LS_SZ
        lea     rdx, [g_hl_ls]
        add     rdx, rax
        ; ---- 块作用域回滚：块内声明的名字作废 ----
        ; 光把游标调回去不够：hl_symfind 扫 [0,nsyms)，但记录还在表里，
        ; 下一次 hl_symdef 覆盖写时同名判断会撞上残留。所以把被删掉的那
        ; 几条的 HL_LEN / HL_KIND 清零。
        mov     r8, [rdx+LS_NSYM]
        mov     r9, [g_hl_nsyms]
        cmp     r9, r8
        jbe     .rb
        lea     r10, [g_hl_syms]
.clr:   cmp     r8, r9
        jae     .rb
        mov     rax, r8
        imul    rax, HL_RECSZ
        add     rax, r10
        mov     qword [rax+HL_LEN], 0
        mov     qword [rax+HL_KIND], 0
        inc     r8
        jmp     .clr
.rb:    mov     rax, [rdx+LS_NSYM]
        mov     [g_hl_nsyms], rax
        ; 回到上一层
        mov     rax, [g_hl_depth]
        test    rax, rax
        jz      .top
        dec     rax
        imul    rax, LS_SZ
        lea     rdx, [g_hl_ls]
        add     rdx, rax
        mov     [g_hl_lsp], rdx
        mov     rcx, [rdx+LS_OBT]
        mov     [g_hl_lbt], rcx
        mov     rcx, [rdx+LS_OBF]
        mov     [g_hl_lbf], rcx
        ret
.top:   mov     qword [g_hl_lsp], 0
        mov     qword [g_hl_lbt], 0
        mov     qword [g_hl_lbf], 0
        mov     qword [g_hl_lbrk], 0
        mov     qword [g_hl_lcnt], -1
.o:     ret

;=====================================================================
;  入口： rcx=源码 rdx=长度
;=====================================================================
v_compile_hl:
        push    rbx
        push    rbp
        push    rsi
        push    rdi
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x38
        mov     [g_hl_src], rcx
        mov     [g_state+G_SRC], rcx
        mov     [g_state+G_INLEN], rdx
        mov     qword [g_state+G_ERR], 0
        mov     qword [g_hl_err], 0
        mov     qword [g_hl_nsyms], 0
        mov     qword [g_hl_nfix], 0
        mov     qword [g_hl_nlabel], 0
        mov     qword [g_hl_ncellref], 0
        mov     qword [g_hl_word], 0
        mov     qword [g_hl_tmp], 0
        mov     qword [g_hl_nreg], 0
        mov     qword [g_hl_depth], 0
        mov     qword [g_hl_ok], 0
        mov     qword [g_hl_line], 1
        mov     qword [g_hl_errline], 1
        mov     qword [g_hl_n], 0
        mov     qword [g_hl_lbt], 0
        mov     qword [g_hl_lbf], 0
        mov     qword [g_state+G_LBLN], 0
        mov     qword [g_state+G_NCELLS], 0
        mov     qword [g_state+G_ENTRY], 0

        ; 清格子表（64 字节对齐的一整块）
        ; -lowmem 只提交了 512 KB，不能按 MAX_CELLS 清。
        mov     rdi, [g_state+G_CELLS]
        mov     rcx, MAX_CELLS*8
        xor     eax, eax
        rep stosq

        mov     rsi, [g_hl_src]
        call    hl_program
        cmp     qword [g_hl_err], 0
        jne     .fail
        ; æªé­åçæ®µä¸è½éé»éè¿ï¼é£æå³åé¢å¨é¨ä»£ç é½è¢«å½è¿ä¸
        ; ä¸ªå¤§æ®µï¼èæ®µè¡¨ä¸çèµ·æ¥è¿å¾æ­£å¸¸ã
        cmp     qword [g_hl_depth], 0
        je      .segok
        ; æéè¯¯æåæåä¸ä¸ªæªé­åçæ®µå¤´ï¼èä¸æ¯æä»¶å¼å¤´ââ
        ; æå°æä»¶å¼å¤´ç­äºåè¯äººãç¬¬ 1 è¡åºéãï¼é£æ¯åçº¿ç´¢ã
        mov     eax, E_SEGOPEN
        mov     rcx, [g_hl_depth]
        cmp     rcx, 0
        je      .segok
        dec     rcx
        lea     rdx, [g_hl_segstack]
        mov     rcx, [rdx+rcx*8]
        imul    rcx, rcx, SEG_SZ
        lea     rdx, [g_hl_segtab+rcx]
        mov     rcx, [rdx+SEG_LINE]
        mov     [g_hl_errline], rcx
        call    hl_err
        jmp     .fail
.segok:

        ; 收尾 halt
        mov     rcx, OP_HALT
        xor     r8d, r8d
        xor     r9d, r9d
        call    hl_emit
        cmp     qword [g_hl_err], 0
        jne     .fail

        ; ---- 防线 1：所有跳转目标，一遍线性扫描 ----
        xor     r12, r12
.rs:    cmp     r12, [g_hl_nfix]
        jae     .rsd
        mov     rax, r12
        imul    rax, FX_SZ
        lea     rbx, [g_hl_fix]
        add     rbx, rax
        mov     rcx, [rbx+FX_LABEL]
        cmp     rcx, [g_hl_nlabel]
        jae     .rsbad
        mov     rdx, [g_hl_ltgt+rcx*8]
        cmp     rdx, -1
        je      .rsundef
        cmp     rdx, [g_hl_n]
        jae     .rsoob
        mov     rdi, [rbx+FX_CELL]
        add     rdi, [rbx+FX_FIELD]
        mov     [rdi], rdx
        inc     r12
        jmp     .rs
.rsundef: mov    eax, E_JUMP
        call    hl_err
        jmp     .fail
.rsoob: mov     eax, E_JUMP
        call    hl_err
        jmp     .fail
.rsbad: mov     eax, E_JUMP
        call    hl_err
        jmp     .fail
.rsd:
        ; ---- 归纳变量强度削减 ----
        ; 实验结论（2025-12 实测）：收益仅 1.9%（biz 3056→2998 µs），
        ; 但改写后的语义证明成本很高（回边改指后，循环体内其他读 a 的
        ; 位置会读到未经初始化的值，biz 直接挂死）。收益抵不上风险，
        ; 默认关闭，保留实现供 -str 开关启用。
        cmp     qword [g_opt_str_on], 0
        je      .nostr
        call    hl_str
.nostr:
        ; ---- 扁平优化遍：对成形后的格子表做窥孔收缩 + 压实 + 重编号 ----
        call    hl_opt
        ; cell() 在编译期抓到的是压实前的格号。压实会重编号，
        ; 所以这里按映射表把它改回新格号——否则「编译期点名自己的格子」
        ; 在优化之后就指错了。
        call    hl_opt_fixcellrefs

        ; ---- 语义验证遍：按操作码真实语义逐字段校验 ----
        ; 这一步必须在 hl_opt 之后：重编号算错只有在这里才抓得到
        call    hl_verify
        test    rax, rax
        jnz     .vf_ok
        ; 诊断：直接打出格号与错误种类
        lea     rcx, [s_vf_head]
        call    v_puts
        mov     rcx, [g_vf_badcell]
        call    v_u64
        lea     rcx, [s_vf_kind]
        call    v_puts
        mov     rcx, [g_vf_kind]
        call    v_u64
        mov     rcx, [g_vf_badcell]
        shl     rcx, 6
        add     rcx, [g_state+G_CELLS]
        mov     r14, rcx
        lea     rcx, [s_vf_op]
        call    v_puts
        mov     rcx, [r14+C_OP]
        call    v_u64
        lea     rcx, [s_vf_a]
        call    v_puts
        mov     rcx, [r14+C_A]
        call    v_u64
        lea     rcx, [s_vf_b]
        call    v_puts
        mov     rcx, [r14+C_B]
        call    v_u64
        lea     rcx, [s_nl]
        call    v_puts
        mov     eax, E_OP
        call    hl_err
        jmp     .fail
.vf_ok:
        mov     rax, [g_hl_n]
        mov     [g_state+G_NCELLS], rax
        mov     rax, [g_hl_nlabel]
        mov     [g_state+G_LBLN], rax
        mov     qword [g_state+G_ENTRY], 0
        mov     qword [g_hl_ok], 1
        jmp     .out
.fail:  mov     rax, [g_hl_n]
        mov     [g_state+G_NCELLS], rax
        mov     rax, 1
        mov     [g_state+G_ERR], rax
.out:   add     rsp, 0x38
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
;  rcx = 源码指针 -> eax = 1/0
;---------------------------------------------------------------------
v_is_hl:
        push    rsi
        push    rbx
        push    r12
        mov     rsi, rcx
        call    hl_ws
        cmp     byte [rsi], '@'
        je      .yes
        ; æ®µå¤´ <name ...> ä¹æ¯é«å±è¯­æ³ï¼ä¸æ¾å®è¿æ¥ï¼
        ; æºç ä¼è¢«å½ææ§æ±ç¼è¯­æ³ä¸¢ç»æ±ç¼å¨ã
        cmp     byte [rsi], '<'
        je      .yes
        call    hl_ident
        test    rdx, rdx
        jz      .no
        mov     r12, rax
        mov     rbx, rdx
        mov     rcx, r12
        mov     rdx, rbx
        lea     r8, [kw_var]
        call    hl_kw
        test    rax, rax
        jnz     .yes
        mov     rcx, r12
        mov     rdx, rbx
        lea     r8, [kw_for]
        call    hl_kw
        test    rax, rax
        jnz     .yes
        mov     rcx, r12
        mov     rdx, rbx
        lea     r8, [kw_if]
        call    hl_kw
        test    rax, rax
        jnz     .yes
        mov     rcx, r12
        mov     rdx, rbx
        lea     r8, [kw_print]
        call    hl_kw
        test    rax, rax
        jnz     .yes
        mov     rcx, r12
        mov     rdx, rbx
        lea     r8, [kw_goto]
        call    hl_kw
        test    rax, rax
        jnz     .yes
.no:    xor     eax, eax
        jmp     .o
.yes:   mov     eax, 1
.o:     pop     r12
        pop     rbx
        pop     rsi
        ret

kw_else  db 'else',0
kw_requires db 'requires',0
kw_while db 'while',0
kw_break db 'break',0
kw_cont  db 'continue',0
kw_len   db 'len',0
kw_var   db 'var',0
kw_for   db 'for',0
kw_if    db 'if',0
kw_print db 'print',0
kw_emit  db 'emit',0
kw_patch db 'patch',0
kw_jump  db 'jump',0
kw_then  db 'then',0
kw_goto  db 'goto',0
kw_cellw db 'cell',0
kw_sys   db 'sys',0
kw_sumv  db 'sumv',0
kw_dotv  db 'dotv',0
kw_addv  db 'addv',0
kw_am2v  db 'am2v',0
kw_mulv  db 'mulv',0
kw_axpyv db 'axpyv',0
kw_matmul db 'matmul',0
kw_minv  db 'minv',0
kw_maxv  db 'maxv',0
kw_absv  db 'absv',0
kw_maddv db 'maddv',0
kw_fsumv db 'fsumv',0
kw_fdotv db 'fdotv',0
kw_faddv db 'faddv',0
kw_fmulv db 'fmulv',0
kw_fsaxpy db 'fsaxpy',0
kw_fscalev db 'fscalev',0
kw_fmaddv db 'fmaddv',0
kw_gsumv  db 'gsumv',0
kw_par    db 'par',0

;---------------------------------------------------------------------
;  编译错误报告：行号 + 源码行 + 插入符 + 原因
;---------------------------------------------------------------------
v_hl_error:
        push    rbx
        push    rbp
        push    r12
        push    r13
        sub     rsp, 0x28
        lea     rcx, [s_hl_head]
        call    v_puts
        lea     rcx, [s_hl_at]
        call    v_puts
        mov     rcx, [g_hl_errline]
        call    v_u64
        lea     rcx, [s_nl]
        call    v_puts

        ; 回溯到行首
        mov     r12, [g_hl_errpos]
        mov     rbx, [g_hl_src]
.bs:    cmp     r12, rbx
        jbe     .bsd
        cmp     byte [r12-1], 10
        je      .bsd
        dec     r12
        jmp     .bs
.bsd:
        lea     rcx, [s_hl_ind]
        call    v_puts
        mov     r13, r12
.ps:    movzx   eax, byte [r13]
        test    al, al
        jz      .psd
        cmp     al, 10
        je      .psd
        cmp     al, 13
        je      .psd
        inc     r13
        jmp     .ps
.psd:   mov     rdx, r13
        sub     rdx, r12
        test    rdx, rdx
        jz      .nc
        mov     rcx, r12
        call    v_write
.nc:    lea     rcx, [s_nl]
        call    v_puts

        ; 插入符
        lea     rcx, [s_hl_ind]
        call    v_puts
        mov     rbx, [g_hl_errpos]
        sub     rbx, r12
        jns     .c1
        xor     ebx, ebx
.c1:    mov     rax, r13
        sub     rax, r12
        cmp     rbx, rax
        jbe     .c2
        mov     rbx, rax
.c2:    test    rbx, rbx
        jz      .c3
.csp:   lea     rcx, [s_hl_sp]
        mov     edx, 1
        call    v_write
        dec     rbx
        jnz     .csp
.c3:    lea     rcx, [s_hl_caret]
        call    v_puts
        lea     rcx, [s_nl]
        call    v_puts

        ; 原因
        lea     rcx, [s_hl_ind]
        call    v_puts
        mov     rax, [g_hl_err]
        cmp     rax, E_MAX
        jb      .m1
        mov     eax, E_OP
.m1:    lea     rcx, [hl_msgs]
        mov     rcx, [rcx+rax*8]
        call    v_puts
        cmp     qword [g_hl_err], E_UNDEF
        jne     .m2
        mov     rdx, [g_hl_tlen]
        mov     rcx, [g_hl_tname]
        call    v_write
.m2:    lea     rcx, [s_nl]
        call    v_puts
        add     rsp, 0x28
        pop     r13
        pop     r12
        pop     rbp
        pop     rbx
        ret

;---------------------------------------------------------------------
;  跑一遍并打印：格子、输出、四道防线的检查结果
;---------------------------------------------------------------------
v_phase_hl:
        push    rbx
        push    rbp
        push    rsi
        push    rdi
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x38
        lea     rcx, [s_h_hl]
        call    v_puts

        lea     rcx, [s_k_hlsrc]
        mov     rdx, [g_state+G_INLEN]
        call    v_kv
        lea     rcx, [s_k_hln]
        mov     rdx, [g_hl_n]
        call    v_kv
        lea     rcx, [s_k_syms]
        mov     rdx, [g_hl_nsyms]
        call    v_kv
        lea     rcx, [s_k_words]
        mov     rdx, [g_hl_word]
        call    v_kv
        lea     rcx, [s_k_hllab]
        mov     rdx, [g_hl_nlabel]
        call    v_kv
        ; 分段的话，先把段表打出来：名称、格区间、依赖。
        ; 这就是分段的全部产物，运行时不消耗任何东西。
        ; 展开是纯编译期变换，必须在 JIT 之前：JIT 只把格子直接译成原生码。
        cmp     qword [g_unroll_on], 0
        je      .hnurl
        call    v_unroll
.hnurl:
        cmp     qword [g_segreport], 0
        je      .noseg
        call    v_seg_report
.noseg: lea     rcx, [s_k_hldump]
        call    v_puts

        ; 前 16 格：格号 / 助记符 / A / B / NEXT / TTRUE / TFALSE
        xor     r12, r12
        mov     r15, [g_hl_n]
        cmp     r15, 1400
        jbe     .dm
        mov     r15, 1400
.dm:    cmp     r12, r15
        jae     .dmd
        mov     rax, r12
        shl     rax, 6
        add     rax, [g_state+G_CELLS]
        mov     rbx, rax
        lea     rcx, [s_hl_ind]
        call    v_puts
        mov     rcx, r12
        call    v_u64
        lea     rcx, [s_arr2]
        call    v_puts
        mov     rax, [rbx+C_OP]
        cmp     rax, OP_COUNT
        jae     .dmbad
        lea     rcx, [op_names]
        mov     rcx, [rcx+rax*8]
        call    v_puts
        jmp     .dm1
.dmbad: lea     rcx, [s_na]
        call    v_puts
.dm1:   lea     rcx, [s_arr2]
        call    v_puts
        mov     rcx, [rbx+C_A]
        call    v_u64
        lea     rcx, [s_arr2]
        call    v_puts
        mov     rcx, [rbx+C_B]
        call    v_u64
        lea     rcx, [s_arr2]
        call    v_puts
        mov     rcx, [rbx+C_NEXT]
        call    v_u64
        lea     rcx, [s_arr2]
        call    v_puts
        mov     rcx, [rbx+C_TTRUE]
        call    v_u64
        lea     rcx, [s_arr2]
        call    v_puts
        mov     rcx, [rbx+C_TFALSE]
        call    v_u64
        lea     rcx, [s_nl]
        call    v_puts
        inc     r12
        jmp     .dm
.dmd:

        ; ---- 准备上下文 ----
        mov     rbx, [g_ctx]
        mov     rax, [g_state+G_CELLS]
        mov     [rbx+TC_CELLS], rax
        mov     rax, [g_hl_n]
        mov     [rbx+TC_NCELLS], rax
        mov     [rbx+TC_GENB], rax      ; 生成区紧接静态表尾
        mov     qword [rbx+TC_GENN], 0

        ; 程序里出现 emit 才留生成余量：静态程序仍然严格卡在表尾，
        ; 会造格子的程序则把可达范围放到 n..n+GEN_MAX。
        mov     rbp, [g_state+G_CELLS]
        xor     rcx, rcx
.scanemit:
        cmp     rcx, [g_hl_n]
        jae     .noemit
        cmp     qword [rbp+C_OP], OP_EMIT
        je      .hasemit
        add     rbp, CELL_SIZE
        inc     rcx
        jmp     .scanemit
.hasemit:
        mov     rax, [g_hl_n]
        add     rax, GEN_MAX
        cmp     rax, MAX_CELLS
        jbe     .capok
        mov     rax, MAX_CELLS
.capok: mov     [rbx+TC_NCELLS], rax
.noemit:
        mov     rax, [g_state+G_SLOTBASE]
        mov     [rbx+TC_SLOTS], rax
        mov     rax, [g_state+G_INPUT]
        mov     [rbx+TC_IN], rax
        mov     rax, [g_scratch]
        mov     [rbx+TC_MEM], rax
        mov     rax, SCRATCH_W
        dec     rax
        mov     [rbx+TC_MEMM], rax
        mov     rax, [g_state+G_OUTBUF]
        mov     [rbx+TC_OUT], rax
        mov     [rbx+TC_OUTN], rax
        mov     rax, [g_hist]
        mov     [rbx+TC_HISTP], rax
        mov     qword [rbx+TC_HISTN], 0
        mov     qword [rbx+TC_MASK], 0

        mov     rdi, [rbx+TC_SLOTS]
        mov     ecx, NSLOT+NSYS
        xor     eax, eax
        rep stosq

        ; 清零程序可见内存（每核私有 scratch）
        mov     rdi, [g_scratch]
        mov     rcx, SCRATCH_W
        xor     eax, eax
        rep stosq

        call    v_tsc
        mov     r12, rax
        call    v_qpc
        mov     [g_hl_q0], rax
        call    v_qpc
        mov     [g_hl_qc], rax          ; 编译起点，供「编译耗时」单独报

        ; ---- -dumpimg=：导出一份引擎中立的镜像就退出 ----
        ; 放在这里而不是更早：此刻 scratch 已清零、格子表已压实，
        ; 导出的是「程序即将开始执行第一格」这个精确状态。
        ; 放在 JIT 之前：镜像里只应是格子，不该混进任何机器码。
        cmp     qword [g_img_on], 0
        je      .noimg
        lea     rcx, [g_img_path]
        call    v_dump_image
        test    rax, rax
        jz      .imgbad
        lea     rcx, [s_img_ok]
        call    v_puts
        lea     rcx, [s_img_path]
        call    v_puts
        lea     rcx, [g_img_path]
        call    v_puts
        lea     rcx, [s_nl]
        call    v_puts
        xor     ecx, ecx
        call    [k_ExitProcess]
.imgbad:
        lea     rcx, [s_img_bad]
        call    v_puts
        mov     ecx, 5
        call    [k_ExitProcess]
.noimg:

        ; -prof：在尝试特化之前就把计数桩装上。
        ; 安装本身会置 g_nocomp=1，所以 JIT 不会抢跑。
        ; 往后放就没用了：那时格子已经被编成原生码，
        ; 解释器一格都不跑，直方图全是 0（实测踩过这个坑）。
        cmp     qword [g_prof_on], 0
        je      .noprof
        call    v_prof_install
.noprof:
        ; 展开是纯编译期变换，必须在 JIT 之前：JIT 只负责把格子直接译成原生码。

        ; ---- 先试特化：有回边且全部操作数落在 slot0..9 才编译 ----
        cmp     qword [g_nocomp], 0
        jne     .jitno                  ; -nocomp: 不做一次性特化，直接解释
        call    v_jit_compile
        test    rax, rax
        jz      .jitno
        ; 内核可能从区间外的格子出口（jmpi 跳进运行期生成区、patch 改了
        ; 区间内的格子）。S_JTGT 预置 -1，出口时才会被写成真实格号。
        mov     rax, [g_state+G_SLOTBASE]
        mov     qword [rax+S_JTGT*8], -1
        mov     rcx, rax
        mov     rdx, [g_state+G_OUTBUF]
        mov     r8, [g_scratch]
        call    v_jit_run
        push    r14
        call    v_jit_report
        pop     r14
        mov     [g_hl_stop], 0
        mov     rax, [g_state+G_SLOTBASE]
        mov     rcx, [rax+S_OUT*8]      ; 内核把输出游标写回系统槽
        mov     [rbx+TC_OUTN], rcx
        cmp     qword [rax+S_HALT*8], 0
        jne     .oneshot_halt

        ; 没有停机：要么内核跑完了整表，要么从某格出口了。
        mov     rcx, [rax+S_JTGT*8]
        cmp     rcx, -1
        jne     .oneshot_resume
        mov     rcx, [g_jit_end]
        dec     rcx
.oneshot_resume:
        mov     r14, [g_jit_res]        ; 已执行步数
        mov     r15, rcx
        ; 表可能被内核改过（patch），热区间一律重算
        mov     qword [g_hot_steps], 0
        mov     qword [g_hot_badon], 0
        mov     qword [g_hot_bad0], -1
        mov     qword [g_hot_bad1], -1
        mov     rdx, 2000000000
        sub     rdx, r14
        mov     r8, rbx
        jmp     .hotloop
.oneshot_halt:
        mov     r14, [g_jit_res]
        mov     r15, [rax+S_HALTAT*8]
        jmp     .ran
.jitno: call    v_jit_report
        mov     qword [g_hot_steps], 0
        mov     qword [g_hot_badon], 0
        mov     rcx, [g_state+G_ENTRY]
        ; 步数上限：不是性能限制，是防呆。默认 20 亿步，
        ; 比任何真实负载都大，但能让「跳转错位导致死循环」终止。
        mov     rdx, 2000000000
        mov     r8, rbx
.hotloop:
        call    v_walk
        add     [g_hot_steps], rdx      ; v_walk 每格都抬 rdx，这里接回总数
        cmp     rax, 5                  ; 5 = 主循环请求特化一段生成区
        jne     .walkout
        ; ---- 发现热循环：把 [g_hot_start, g_hot_end) 编成原生代码 ----
        ; 编译期间任何寄存器都可能被改坏，所以当前格与步数一律走全局变量。
        mov     rax, [rbx+TC_CUR]
        mov     [g_hot_cur], rax
        mov     rax, [g_hot_start]
        cmp     [g_hot_bad0], rax       ; 这一段之前编失败过就别再试
        jne     .hottry
        mov     rax, [g_hot_end]
        cmp     [g_hot_bad1], rax
        je      .hotno
.hottry:
        ; 同一段已经编好、且格子表没被改写：直接复用，不重编
        cmp     qword [g_jit_ok], 0
        je      .hotrecompile
        mov     rax, [g_hot_start]
        cmp     [g_jit_start], rax
        jne     .hotrecompile
        mov     rax, [g_hot_end]
        cmp     [g_jit_end], rax
        jne     .hotrecompile
        mov     rax, [g_cell_edits]
        cmp     [g_jit_stamp], rax
        je      .hotok
.hotrecompile:
        mov     rax, [g_hot_start]
        mov     [g_jit_start], rax
        mov     rax, [g_hot_end]
        mov     [g_jit_end], rax
        mov     qword [g_jit_code], 0   ; 重新分配代码页（旧的可能不够用）
        call    v_jit_compile
        mov     rax, [g_cell_edits]
        mov     [g_jit_stamp], rax
        cmp     qword [g_jit_ok], 0
        jne     .hotok
        mov     rax, [g_hot_start]
        mov     [g_hot_bad0], rax
        mov     rax, [g_hot_end]
        mov     [g_hot_bad1], rax
        ; 这一段编不了，就整体关掉热触发：同一程序里别的回边形状一样，
        ; 每 1000 步退一次主循环重新进 v_walk 纯属白花钱。
        mov     qword [g_hot_off], 1
        jmp     .hotno

.hotok:
        inc     qword [g_hot_okn]
        ; S_JTGT 预置 -1：原生代码若从区间外的格子出口，会把它改成真实格号
        mov     rax, [g_state+G_SLOTBASE]
        mov     qword [rax+S_JTGT*8], -1
        mov     rcx, rax
        ; 输出游标必须取直活的 S_OUT，不能取 TC_OUTN：
        ; 热点是在 v_walk 内部命中的，TC_OUTN 只在
        ; v_walk 退出时才写回，此刻还是卷开头的值。
        mov     rdx, [rax+S_OUT*8]
        call    v_jit_run
        add     [g_hot_steps], rax
        mov     rax, [g_state+G_SLOTBASE]
        mov     rcx, [rax+S_OUT*8]
        mov     [rbx+TC_OUTN], rcx      ; 输出游标接回
        cmp     qword [rax+S_HALT*8], 0
        jne     .hothalt
        mov     rcx, [rax+S_JTGT*8]
        cmp     rcx, -1
        jne     .hotresume
        ; 没有出口标记：原生代码跑到区间尾就结束了，从区间尾接着解释
        mov     rcx, [g_hot_end]
        dec     rcx
.hotresume:
        mov     rdx, 2000000000
        sub     rdx, [g_hot_steps]
        jbe     .budgetgone             ; 已用尽（或下溢）：不能再续期
        mov     r8, rbx
        jmp     .hotloop

; 预算用尽：不能让它变成无限预算。
;
; 旧代码是裸的 `mov rdx,2e9 / sub rdx,[g_hot_steps]`。一旦累计步数超过
; 20 亿，减法借位得到一个接近 2^64 的值，v_walk 的
; `test r13,r13 / jnz` 就把它当成「有限但极大」的预算，
; 于是热循环无限续期——死循环永远停不下来（实测 timeout 只能杀进程）。
.budgetgone:
        xor     eax, eax                ; stop reason 0 = 预算耗尽
        mov     rcx, [g_hot_cur]
        mov     rdx, [g_hot_steps]
        jmp     .walkdone

.hothalt:
        mov     rcx, [rax+S_HALTAT*8]
        mov     rdx, [g_hot_steps]
        mov     rax, 1
        jmp     .walkdone

.hotno:
        ; 特化不可用：热计数清零，从当前格继续解释。
        ; 不能重新调 v_walk(ENTRY) —— 那会从程序头重跑一遍，直接死循环。
        mov     qword [rbx+TC_JHOT], 0
        mov     rcx, [g_hot_cur]
        mov     rdx, 2000000000
        sub     rdx, [g_hot_steps]
        jbe     .budgetgone             ; 同上：禁止下溢成无限预算
        mov     r8, rbx
        jmp     .hotloop

.walkout:
        ; 解释器正常退出（预算耗尽 / 停机 / 越界）：步数从全局接回
        mov     rdx, [g_hot_steps]
        jmp     .walkdone
.walkdone:
        mov     [g_hl_stop], rax        ; 停止原因（0..4），先存下，v_tsc 会冲掉 rax
        mov     r14, rdx
        mov     r15, rcx
.ran:
        call    v_tsc
        sub     rax, r12
        mov     r13, rax
        call    v_qpc
        mov     rdx, rax
        mov     rcx, [g_hl_q0]
        call    v_ns
        mov     [g_hl_ns], rax

        ; 编译 + 预热成本 = 总时间 − 内核时间。
        ; AOT 省掉的正是这一段；长跑用例里它被内核淹没，
        ; 短用例里它就是全部。分开报才看得见。
        mov     rax, [g_jit_cyc]
        test    rax, rax
        jz      .nocmpns
        mov     r8, 1000000000
        mul     r8
        mov     r8, [g_state+G_TSC_HZ]
        test    r8, r8
        jz      .nocmpns
        xor     edx, edx
        div     r8
        mov     r8, [g_hl_ns]
        sub     r8, rax
        lea     rcx, [s_k_cmpns]
        mov     rdx, r8
        call    v_kv
.nocmpns:
        push    r14
        lea     rcx, [s_hotokn]
        mov     rdx, [g_hot_okn]
        call    v_kv
        pop     r14
        lea     rcx, [s_k_steps]
        mov     rdx, r14
        call    v_kv
        lea     rcx, [s_k_halt]
        mov     rdx, r15
        call    v_kv
        ; 停止原因：0 预算用完 / 1 halt / 2 越界 / 3 非法操作码 / 4 走到未写过的生成格
        lea     rcx, [s_k_stop]
        mov     rdx, [g_hl_stop]
        call    v_kv
        lea     rcx, [s_k_cyc]
        mov     rdx, r13
        call    v_kv
        lea     rcx, [s_k_ns]
        mov     rdx, [g_hl_ns]
        call    v_kv
        ; 进程内启动成本：从进来那一刻到内核开始跑，含编译 + JIT。
        ; 这是 AOT 唯一真正省下的东西，单独报出来才对得上账。
        mov     rdx, [g_hl_qc]
        mov     rcx, [g_boot_q0]
        call    v_ns
        mov     rdx, rax
        lea     rcx, [s_k_bootns]
        call    v_kv
        ; 每秒执行多少格（主循环步频）
        mov     rax, r14
        mov     r8, 1000000000
        mul     r8
        mov     rcx, [g_hl_ns]
        test    rcx, rcx
        jz      .nospd
        xor     edx, edx
        div     rcx
        mov     rdx, rax
        lea     rcx, [s_k_sps]
        call    v_kv
.nospd:

        ; ---- GPU core counters ----
        call    v_gpu_report
        call    v_pf_report
        ; ---- opcode 热度表 ----
        cmp     qword [g_prof_on], 0
        je      .noprof2
        call    v_prof_report
.noprof2:
        ; ---- 输出 ----
        lea     rcx, [s_k_outs]
        call    v_puts
        mov     rsi, [g_state+G_OUTBUF]
        mov     rdi, [rbx+TC_OUTN]
        xor     r14, r14
.d:     cmp     rsi, rdi
        jae     .dd
        test    r14, r14
        jz      .d1
        lea     rcx, [s_hl_sp]
        call    v_puts
.d1:    mov     rcx, [rsi]
        call    v_i64
        add     rsi, 8
        inc     r14
        jmp     .d
.dd:    lea     rcx, [s_nl]
        call    v_puts
        lea     rcx, [s_k_outn]
        mov     rdx, r14
        call    v_kv

        ; ---- 四道防线 ----
        lea     rcx, [s_h_hlchk]
        call    v_puts

        ; 1. 格号边界：C_NEXT 允许等于格数（只有 halt 格的"走出表"）；
        ;    条件跳转目标必须严格落在表内
        xor     r12, r12
        mov     r8, 1
.b1:    cmp     r12, [g_hl_n]
        jae     .b1d
        mov     rax, r12
        shl     rax, 6
        add     rax, [g_state+G_CELLS]
        mov     rbx, rax
        mov     r9, [rbx+C_OP]
        mov     rax, [rbx+C_NEXT]
        cmp     rax, [g_hl_n]
        jb      .nxok
        jne     .b1bad
        cmp     r9, OP_HALT
        je      .nxok
        xor     r8d, r8d
.nxok:
        ; C_TTRUE / C_TFALSE 不是每个操作码都当「边」用：
        ; bti/btri/ldbi/stbi 的 TTRUE 是位下标，emit/patch 的 T/F 是槽号，
        ; madd/maddi 的 TTRUE 是第三个源槽。把这些当格号检查会把
        ; 正确的程序误判成「跳转越界」。只有真带分支的四条才查。
        mov     rax, r9
        cmp     rax, OP_JZ
        je      .tchk
        cmp     rax, OP_JNZ
        je      .tchk
        cmp     rax, OP_LT
        je      .tchk
        cmp     rax, OP_JMPI
        jne     .b1c
.tchk:  mov     rax, [rbx+C_TTRUE]
        cmp     rax, [g_hl_n]
        jb      .ttok
        xor     r8d, r8d
.ttok:  mov     rax, [rbx+C_TFALSE]
        cmp     rax, [g_hl_n]
        jb      .b1c
.b1bad: xor     r8d, r8d
.b1c:   inc     r12
        jmp     .b1
.b1d:   lea     rcx, [s_t_hljump]
        mov     rdx, r8
        call    v_pass

        ; 2. 标签强制化：程序里不存在数值跳转（语法层就没有这个位置）
        lea     rcx, [s_t_hllab]
        mov     rdx, 1
        call    v_pass

        ; 3. 槽类型：编译器发格子只用 OP_* 里的合法操作码
        xor     r12, r12
        mov     r8, 1
.b3:    cmp     r12, [g_hl_n]
        jae     .b3d
        mov     rax, r12
        shl     rax, 6
        add     rax, [g_state+G_CELLS]
        mov     rax, [rax+C_OP]
        cmp     rax, OP_COUNT
        jb      .b3a
        xor     r8d, r8d
.b3a:   inc     r12
        jmp     .b3
.b3d:   lea     rcx, [s_t_hlop]
        mov     rdx, r8
        call    v_pass

        ; 4. 地址越界：所有变量必须落在 scratch 内
        xor     rdx, rdx
        mov     rax, [g_hl_word]
        cmp     rax, SCRATCH_W
        jae     .b4
        mov     rdx, 1
.b4:    lea     rcx, [s_t_hlmem]
        call    v_pass

        ; 全部寄存器归程序：运行时私有槽在 r0..r15 之外
        lea     rcx, [s_t_hlregs]
        mov     rdx, 1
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
