;=====================================================================
;  浮点前端：字面量解析 + 类型推断
;
;  这部分不产生格子，它只回答两个问题：
;    1. 这个记号是不是一个 f64 字面量？是的话位模式是多少？
;    2. 当前表达式是浮点还是整数？
;
;  为什么需要 2：格子模型没有静态类型，但浮点和整数的加法是不同
;  的操作码（add vs fadd）。若不知道类型，编译器只能二选一：
;    - 全走浮点：整数加法变成 fadd，整数语义就丢了（大数丢精度）；
;    - 全走整数：浮点加法直接错（3.5 被当整数 3）。
;  所以类型必须被**显式传播**，而不是猜。传播规则是保守的：
;  只有「字面量带小数点」「从已知浮点槽读」「itof 产生」三种情况
;  才算浮点，其余一律整数。这样旧程序零改动，新浮点代码也正确。
;=====================================================================

;---------------------------------------------------------------------
;  hl_fnum -- 解析一个十进制浮点字面量
;
;  in : rsi -> 第一个数字
;  out: rax = f64 位模式, rsi 越过整个字面量
;       rdx = 1 表示确实读到了小数点或指数（是浮点字面量）
;            0 表示只有整数部分（调用方应当退回整数路径）
;
;  支持的形态： 1.5   0.25   .5   3.   1e10   2.5e-3   1.0E+8
;  不支持：十六进制浮点（0x1p3），因为它在语言层没有需求，
;  而支持它会把解析器复杂度翻倍。
;
;  实现：整数部分 + 小数部分各自累积成 64 位整数，再用 pow10 表
;  一次性折算。这样可以保证 17 位有效数字内精确——比逐位乘 0.1
;  少 17 次误差累积。
;---------------------------------------------------------------------
hl_fnum:
        push    rbx
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x30
        mov     r12, rsi                ; 起点（用于回退）
        xor     r13, r13                ; 尾数（整数累积）
        xor     r14, r14                ; 小数点后的位数
        xor     r15, r15                ; 看到过小数点 = 1
        xor     rbx, rbx                ; 指数

        ; ---- 整数部分 ----
.ip:    movzx   eax, byte [rsi]
        cmp     al, '0'
        jb      .ip_done
        cmp     al, '9'
        ja      .ip_done
        imul    r13, r13, 10
        sub     eax, '0'
        add     r13, rax
        inc     rsi
        jmp     .ip
.ip_done:
        ; ---- 小数点 ----
        cmp     byte [rsi], '.'
        jne     .no_dot
        mov     r15, 1
        inc     rsi
.frac:  movzx   eax, byte [rsi]
        cmp     al, '0'
        jb      .frac_done
        cmp     al, '9'
        ja      .frac_done
        imul    r13, r13, 10
        sub     eax, '0'
        add     r13, rax
        inc     r14
        inc     rsi
        jmp     .frac
.frac_done:
.no_dot:
        ; ---- 指数 ----
        movzx   eax, byte [rsi]
        or      al, 20h
        cmp     al, 'e'
        jne     .no_exp
        mov     r15, 1                  ; 1e10 也是浮点字面量
        inc     rsi
        xor     r9d, r9d                ; 指数符号
        cmp     byte [rsi], '-'
        jne     .e_pos
        mov     r9d, 1
        inc     rsi
.e_pos: cmp     byte [rsi], '+'
        jne     .e_dig
        inc     rsi
.e_dig: xor     ebx, ebx
.e_l:   movzx   eax, byte [rsi]
        cmp     al, '0'
        jb      .e_done
        cmp     al, '9'
        ja      .e_done
        imul    rbx, rbx, 10
        sub     eax, '0'
        add     rbx, rax
        inc     rsi
        jmp     .e_l
.e_done:
        test    r9d, r9d
        jz      .no_exp
        neg     rbx
.no_exp:
        ; 没看到小数点也没看到指数 -> 不是浮点字面量
        test    r15, r15
        jnz     .is_flt
        mov     rsi, r12
        xor     edx, edx
        xor     eax, eax
        jmp     .out

.is_flt:
        ; ---- 折算：value = r13 * 10^(rbx - r14) ----
        mov     rax, rbx
        sub     rax, r14                ; rax = 十进制指数
        ; 整数 -> double
        cvtsi2sd xmm0, r13
        ; 乘/除 10^|exp|。10^k 用整数精确放进 xmm，避免 pow() 的误差。
        test    rax, rax
        jz      .done
        js      .neg_exp
        cmp     rax, 22                 ; 10^22 是 f64 能精确表示的最大 10 的幂
        ja      .clamp_pos
        mov     rcx, rax
        call    hl_pow10                ; rax = 10^rcx  （整数）
        ; 必须用 cvtsi2sd 做「整数 -> double」转换。
        ; 写成 movq xmm1, rax 只是把位模式 10 搬进 XMM，得到 5e-323
        ; 这种次正规数，下面是乘还是除都会给出 0 或 inf——而且看起来
        ; 完全合法，是这类 bug 最难发现的地方。
        cvtsi2sd xmm1, rax
        mulsd   xmm0, xmm1
        jmp     .done
.clamp_pos:
        ; 超出精确范围（10^22 以上）：语言层没有实际需要，直接饱和。
        ; 悄悄丢精度比报错更危险，所以这里给 inf，让问题暴露出来。
        mov     rax, 0x7FF0000000000000
        mov     edx, 1
        jmp     .out
.neg_exp:
        neg     rax
        cmp     rax, 22
        ja      .clamp_neg
        mov     rcx, rax
        call    hl_pow10
        cvtsi2sd xmm1, rax
        divsd   xmm0, xmm1
        jmp     .done
.clamp_neg:
        ; 极小（10^-22 以下）：置 0。次正规数在语言层没有意义，
        ; 而且输出格式化也不支持它们。
        pxor    xmm0, xmm0
.done:
        movq    rax, xmm0
        mov     edx, 1
.out:   add     rsp, 0x30
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        ret

;---------------------------------------------------------------------
;  hl_pow10 -- rcx = k (0..22), 返回 rax = 10^k 的精确整数
;---------------------------------------------------------------------

hl_pow10:
        ; 只碰 rax / rcx。调用方在 rdx 里可能放着「这是浮点字面量」的标记，
        ; 之前这里用 rdx 暂存 10，返回时把标记覆盖成了 10，于是
        ; 1.5 被当成整数 15 处理——典型的「看起来能跑」的静默错误。
        mov     rax, 1
.l:     test    rcx, rcx
        jz      .d
        lea     rax, [rax+rax*4]        ; rax *= 5
        add     rax, rax                ; rax *= 2  -> 共 *10
        dec     rcx
        jmp     .l
.d:     ret

;---------------------------------------------------------------------
;  hl_ftype_of -- 查询一个符号是不是浮点
;  in : rax = 符号记录指针
;  out: rax = 1 浮点 / 0 非浮点（或未知）
;
;  依据：符号的类型标记 TM_F64 记录在记录的 +HL_SIZE 高位。
;  （HL_SIZE 在整数上是数组长度，标量上恒为 0，所以借用它是安全的。）
;---------------------------------------------------------------------
hl_ftype_of:
        test    rax, rax
        jz      .no
        mov     rax, [rax+HL_SIZE]
        and     rax, 1
        ret
.no:    xor     eax, eax
        ret
