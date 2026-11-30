;=====================================================================
;  浮点扩展核心 (f64 over SSE2)
;
;  格子模型原本只有整数：槽是 64 位 qword，所有算术走整数单元。
;  科学计算、图形、金融都离不开浮点，所以这里补一组单指令浮点格。
;
;  设计选择，以及为什么：
;
;  1. **槽的表示不变**。一个 qword 就是一份 IEEE-754 双精度位模式。
;     没有新的变量类型、没有新的分配器、没有 box。`var x = 0` 之后
;     `x = 3.5` 只是把 3.5 的位模式写进那个 qword。
;
;  2. **运算用 XMM 但不占用槽池**。XMM0 是唯一的工作寄存器，用完即弃。
;     这样浮点完全不参与寄存器分配（不像整数那样有 r0..r15 的争抢），
;     一趟 movq → 运算 → movq 就是全部开销。
;
;  3. **加减乘用 pd 形式**（addpd/subpd/mulpd）。同一条执行口、同样的
;     延迟，但一次处理 128 位——如果将来要做「一个槽装两个 f32」的
;     打包形式，这条路已经通了，现在不付额外成本。
;
;  4. **除法和开方是慢的，且不假装不慢**：divpd 14-20 周期、sqrtsd
;     15-20 周期。它们仍然是单格，只是清楚地标出这是昂贵的格。
;     需要吞吐就进 batch 核心（k_fdiv 一次 4 lane）。
;
;  5. **整数与浮点的转换是显式的**（ftoi / itof）。没有隐式提升：
;     隐式提升在扁平模型里是灾难，因为每个格子的代价必须是可预测的，
;     而"这一格会不会触发类型转换"无法从格子本身看出来。
;
;  陷阱：NaN 与 -0.0 在槽里是合法位模式，任何比较都必须走 ucomisd
;  而不是整数比较。条件跳转目前仍是整数语义，需要在语言层先转。
;=====================================================================

;---------------------------------------------------------------------
;  fadd / fsub / fmul / fdiv：两个槽
;    A = A op B
;---------------------------------------------------------------------
h_fadd:
        mov     rax, [rdi+C_A]
        mov     rdx, [rdi+C_B]
        movq    xmm0, [rbx+rax*8]
        movq    xmm1, [rbx+rdx*8]
        addpd   xmm0, xmm1
        movq    [rbx+rax*8], xmm0
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

h_fsub:
        mov     rax, [rdi+C_A]
        mov     rdx, [rdi+C_B]
        movq    xmm0, [rbx+rax*8]
        movq    xmm1, [rbx+rdx*8]
        subpd   xmm0, xmm1
        movq    [rbx+rax*8], xmm0
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

h_fmul:
        mov     rax, [rdi+C_A]
        mov     rdx, [rdi+C_B]
        movq    xmm0, [rbx+rax*8]
        movq    xmm1, [rbx+rdx*8]
        mulpd   xmm0, xmm1
        movq    [rbx+rax*8], xmm0
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

h_fdiv:
        mov     rax, [rdi+C_A]
        mov     rdx, [rdi+C_B]
        movq    xmm0, [rbx+rax*8]
        movq    xmm1, [rbx+rdx*8]
        divpd   xmm0, xmm1
        movq    [rbx+rax*8], xmm0
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

;---------------------------------------------------------------------
;  faddi / fmuli：第二个操作数是编译期常量，位模式直接放在 C_B
;
;  这一格存在的理由是 `sum = sum + 1.0` 这种循环体：用 fadd 需要一个
;  槽装 1.0，而常量在编译期就已知，多一次槽读取完全是浪费。
;---------------------------------------------------------------------
h_faddi:
        mov     rax, [rdi+C_A]
        movq    xmm0, [rbx+rax*8]
        movq    xmm1, [rdi+C_B]
        addpd   xmm0, xmm1
        movq    [rbx+rax*8], xmm0
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

h_fmuli:
        mov     rax, [rdi+C_A]
        movq    xmm0, [rbx+rax*8]
        movq    xmm1, [rdi+C_B]
        mulpd   xmm0, xmm1
        movq    [rbx+rax*8], xmm0
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

;---------------------------------------------------------------------
;  ftoi / itof：显式转换
;  ftoi 向零截断（cvttsd2si），与 C 的 (long)double 一致。
;  溢出与 NaN 得到 0x8000000000000000——x86 的既定行为，不额外处理，
;  因为额外的分支会让这条格从 1 周期变成不可预测。
;---------------------------------------------------------------------
;---------------------------------------------------------------------
;  fsubi / fdivi：减去/除以一个编译期常量
;  与 faddi/fmuli 同构。除法常量的典型用法是「每轮乘换算系数」，
;  如摄氏转华氏的 x/5*9+32。
;---------------------------------------------------------------------
h_fsubi:
        mov     rax, [rdi+C_A]
        movq    xmm0, [rbx+rax*8]
        movq    xmm1, [rdi+C_B]
        subpd   xmm0, xmm1
        movq    [rbx+rax*8], xmm0
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

h_fdivi:
        mov     rax, [rdi+C_A]
        movq    xmm0, [rbx+rax*8]
        movq    xmm1, [rdi+C_B]
        divpd   xmm0, xmm1
        movq    [rbx+rax*8], xmm0
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

;---------------------------------------------------------------------
;  flt / flti：浮点小于，带真/假两个目标
;
;  ucomisd 只设 CF/ZF/PF，不设 SF/OF，所以不能直接借整数的 jb。
;  语义要的是「A < B 且两者都非 NaN」：
;     setb  -> CF=1，包括 NaN（ucomisd 在无序时置 CF=1）
;     setnp -> PF=0，即不是 NaN
;     两者相与才是真正的「小于」。
;  这是浮点比较最容易写错的一处；单独占一格而不是合成，就是为了
;  这个判断只有一份实现。
;---------------------------------------------------------------------
h_flt:
        mov     rax, [rdi+C_A]
        mov     rdx, [rdi+C_B]
        movq    xmm0, [rbx+rax*8]
        movq    xmm1, [rbx+rdx*8]
        ucomisd xmm0, xmm1
        setb    al
        setnp   dl
        and     al, dl
        jz      .no
        mov     rax, [rdi+C_TTRUE]
        ; 回边热度检测与整数 lt 完全一致：热循环检测挂在比较格上，
        ; 因为循环回边总是「比较 → 跳回块首」。
        cmp     rax, r15
        ja      .taken
        cmp     qword [g_hot_off], 0
        jne     .taken
        mov     rdx, [rbp+TC_JHOT]
        inc     rdx
        mov     [rbp+TC_JHOT], rdx
        cmp     rdx, JIT_HOT
        jae     .hot
.taken: inc     r14
        jmp     v_dispatch
.no:    mov     rax, [rdi+C_TFALSE]
        inc     r14
        jmp     v_dispatch
.hot:   mov     qword [rbp+TC_JHOT], 0
        mov     [g_hot_start], rax
        lea     rdx, [r15+1]
        call    v_hot_end
        inc     r14
        mov     r15, rax
        mov     qword [rsp], 5
        jmp     vw_out

h_flti:
        mov     rax, [rdi+C_A]
        movq    xmm0, [rbx+rax*8]
        movq    xmm1, [rdi+C_B]
        ucomisd xmm0, xmm1
        setb    al
        setnp   dl
        and     al, dl
        jz      .no
        mov     rax, [rdi+C_TTRUE]
        cmp     rax, r15
        ja      .taken
        cmp     qword [g_hot_off], 0
        jne     .taken
        mov     rdx, [rbp+TC_JHOT]
        inc     rdx
        mov     [rbp+TC_JHOT], rdx
        cmp     rdx, JIT_HOT
        jae     .hot
.taken: inc     r14
        jmp     v_dispatch
.no:    mov     rax, [rdi+C_TFALSE]
        inc     r14
        jmp     v_dispatch
.hot:   mov     qword [rbp+TC_JHOT], 0
        mov     [g_hot_start], rax
        lea     rdx, [r15+1]
        call    v_hot_end
        inc     r14
        mov     r15, rax
        mov     qword [rsp], 5
        jmp     vw_out

;---------------------------------------------------------------------
h_ftoi:
        mov     rax, [rdi+C_A]
        movq    xmm0, [rbx+rax*8]
        cvttsd2si rdx, xmm0
        mov     [rbx+rax*8], rdx
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

h_itof:
        mov     rax, [rdi+C_A]
        cvtsi2sd xmm0, qword [rbx+rax*8]
        movq    [rbx+rax*8], xmm0
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

;---------------------------------------------------------------------
;  fneg：翻转符号位。xorpd 比 0.0 - x 更正确——
;  后者在 x = 0.0 时给出 +0.0，而取负应当得到 -0.0。
;---------------------------------------------------------------------
h_fneg:
        mov     rax, [rdi+C_A]
        movq    xmm0, [rbx+rax*8]
        mov     rdx, 0x8000000000000000
        movq    xmm1, rdx
        xorpd   xmm0, xmm1
        movq    [rbx+rax*8], xmm0
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

;---------------------------------------------------------------------
;  fsqrt
;---------------------------------------------------------------------
h_fsqrt:
        mov     rax, [rdi+C_A]
        movq    xmm0, [rbx+rax*8]
        sqrtsd  xmm0, xmm0
        movq    [rbx+rax*8], xmm0
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

;---------------------------------------------------------------------
;  fout / fouti：按十进制输出
;
;  算法的选择理由：要最短且能逐位回读的十进制表示，最稳的是
;  「保留 17 位有效数字」——这正是 double 的往返精度。做法是把二进制
;  分解为 mantissa(53) * 2^exp，再用 128 位整数做定点运算，
;  一位一位地除出十进制数字。没有查表、没有大常数数组、不依赖 CRT
;  的 printf（运行时不链接 CRT）。
;
;  代价：比整数输出贵约 10 倍。输出不在热循环里，这个代价可以接受；
;  若将来要热路径的浮点格式化，那是 batch 核心的活。
;
;  边界处理：
;    - 0 / -0 特判（否则分解出的 mantissa/exp 无意义）
;    - inf / nan 特判并输出 "inf"/"-inf"/"nan"
;    - 极小的数可能输出 "0.0000000000000000"，这是精度下限，不是 bug
;---------------------------------------------------------------------
FOUT_MAXDIG = 17
FOUT_KEEP   = 16            ; digits kept after rounding

;  分派点把 op_table 基址放在 r11、格数边界放在 r10。这两个都是
;  Win64 的易失寄存器，而打印要走到 v_write -> WriteFile，
;  WriteFile 返回时 r10/r11 已被内核线程的调用约定写坏。
;  一旦不还原，`jmp qword [r11+rax*8]` 就跳到地址值上——表现为
;  「打印一行之后程序莫名停机」，stop reason 报越界。
;  这里 push/pop 而不是塞进调用者保存区：r10/r11 是同一份寄存器，
;  任何跨调用的处理器都得自己保。
h_fout:
        mov     rax, [rdi+C_A]
        mov     rcx, [rbx+rax*8]        ; v_fmt_f64 的入参在 rcx
        push    r10
        push    r11
        call    v_fmt_f64
        pop     r11
        pop     r10
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

h_fouti:
        mov     rcx, [rdi+C_B]          ; 立即数的位模式直接在格子里
        push    r10
        push    r11
        call    v_fmt_f64
        pop     r11
        pop     r10
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

;---------------------------------------------------------------------
;  v_fmt_f64 -- 把 rcx 里的 f64 位模式格式化成十进制并写出
;
;  做法：先拆位模式，再把尾数左移成 128 位的整数 P，指数记作 E，
;  使得 value = P * 2^E。然后按需缩放成「整数部分 + 小数部分」两段，
;  各用 128/64 除法逐位吐数字。全程只用整数单元。
;
;  为什么不用 x87 的 fbstp：它只给 18 位 BCD，且对 inf/nan 会抛异常，
;  需要额外的异常屏蔽设置，反而更容易出错。
;---------------------------------------------------------------------
;  v_fmt_f64 -- rcx = f64 位模式，输出十进制
;
;  算法（纯 SSE + 整数，无查表、无 CRT）：
;    1. 特判 0 / -0 / inf / nan，直接给固定串
;    2. 取绝对值，规格化到 [1,10)：反复 /10 或 x10，记十进制指数
;    3. 反复「取整数位、减掉、乘 10」敲出 17 位数字
;    4. 第一位后插小数点，去掉尾随 0
;
;  为什么不用「拆位模式 + 128 位定点折算」那版：
;  那版要把尾数连乘 5 来放大，1.0 这种值连乘 16 次就溢出 64 位，
;  饱和成 0xFFFF...，输出一个天文数字。难点不在换算本身，而在
;  「该放大多少位」需要精确的十进制位数，而那个判断又依赖 log10。
;  反复 x10 每步都重新规格化，不存在累计缩放；代价是最多几百次
;  乘除（只在 1e±300 这种极端值上），常规值 20 次以内。
;
;  精度：这一步每乘一次 10 引入一次舍入，17 位之后已经贴着 double
;  的表示极限，所以这版给出的就是「能读回原值的最短形式」的上界，
;  多余的低位 0 在步骤 4 被裁掉。
;---------------------------------------------------------------------
v_fmt_f64:
        push    rbx
        push    rbp
        push    r12
        push    r13
        push    r14
        push    r15
        ; 栈对齐：进入时 rsp % 16 == 8（call 压了返回地址），
        ; 6 次 push = 48 字节，48 % 16 == 0，所以还要减 8 的倍数
        ; 才能让调用 v_write 时对齐。0x28 正是这个数，且留出
        ; Win64 要求的 32 字节影子空间。
        sub     rsp, 0x28

        movq    xmm0, rcx
        ; ---- 符号 ----
        mov     r12, rcx
        shr     r12, 63
        ; ---- 零 / inf / nan ----
        mov     rax, rcx
        btr     rax, 63                  ; btr 只写 CF，不动 ZF！
        test    rax, rax                 ; 必须显式 test 才能让 jz 反映「值是否为 0」
        jz      .zero
        mov     rdx, rax
        shr     rdx, 52
        cmp     rdx, 0x7FF
        je      .special

        ; ---- 取绝对值 ----
        movq    xmm0, rax

        ; ---- 规格化到 [1,10) ----
        mov     rax, 0x4024000000000000  ; 10.0
        movq    xmm3, rax
        mov     rax, 0x3FF0000000000000  ; 1.0
        movq    xmm4, rax
        ; ---- find the decimal exponent, then scale ONCE ----
        ; Repeatedly dividing by 10 accumulates rounding: 12.0 drifts to
        ; 1.1999999999999999 and the digits come out as 12.00000000000009.
        ; Comparing against powers of ten first, and then dividing by
        ; the single power that matches, keeps the error to one rounding.
        ; xmm5 holds the power (exact as a double up to 1e22).
        xor     r13, r13
        movapd  xmm5, xmm4               ; pow = 1
        ucomisd xmm0, xmm4               ; value >= 1.0 ?
        jae     .up
        ; ---- value < 1: step up by multiplying (few steps for anything
        ; a program prints; denormals need up to ~300) ----
        mov     rbp, 1200
.dn:    mulsd   xmm0, xmm3
        dec     r13
        ucomisd xmm0, xmm4
        jae     .have
        dec     rbp
        jnz     .dn
        jmp     .have
        ; ---- value >= 1: grow the power until it brackets the value ----
.up:    movapd  xmm6, xmm5
        mulsd   xmm6, xmm3               ; pow * 10
        ucomisd xmm0, xmm6
        jb      .upscale
        movapd  xmm5, xmm6
        inc     r13
        cmp     r13, 400
        jb      .up
.upscale:
        divsd   xmm0, xmm5
        ucomisd xmm0, xmm3
        jb      .have
        divsd   xmm0, xmm3               ; rounding pushed it up to 10.0
        inc     r13
.have:

        ; ---- 16 significant digits as one integer ----
        ; Scaling to [1,10) and then multiplying by 1e15 gives the
        ; nearest 16-digit integer in a single rounding step. Emitting
        ; digits one at a time by repeated *10 accumulated error:
        ; 12.0 came out as 12.00000000000009 after 16 rounds.
        ; 1e15 keeps the product under 1e16, whose ulp is 2 -- so the
        ; last digit is the only one that can be off, which is exactly
        ; the precision a double actually has.
        mov     rax, 0x430C6BF526340000  ; 1e15
        movq    xmm5, rax
        mulsd   xmm0, xmm5
        cvtsd2si rax, xmm0               ; round to nearest (MXCSR default)
        mov     rcx, 10000000000000000
        cmp     rax, rcx
        jb      .n16
        ; rounded up to 17 digits (9.9999.. case): drop one, bump exponent
        mov     rcx, 10
        add     rax, 5
        xor     edx, edx
        div     rcx
        inc     r13
.n16:
        ; ---- split into 16 digits, filling backwards ----
        lea     rbx, [g_fdig+15]
        mov     rcx, 16
        mov     r9, 10
.dg:    xor     edx, edx
        div     r9
        add     dl, '0'
        mov     [rbx], dl
        dec     rbx
        dec     rcx
        jnz     .dg

        ; ---- 按十进制指数选布局 ----
        ; 定点能表达的区间是 |exp| <= 16：再大就要么全是前导零、
        ; 要么超出 17 位有效数字的表意能力，那时反而该用科学计数法。
        mov     rax, r13
        cmp     rax, -16
        jl      .sci
        cmp     rax, 16
        jg      .sci

        ; ---------- 定点 ----------
        lea     rdi, [g_fdig+32]          ; 输出区，与数字区不重叠
        test    r12, r12
        jz      .f_nosign
        mov     byte [rdi], '-'
        inc     rdi
.f_nosign:
        test    r13, r13
        js      .f_neg
        ; exp >= 0：整数部分是 digits[0..exp]
        xor     rcx, rcx
.f_ip:  cmp     rcx, r13
        ja      .f_ipd
        mov     al, [g_fdig+rcx]
        mov     [rdi], al
        inc     rdi
        inc     rcx
        jmp     .f_ip
.f_ipd:
        mov     byte [rdi], '.'
        inc     rdi
        lea     rcx, [r13+1]
        mov     rdx, rdi                  ; 小数位起点，用来判断是否为空
.f_fp:  cmp     rcx, FOUT_KEEP
        jae     .f_fpd
        mov     al, [g_fdig+rcx]
        mov     [rdi], al
        inc     rdi
        inc     rcx
        jmp     .f_fp
.f_fpd: cmp     rdi, rdx
        jne     .trim
        mov     byte [rdi], '0'           ; 整数完但不能没有小数位
        inc     rdi
        jmp     .trim
.f_neg:
        ; exp < 0：0. + 前导零 + 17 位
        mov     byte [rdi], '0'
        inc     rdi
        mov     byte [rdi], '.'
        inc     rdi
        mov     rcx, r13
        neg     rcx
        dec     rcx                       ; 小数点后先补几个 0
        jz      .f_negd
.f_z:   mov     byte [rdi], '0'
        inc     rdi
        dec     rcx
        jnz     .f_z
.f_negd:
        xor     rcx, rcx
.f_nd:  cmp     rcx, FOUT_KEEP
        jae     .trim
        mov     al, [g_fdig+rcx]
        mov     [rdi], al
        inc     rdi
        inc     rcx
        jmp     .f_nd

        ; ---------- 科学计数法 ----------
.sci:   lea     rdi, [g_fdig+32]
        test    r12, r12
        jz      .s_nosign
        mov     byte [rdi], '-'
        inc     rdi
.s_nosign:
        mov     al, [g_fdig]
        mov     [rdi], al
        inc     rdi
        mov     byte [rdi], '.'
        inc     rdi
        mov     rcx, 1
.s_d:   cmp     rcx, FOUT_KEEP
        jae     .s_dd
        mov     al, [g_fdig+rcx]
        mov     [rdi], al
        inc     rdi
        inc     rcx
        jmp     .s_d
.s_dd:  ; 尾随 0 去掉，但小数点后至少留一位
.s_t:   cmp     byte [rdi-1], '0'
        jne     .s_te
        lea     rax, [rdi-2]
        cmp     byte [rax], '.'
        je      .s_te
        dec     rdi
        jmp     .s_t
.s_te:  mov     byte [rdi], 'e'
        inc     rdi
        mov     rax, r13
        test    rax, rax
        jns     .s_pos
        mov     byte [rdi], '-'
        inc     rdi
        neg     rax
        jmp     .s_num
.s_pos: mov     byte [rdi], '+'
        inc     rdi
.s_num: lea     rbx, [g_fdig+88]          ; 指数倒着写，避开输出区
.s_n1:  xor     edx, edx
        mov     rcx, 10
        div     rcx
        add     dl, '0'
        dec     rbx
        mov     [rbx], dl
        test    rax, rax
        jnz     .s_n1
.s_n2:  lea     rax, [g_fdig+88]
        cmp     rbx, rax
        jae     .emit
        mov     al, [rbx]
        mov     [rdi], al
        inc     rbx
        inc     rdi
        jmp     .s_n2

        ; ---- 去尾随 0（小数点后至少保留一位） ----
.trim:  cmp     byte [rdi-1], '0'
        jne     .emit
        lea     rax, [rdi-2]
        cmp     byte [rax], '.'
        je      .emit
        dec     rdi
        jmp     .trim
.emit:  lea     rcx, [g_fdig+32]
        mov     rdx, rdi
        sub     rdx, rcx
        call    v_write
        jmp     .out

.zero:  lea     rcx, [s_f_zero]
        test    r12, r12
        jz      .z2
        lea     rcx, [s_f_negzero]
.z2:    call    v_puts
        jmp     .out

.special:
        mov     rdx, rcx
        shl     rdx, 12
        shr     rdx, 12
        test    rdx, rdx
        jz      .inf
        lea     rcx, [s_f_nan]
        call    v_puts
        jmp     .out
.inf:   lea     rcx, [s_f_inf]
        test    r12, r12
        jz      .i2
        lea     rcx, [s_f_neginf]
.i2:    call    v_puts

.out:   add     rsp, 0x28
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbp
        pop     rbx
        ret
s_f_zero    db '0.0',0
s_f_negzero db '-0.0',0
s_f_inf     db 'inf',0
s_f_neginf  db '-inf',0
s_f_nan     db 'nan',0

;=====================================================================
;  浮点批处理内核（AVX2 / f64）
;
;  与整数内核同构：一条 batch 格 = 整个数组的浮点运算。
;  AVX2 一次 4 个 double，4 个累加器 = 每轮 16 个。
;=====================================================================
BF_SUM      = 11    ; fsumv(a, n)          -> 和
BF_DOT      = 12    ; fdotv(a, b, n)       -> 点积
BF_ADD      = 13    ; faddv(c, a, b, n)    c = a + b
BF_MUL      = 14    ; fmulv(c, a, b, n)    c = a * b
BF_AXPY     = 15    ; fsaxpy(c, a, k, n)   c = a*k + c   (k 是 f64 位模式)
BF_SCALE    = 16    ; fscalev(c, a, k, n)  c = a * k
BF_MADD     = 17    ; fmaddv(c, a, b, n)   c += a*b
BF_COUNT    = 19    ; 18 = gsumv (GPU reduction, falls back to k_sum64)

;---------------------------------------------------------------------
;  k_fsum: rax = sum(a[i])  (f64)
;  返回值是 f64 位模式，落在 rax 里（和整数内核同一个返回约定）。
;---------------------------------------------------------------------
k_fsum:
        mov     rcx, [rdx+D_A]
        lea     rcx, [r8+rcx*8]
        mov     r10, [rdx+D_N]
        vxorpd  ymm0, ymm0, ymm0
        vxorpd  ymm1, ymm1, ymm1
        vxorpd  ymm2, ymm2, ymm2
        vxorpd  ymm3, ymm3, ymm3
        mov     r11, r10
        shr     r11, 4
        jz      .tail
.loop:  vaddpd  ymm0, ymm0, [rcx]
        vaddpd  ymm1, ymm1, [rcx+32]
        vaddpd  ymm2, ymm2, [rcx+64]
        vaddpd  ymm3, ymm3, [rcx+96]
        add     rcx, 128
        dec     r11
        jnz     .loop
.tail:  vaddpd  ymm0, ymm0, ymm1
        vaddpd  ymm2, ymm2, ymm3
        vaddpd  ymm0, ymm0, ymm2
        vextractf128 xmm1, ymm0, 1
        vaddpd  xmm0, xmm0, xmm1
        vunpckhpd xmm1, xmm0, xmm0
        vaddsd  xmm0, xmm0, xmm1
        vmovq   rax, xmm0
        mov     r11, r10
        and     r11, 15
        jz      .done
.rem:   vmovsd  xmm1, [rcx]
        vaddsd  xmm0, xmm0, xmm1
        add     rcx, 8
        dec     r11
        jnz     .rem
        vmovq   rax, xmm0
.done:  vzeroupper
        ret

;---------------------------------------------------------------------
;  k_fdot: rax = sum(a[i]*b[i])
;  AVX2 有 vmulpd，所以浮点点积是干净的两条指令，不像整数版要靠
;  vpmuludq 拼 64x64。
;---------------------------------------------------------------------
k_fdot:
        mov     rcx, [rdx+D_A]
        lea     rcx, [r8+rcx*8]
        mov     r9, [rdx+D_B]
        lea     r9, [r8+r9*8]
        mov     r10, [rdx+D_N]
        vxorpd  ymm0, ymm0, ymm0
        vxorpd  ymm1, ymm1, ymm1
        vxorpd  ymm2, ymm2, ymm2
        vxorpd  ymm3, ymm3, ymm3
        mov     r11, r10
        shr     r11, 4
        jz      .tail
.loop:  vmovupd ymm4, [rcx]
        vmulpd  ymm4, ymm4, [r9]
        vaddpd  ymm0, ymm0, ymm4
        vmovupd ymm5, [rcx+32]
        vmulpd  ymm5, ymm5, [r9+32]
        vaddpd  ymm1, ymm1, ymm5
        vmovupd ymm6, [rcx+64]
        vmulpd  ymm6, ymm6, [r9+64]
        vaddpd  ymm2, ymm2, ymm6
        vmovupd ymm7, [rcx+96]
        vmulpd  ymm7, ymm7, [r9+96]
        vaddpd  ymm3, ymm3, ymm7
        add     rcx, 128
        add     r9, 128
        dec     r11
        jnz     .loop
.tail:  vaddpd  ymm0, ymm0, ymm1
        vaddpd  ymm2, ymm2, ymm3
        vaddpd  ymm0, ymm0, ymm2
        vextractf128 xmm1, ymm0, 1
        vaddpd  xmm0, xmm0, xmm1
        vunpckhpd xmm1, xmm0, xmm0
        vaddsd  xmm0, xmm0, xmm1
        vmovq   rax, xmm0
        mov     r11, r10
        and     r11, 15
        jz      .done
.rem:   vmovsd  xmm1, [rcx]
        vmovsd  xmm2, [r9]
        vmulsd  xmm1, xmm1, xmm2
        vaddsd  xmm0, xmm0, xmm1
        add     rcx, 8
        add     r9, 8
        dec     r11
        jnz     .rem
        vmovq   rax, xmm0
.done:  vzeroupper
        ret

;---------------------------------------------------------------------
;  k_faddv / k_fmulv: c = a op b
;---------------------------------------------------------------------
k_faddv:
        mov     rcx, [rdx+D_A]
        lea     rcx, [r8+rcx*8]
        mov     r9, [rdx+D_B]
        lea     r9, [r8+r9*8]
        mov     rax, [rdx+D_C]
        lea     rax, [r8+rax*8]
        mov     r10, [rdx+D_N]
        mov     r11, r10
        shr     r11, 2
        jz      .tail
.loop:  vmovupd ymm0, [rcx]
        vaddpd  ymm0, ymm0, [r9]
        vmovupd [rax], ymm0
        add     rcx, 32
        add     r9, 32
        add     rax, 32
        dec     r11
        jnz     .loop
.tail:  mov     r11, r10
        and     r11, 3
        jz      .done
.rem:   vmovsd  xmm0, [rcx]
        vaddsd  xmm0, xmm0, [r9]
        vmovsd  [rax], xmm0
        add     rcx, 8
        add     r9, 8
        add     rax, 8
        dec     r11
        jnz     .rem
.done:  vzeroupper
        xor     eax, eax
        ret

k_fmulv:
        mov     rcx, [rdx+D_A]
        lea     rcx, [r8+rcx*8]
        mov     r9, [rdx+D_B]
        lea     r9, [r8+r9*8]
        mov     rax, [rdx+D_C]
        lea     rax, [r8+rax*8]
        mov     r10, [rdx+D_N]
        mov     r11, r10
        shr     r11, 2
        jz      .tail
.loop:  vmovupd ymm0, [rcx]
        vmulpd  ymm0, ymm0, [r9]
        vmovupd [rax], ymm0
        add     rcx, 32
        add     r9, 32
        add     rax, 32
        dec     r11
        jnz     .loop
.tail:  mov     r11, r10
        and     r11, 3
        jz      .done
.rem:   vmovsd  xmm0, [rcx]
        vmulsd  xmm0, xmm0, [r9]
        vmovsd  [rax], xmm0
        add     rcx, 8
        add     r9, 8
        add     rax, 8
        dec     r11
        jnz     .rem
.done:  vzeroupper
        xor     eax, eax
        ret

;---------------------------------------------------------------------
;  k_fsaxpy: c = a*k + c         (k 是描述符里的 f64 位模式)
;  k_fscale: c = a*k
;  两者共用一个实现，只是「是否加 c」不同。分开写是为了内层循环
;  没有分支——4 个 ymm 展开时，一条分支会被执行 4 次。
;---------------------------------------------------------------------
k_fsaxpy:
        mov     rcx, [rdx+D_A]
        lea     rcx, [r8+rcx*8]
        mov     rax, [rdx+D_C]
        lea     rax, [r8+rax*8]
        mov     r10, [rdx+D_N]
        vmovq   xmm7, qword [rdx+D_K]
        vbroadcastsd ymm7, xmm7
        mov     r11, r10
        shr     r11, 2
        jz      .tail
.loop:  vmovupd ymm0, [rcx]
        vmulpd  ymm0, ymm0, ymm7
        vaddpd  ymm0, ymm0, [rax]
        vmovupd [rax], ymm0
        add     rcx, 32
        add     rax, 32
        dec     r11
        jnz     .loop
.tail:  mov     r11, r10
        and     r11, 3
        jz      .done
.rem:   vmovsd  xmm0, [rcx]
        vmulsd  xmm0, xmm0, xmm7
        vaddsd  xmm0, xmm0, [rax]
        vmovsd  [rax], xmm0
        add     rcx, 8
        add     rax, 8
        dec     r11
        jnz     .rem
.done:  vzeroupper
        xor     eax, eax
        ret

k_fscale:
        mov     rcx, [rdx+D_A]
        lea     rcx, [r8+rcx*8]
        mov     rax, [rdx+D_C]
        lea     rax, [r8+rax*8]
        mov     r10, [rdx+D_N]
        vmovq   xmm7, qword [rdx+D_K]
        vbroadcastsd ymm7, xmm7
        mov     r11, r10
        shr     r11, 2
        jz      .tail
.loop:  vmovupd ymm0, [rcx]
        vmulpd  ymm0, ymm0, ymm7
        vmovupd [rax], ymm0
        add     rcx, 32
        add     rax, 32
        dec     r11
        jnz     .loop
.tail:  mov     r11, r10
        and     r11, 3
        jz      .done
.rem:   vmovsd  xmm0, [rcx]
        vmulsd  xmm0, xmm0, xmm7
        vmovsd  [rax], xmm0
        add     rcx, 8
        add     rax, 8
        dec     r11
        jnz     .rem
.done:  vzeroupper
        xor     eax, eax
        ret

;---------------------------------------------------------------------
;  k_fmaddv: c += a*b
;---------------------------------------------------------------------
k_fmaddv:
        mov     rcx, [rdx+D_A]
        lea     rcx, [r8+rcx*8]
        mov     r9, [rdx+D_B]
        lea     r9, [r8+r9*8]
        mov     rax, [rdx+D_C]
        lea     rax, [r8+rax*8]
        mov     r10, [rdx+D_N]
        mov     r11, r10
        shr     r11, 2
        jz      .tail
.loop:  vmovupd ymm0, [rcx]
        vmulpd  ymm0, ymm0, [r9]
        vaddpd  ymm0, ymm0, [rax]
        vmovupd [rax], ymm0
        add     rcx, 32
        add     r9, 32
        add     rax, 32
        dec     r11
        jnz     .loop
.tail:  mov     r11, r10
        and     r11, 3
        jz      .done
.rem:   vmovsd  xmm0, [rcx]
        vmulsd  xmm0, xmm0, [r9]
        vaddsd  xmm0, xmm0, [rax]
        vmovsd  [rax], xmm0
        add     rcx, 8
        add     r9, 8
        add     rax, 8
        dec     r11
        jnz     .rem
.done:  vzeroupper
        xor     eax, eax
        ret
