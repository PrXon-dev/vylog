
;=====================================================================
;  grid handlers: the main loop's op_table
;
;    in  rdi = current cell pointer, rbx = slot base, r15 = cell number
;    out rax = next cell number
;  handlers may clobber rax rcx rdx r8 r9, must preserve
;  rbx rbp rsi rdi r12 r13 r14 r15
;=====================================================================
; runtime-private slots live past the program's own r0..r15
S_IN     = NSLOT+0          ; input base
S_IMASK  = NSLOT+1          ; input index mask
S_HALT   = NSLOT+2          ; halt flag
S_HALTAT = NSLOT+3          ; cell that halted
S_OUT    = NSLOT+4          ; output cursor
S_JTGT   = NSLOT+5          ; jmpi 退出解释器时交出的目标格号
S_PFN    = NSLOT+6          ; par for：本 worker 还剩几轮（JIT 内核读它收工）

h_nop:
        ; 「真 nop」和「生成区里还没写过的空格」都是 op==0，区别只在位置：
        ; 没写过的格子必然在生成区起点之后。这条判断从分派点搬到这里，
        ; 热路径就只剩一条无条件间接跳转。
        cmp     r15, [rbp+TC_GENB]
        jae     vw_stray
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch
h_ldi:
        mov     rax, [rdi+C_A]
        mov     rdx, [rdi+C_B]
        mov     [rbx+rax*8], rdx
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch
h_mov:
        mov     rax, [rdi+C_A]
        mov     rdx, [rdi+C_B]
        mov     rcx, [rbx+rdx*8]
        mov     [rbx+rax*8], rcx
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch
h_add:
        mov     rax, [rdi+C_A]
        mov     rdx, [rdi+C_B]
        mov     rcx, [rbx+rdx*8]
        add     [rbx+rax*8], rcx
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch
; swapped in by -p: same semantics, but counts how often it ran
h_add_counted:
        mov     rax, [rdi+C_A]
        mov     rdx, [rdi+C_B]
        mov     rcx, [rbx+rdx*8]
        add     [rbx+rax*8], rcx
        inc     qword [g_ADD_HITS]
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch
h_addi:
        mov     rax, [rdi+C_A]
        mov     rdx, [rdi+C_B]
        add     [rbx+rax*8], rdx
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch
h_sub:
        mov     rax, [rdi+C_A]
        mov     rdx, [rdi+C_B]
        mov     rcx, [rbx+rdx*8]
        sub     [rbx+rax*8], rcx
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch
h_mul:
        mov     rax, [rdi+C_A]
        mov     rdx, [rdi+C_B]
        mov     rcx, [rbx+rdx*8]
        mov     r8, [rbx+rax*8]
        imul    r8, rcx
        mov     [rbx+rax*8], r8
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch
; 取模：A = A mod B；除数为 0 时 A 不变（不触发 #DE）
h_mod:
        mov     rax, [rdi+C_A]
        mov     rcx, [rdi+C_B]
        mov     rcx, [rbx+rcx*8]         ; 除数
        test    rcx, rcx
        jz      .zero
        mov     r8, [rbx+rax*8]          ; 被除数
        mov     rax, r8
        ; 无符号：文档第 599 行写的是「/ 和 % 是无符号的」，
        ; JIT 也走无符号，只有解释器这里用 cqo/idiv 是
        ; 有符号语义——同一个程序走两条路结果不同。
        xor     edx, edx
        div     rcx
        mov     r9, [rdi+C_A]            ; idiv 破坏 rdx，先把余数挪走
        mov     [rbx+r9*8], rdx
.zero:  lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch
; 取模立即数：A = A mod imm（imm 在 C_B）；imm=0 时 A 不变
h_modi:
        mov     rax, [rdi+C_A]
        mov     rcx, [rdi+C_B]
        test    rcx, rcx
        jz      .zero
        mov     r8, [rbx+rax*8]
        mov     rax, r8
        xor     edx, edx
        div     rcx
        mov     r9, [rdi+C_A]
        mov     [rbx+r9*8], rdx
.zero:  lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch
; 乘立即数：A = A * imm（A 是槽号，imm 在 C_B）
h_muli:
        mov     rax, [rdi+C_A]
        mov     rdx, [rdi+C_B]
        mov     rcx, [rbx+rax*8]
        imul    rcx, rdx
        mov     [rbx+rax*8], rcx
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch
; 乘加融合：A = A + B*C（三个都是槽号），一条格子完成
h_madd:
        mov     rax, [rdi+C_A]
        mov     rdx, [rdi+C_B]
        mov     rcx, [rdi+C_TTRUE]      ; 第三个操作数借 TTRUE 字段
        mov     r8, [rbx+rdx*8]
        imul    r8, [rbx+rcx*8]
        add     [rbx+rax*8], r8
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch
; 乘立即数加：A = A + B*imm
h_maddi:
        mov     rax, [rdi+C_A]
        mov     rdx, [rdi+C_B]
        mov     rcx, [rdi+C_TTRUE]
        mov     r8, [rbx+rdx*8]
        imul    r8, rcx
        add     [rbx+rax*8], r8
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch
; 无符号整除：A = A / B；除数为 0 时结果为 0（不触发 #DE）
h_div:
        mov     rax, [rdi+C_A]
        mov     rdx, [rdi+C_B]
        mov     rcx, [rbx+rdx*8]         ; 除数
        test    rcx, rcx
        jz      .zero
        mov     r8, [rbx+rax*8]          ; 被除数
        mov     rax, r8
        xor     edx, edx                ; 无符号，与 JIT 一致
        div     rcx
        mov     rdx, [rdi+C_A]           ; idiv 破坏 rdx，重取目标槽号
        mov     [rbx+rdx*8], rax
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch
.zero:  mov     rdx, [rdi+C_A]
        mov     qword [rbx+rdx*8], 0
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch
; 无符号右移：A = A >> B（B 是移位量槽；移位量按 x86 语义取低 6 位）
h_shr:
        mov     rax, [rdi+C_A]
        mov     rdx, [rdi+C_B]
        mov     rcx, [rbx+rdx*8]
        mov     r8, [rbx+rax*8]
        shr     r8, cl
        mov     [rbx+rax*8], r8
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch
; 无符号右移立即数：A = A >> imm
h_shri:
        mov     rax, [rdi+C_A]
        mov     rcx, [rdi+C_B]
        mov     r8, [rbx+rax*8]
        shr     r8, cl
        mov     [rbx+rax*8], r8
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch
; 与立即数：A = A & imm
h_andi:
        mov     rax, [rdi+C_A]
        mov     rcx, [rdi+C_B]
        and     [rbx+rax*8], rcx
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch
h_jmp:
        ; 回边热计数：jmp 往「不比自己大的格号」跳 = 循环回边。
        ; 启动时整表编译失败的程序（静态区里有 emit/patch）会落到解释器，
        ; 那些程序的热循环同样在这里被认出来，只编译循环本身。
        mov     rax, [rdi+C_NEXT]
        cmp     rax, r15
        ja      .plain                  ; 前向跳转，不是回边
        cmp     qword [g_hot_off], 0
        jne     .plain
        mov     rdx, [rbp+TC_JHOT]
        inc     rdx
        mov     [rbp+TC_JHOT], rdx
        cmp     rdx, JIT_HOT
        jb      .plain
        mov     qword [rbp+TC_JHOT], 0
        mov     [g_hot_start], rax
        lea     rdx, [r15+1]
        call    v_hot_end
        inc     r14
        mov     r15, rax
        mov     qword [rsp], 5
        jmp     vw_out
.plain: inc     r14
        jmp     v_dispatch
h_jz:
        mov     rax, [rdi+C_A]
        mov     rdx, [rdi+C_B]
        mov     rcx, [rbx+rax*8]
        cmp     rcx, [rbx+rdx*8]
        jne     .no
        mov     rax, [rdi+C_TTRUE]
        inc     r14
        jmp     v_dispatch
.no:    mov     rax, [rdi+C_TFALSE]
        inc     r14
        jmp     v_dispatch
h_jnz:
        mov     rax, [rdi+C_A]
        mov     rdx, [rdi+C_B]
        mov     rcx, [rbx+rax*8]
        cmp     rcx, [rbx+rdx*8]
        je      .no
        mov     rax, [rdi+C_TTRUE]
        inc     r14
        jmp     v_dispatch
.no:    mov     rax, [rdi+C_TFALSE]
        inc     r14
        jmp     v_dispatch
h_out:
        mov     rax, [rdi+C_A]
        mov     rdx, [rbx+rax*8]
        mov     rcx, [rbx+S_OUT*8]
        mov     [rcx], rdx
        add     rcx, 8
        mov     [rbx+S_OUT*8], rcx
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch
h_inc:
        mov     rax, [rdi+C_A]
        inc     qword [rbx+rax*8]
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch
h_dec:
        mov     rax, [rdi+C_A]
        dec     qword [rbx+rax*8]
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch
; 无符号 < 的比较跳转：真/假两个目标格号
;
; 三个结构差异用例（diff1 / search / gen14）的热循环回边全是这一条
; `lt ... -> 块首`，所以热循环检测必须放在这里，而不是 jmp 上。
h_lt:
        mov     rax, [rdi+C_A]
        mov     rdx, [rdi+C_B]
        mov     rcx, [rbx+rax*8]
        cmp     rcx, [rbx+rdx*8]
        jae     .no
        mov     rax, [rdi+C_TTRUE]
        ; 回边判定：真分支跳回不比自己大的格号。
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
.hot:   ; 够热：把回边目标（= 循环头）交给调用方去编译 [头, 回边格+1)
        ; 直接写全局：调用方在主循环退出后读它们，不经过每线程上下文
        ; （上下文里那几个字段会被 vw_out 之后的路径改写，不可靠）。
        mov     qword [rbp+TC_JHOT], 0
        mov     [g_hot_start], rax
        lea     rdx, [r15+1]
        call    v_hot_end
        inc     r14
        mov     r15, rax
        mov     qword [rsp], 5
        jmp     vw_out

; 寄存器间接读写：A 的值当地址，走程序自己的内存 (TC_MEM)
h_stw:
        mov     rax, [rdi+C_A]
        mov     rdx, [rdi+C_B]
        mov     rcx, [rbx+rax*8]        ; 地址
        and     rcx, [rbp+TC_MEMM]      ; 环形，永不越界
        mov     rdx, [rbx+rdx*8]        ; 值
        mov     r8, [rbp+TC_MEM]
        mov     [r8+rcx*8], rdx
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

h_ldw:
        mov     rax, [rdi+C_A]
        mov     rdx, [rdi+C_B]
        mov     rcx, [rbx+rdx*8]        ; 地址
        and     rcx, [rbp+TC_MEMM]
        mov     r8, [rbp+TC_MEM]
        mov     r8, [r8+rcx*8]
        mov     [rbx+rax*8], r8
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

; 立即数写进内存：A 的值当地址，B 是立即数
h_ldiw:
        mov     rax, [rdi+C_A]
        mov     rcx, [rbx+rax*8]
        and     rcx, [rbp+TC_MEMM]
        mov     rdx, [rdi+C_B]
        mov     r8, [rbp+TC_MEM]
        mov     [r8+rcx*8], rdx
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

h_cmp:
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

; 绝对地址直接寻址：变量名在编译期就是一个常数地址，不需要先用 ldi 装进寄存器。
; A = 目标寄存器, B = 地址常数
h_lda:
        mov     rax, [rdi+C_A]
        mov     rcx, [rdi+C_B]
        and     rcx, [rbp+TC_MEMM]
        mov     r8, [rbp+TC_MEM]
        mov     r8, [r8+rcx*8]
        mov     [rbx+rax*8], r8
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

h_sta:
        mov     rax, [rdi+C_A]
        mov     rcx, [rdi+C_B]
        and     rcx, [rbp+TC_MEMM]
        mov     r8, [rbp+TC_MEM]
        mov     r9, [rbx+rax*8]
        mov     [r8+rcx*8], r9
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

; 基址立即数 + 寄存器下标：A=目标寄存器, B=(基址<<32)|下标寄存器号
; 数组访问一格完成，不用先 ldi 基址再 add 再 ldw
h_ldax:
        mov     rax, [rdi+C_A]
        mov     rdx, [rdi+C_B]
        mov     rcx, rdx
        shr     rcx, 32                 ; 基址
        and     edx, 0FFFFh             ; 下标寄存器号
        mov     r8, [rbx+rdx*8]         ; 下标值
        add     rcx, r8                 ; 基址 + 下标
        and     rcx, [rbp+TC_MEMM]
        mov     r9, [rbp+TC_MEM]
        mov     r9, [r9+rcx*8]
        mov     [rbx+rax*8], r9
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

; 同样寻址方式的写：A=值寄存器, B=(基址<<32)|下标寄存器号
h_stax:
        mov     rax, [rdi+C_A]
        mov     rdx, [rdi+C_B]
        mov     rcx, rdx
        shr     rcx, 32
        and     edx, 0FFFFh
        mov     r8, [rbx+rdx*8]
        add     rcx, r8
        and     rcx, [rbp+TC_MEMM]
        mov     r9, [rbp+TC_MEM]
        mov     rax, [rbx+rax*8]
        mov     [r9+rcx*8], rax
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

;---------------------------------------------------------------------
;  字节数组（u8）：元素 1 字节，内存流量是 64 位数组的 1/8
;
;  scratch 物理上是 8MB 的 word 数组。u8 数组用它的字节视图：
;  基址是 word 号，元素地址 = base*8 + 字节下标。
;  掩码用 BMEMM（= SCRATCH_W*8-1），保证永不越出这块保留区。
;
;  为什么值得单开四个 opcode：数组元素宽度是语言语义，
;  用一条 and + 三次移位在每条访问上现算，比多四个 opcode 贵得多。
;  实测 nsieve（16 万元素）从 1.12ms 降到 0.6x，因为数据从
;  1.28MB（>L2）缩到 160KB（L2 内）。
;---------------------------------------------------------------------

; ldb A, (base<<32|idx) : A = byte[base*8 + Ridx]
h_ldb:
        mov     rax, [rdi+C_A]
        mov     rdx, [rdi+C_B]
        mov     rcx, rdx
        shr     rcx, 32
        shl     rcx, 3                  ; word 号 -> 字节偏移
        and     edx, 0FFFFh
        mov     r8, [rbx+rdx*8]         ; 下标值
        add     rcx, r8
        and     rcx, [rbp+TC_BMEMM]
        mov     r9, [rbp+TC_MEM]
        movzx   edx, byte [r9+rcx]      ; 零扩展：u8 语义是无符号字节
        mov     [rbx+rax*8], rdx
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

; stb A, (base<<32|idx) : byte[base*8 + Ridx] = A（截低 8 位）
h_stb:
        mov     rax, [rdi+C_A]
        mov     rdx, [rdi+C_B]
        mov     rcx, rdx
        shr     rcx, 32
        shl     rcx, 3
        and     edx, 0FFFFh
        mov     r8, [rbx+rdx*8]
        add     rcx, r8
        and     rcx, [rbp+TC_BMEMM]
        mov     r9, [rbp+TC_MEM]
        mov     rax, [rbx+rax*8]
        mov     [r9+rcx], al
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

; ldbi A, base, imm : A = byte[base*8 + imm]
; 下标是编译期常量时用这条，省掉一次下标寄存器装载
h_ldbi:
        mov     rax, [rdi+C_A]
        mov     rcx, [rdi+C_B]
        shl     rcx, 3
        add     rcx, [rdi+C_TTRUE]
        and     rcx, [rbp+TC_BMEMM]
        mov     r9, [rbp+TC_MEM]
        movzx   edx, byte [r9+rcx]
        mov     [rbx+rax*8], rdx
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

; stbi A, base, imm : byte[base*8 + imm] = A
h_stbi:
        mov     rax, [rdi+C_A]
        mov     rcx, [rdi+C_B]
        shl     rcx, 3
        add     rcx, [rdi+C_TTRUE]
        and     rcx, [rbp+TC_BMEMM]
        mov     r9, [rbp+TC_MEM]
        mov     rax, [rbx+rax*8]
        mov     [r9+rcx], al
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

;---------------------------------------------------------------------
;  位图（bit）：每元素 1 bit，是 u8 的 1/8 内存流量
;
;  byte 地址 = base*8 + (idx >> 3)，位号 = idx & 7。
;
;  为什么不用 bts / btr 内存形态：实测它们是微码指令。同一份 nsieve，
;  C 里写 flags[j>>3] &= ~(1<<(j&7)) 是 0.75ms，写 btr 是 2.70ms —— 慢
;  3.6 倍。位索引寻址在微码里被串行化，而「读字节 -> 移位 -> 写回」是
;  三条独立指令，乱序核能吃掉延迟。所以这里全部走字节读改写。
;  代价是丢了同字节其它位的原子性；但 Vylog 单线程走格子，同字节的
;  其它位也是我们自己写的，不需要原子性。
; ---------------------------------------------------------------------

; 位图的掩码要放进 cl 做移位（shl 只认 cl），而 rcx 同时被地址占用，
; 所以每个 handler 都「先算掩码进 r10，再重算一次地址」。
; 重复那几条只是编译期的代码量，运行时地址那半段本来就要算。

; bt A, (base<<32|idx) : A = bit
h_bt:
        mov     rax, [rdi+C_A]
        mov     rdx, [rdi+C_B]
        mov     rcx, rdx
        shr     rcx, 32
        shl     rcx, 3
        and     edx, 0FFFFh
        mov     r8, [rbx+rdx*8]         ; 下标
        mov     rdx, r8
        shr     rdx, 3
        add     rcx, rdx
        and     rcx, [rbp+TC_BMEMM]
        and     r8d, 7
        mov     r9, [rbp+TC_MEM]
        movzx   edx, byte [r9+rcx]
        mov     ecx, r8d
        shr     edx, cl
        and     edx, 1
        mov     [rbx+rax*8], rdx
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

; bts A, (base<<32|idx) : bit = A&1
h_bts:
        ; r10/r11 是分派点的常驻寄存器（本核格数 / op_table），
        ; 这里一个都不能碰。可用的临时只有 rax/rcx/rdx/r8/r9/rsi。
        mov     rax, [rdi+C_A]
        mov     r9, [rbx+rax*8]         ; 源值
        mov     rdx, [rdi+C_B]
        mov     rcx, rdx
        shr     rcx, 32
        shl     rcx, 3                  ; base*8
        and     edx, 0FFFFh
        mov     rsi, [rbx+rdx*8]        ; 下标
        mov     rdx, rsi
        shr     rdx, 3
        add     rcx, rdx
        and     rcx, [rbp+TC_BMEMM]     ; 字节地址
        and     esi, 7                  ; 位号
        mov     r8, 1
        mov     rax, rcx                ; 地址挪开：shl 只认 cl
        mov     ecx, esi
        shl     r8, cl                  ; mask = 1 << 位号
        mov     rsi, [rbp+TC_MEM]
        test    r9b, 1
        jz      .bts_clr
        or      [rsi+rax], r8b
        jmp     .bts_done
.bts_clr:
        not     r8b
        and     [rsi+rax], r8b
.bts_done:
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

; btr A, (base<<32|idx) : 无条件清位（不读 A）
h_btr:
        mov     rdx, [rdi+C_B]
        mov     rcx, rdx
        shr     rcx, 32
        shl     rcx, 3
        and     edx, 0FFFFh
        mov     rsi, [rbx+rdx*8]
        mov     rdx, rsi
        shr     rdx, 3
        add     rcx, rdx
        and     rcx, [rbp+TC_BMEMM]
        and     esi, 7
        mov     r8, 1
        mov     rax, rcx
        mov     ecx, esi
        shl     r8, cl
        not     r8b
        mov     rsi, [rbp+TC_MEM]
        and     [rsi+rax], r8b
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

; bti A, base, imm
h_bti:
        mov     rax, [rdi+C_A]
        mov     rcx, [rdi+C_B]
        shl     rcx, 3
        mov     r8, [rdi+C_TTRUE]
        mov     rdx, r8
        shr     rdx, 3
        add     rcx, rdx
        and     rcx, [rbp+TC_BMEMM]
        and     r8d, 7
        mov     r9, [rbp+TC_MEM]
        movzx   edx, byte [r9+rcx]
        mov     ecx, r8d
        shr     edx, cl
        and     edx, 1
        mov     [rbx+rax*8], rdx
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

; btsi A, base, imm
h_btsi:
        mov     rax, [rdi+C_A]
        mov     r9, [rbx+rax*8]         ; 源值
        mov     rcx, [rdi+C_B]
        shl     rcx, 3
        mov     rsi, [rdi+C_TTRUE]
        mov     rdx, rsi
        shr     rdx, 3
        add     rcx, rdx
        and     rcx, [rbp+TC_BMEMM]
        and     esi, 7
        mov     r8, 1
        mov     rax, rcx
        mov     ecx, esi
        shl     r8, cl
        mov     rsi, [rbp+TC_MEM]
        test    r9b, 1
        jz      .btsi_clr
        or      [rsi+rax], r8b
        jmp     .btsi_done
.btsi_clr:
        not     r8b
        and     [rsi+rax], r8b
.btsi_done:
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

; btri A, base, imm : 无条件清位
h_btri:
        mov     rcx, [rdi+C_B]
        shl     rcx, 3
        mov     rsi, [rdi+C_TTRUE]
        mov     rdx, rsi
        shr     rdx, 3
        add     rcx, rdx
        and     rcx, [rbp+TC_BMEMM]
        and     esi, 7
        mov     r8, 1
        mov     rax, rcx
        mov     ecx, esi
        shl     r8, cl
        not     r8b
        mov     rsi, [rbp+TC_MEM]
        and     [rsi+rax], r8b
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

h_ldin:
        mov     rax, [rdi+C_A]
        mov     rdx, [rdi+C_B]
        mov     rcx, [rbx+rdx*8]
        and     rcx, [rbx+S_IMASK*8]    ; wrap: never read outside the input table
        mov     rdx, [rbx+S_IN*8]
        mov     rdx, [rdx+rcx*8]
        mov     [rbx+rax*8], rdx
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch
; multiple-fallback: Version+1 only, history appended in order
h_save:
        inc     qword [rdi+C_VER]
        ; -lowmem 下历史区只提交了 512 KB（够 3.2 万条）。
        ; 一旦写满就再提交一倍，否则第 3.2 万条之后就是访问违例。
        mov     rdx, [rbp+TC_HISTN]     ; per-thread history cursor: no shared write
        cmp     qword [g_lowmem], 0
        je      .hs_cap
        test    rdx, rdx
        jz      .hs_cap                 ; 第一条前面已提交
        mov     rax, rdx
        dec     rax
        test    rax, 2047               ; 每 2048 条检查一次
        jnz     .hs_cap
        ; v_commit 会换掉 rcx/rdx/r8/r9，而换行器同时还握着
        ; 本格的计数器与内存指针。按 Win64 保存再调。
        push    rcx
        push    rdx
        push    r8
        push    r9
        push    r10
        push    r11
        mov     rcx, [rbp+TC_HISTP]
        mov     rax, rdx
        shl     rax, 4                  ; 历史条 16 字节
        add     rcx, rax
        mov     rdx, 65536              ; 再给 64 KB
        call    v_commit
        pop     r11
        pop     r10
        pop     r9
        pop     r8
        pop     rdx
        pop     rcx
.hs_cap:
        cmp     rdx, MAX_HIST           ; buffer holds exactly MAX_HIST entries
        jae     .full
        mov     rcx, [rbp+TC_HISTP]
        mov     r8, rdx
        shl     r8, 4
        add     r8, rcx
        mov     [r8], r15
        mov     rax, [rdi+C_VER]
        mov     [r8+8], rax
        inc     qword [rbp+TC_HISTN]
.full:  lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch
h_halt:
        mov     [rbx+S_HALTAT*8], r15
        mov     qword [rbx+S_HALT*8], 1
        inc     r14                     ; halt 本身计 1 步
        jmp     vw_halted

;---------------------------------------------------------------------
;  程序即数据：运行期改写自己的格子表
;
;  这三条不是"给别的语言做解释器"，而是让一格程序能长出新的格子。
;  生成区从「进入 v_walk 时的格数」开始往上叠，一格 64 字节，
;  新格的 C_NEXT 自动连成顺序链，所以生成完直接 jmpi 过去就能跑。
;
;  边界：这里只挡住「越界」和「非法操作码」。编译期的语义验证遍
;  只在运行前跑一次，管不到运行期长出来的格子——这是这个模型的
;  固有代价，换来的是程序可以在跑的时候改自己。
;---------------------------------------------------------------------
; emit：A=槽(操作码) B=槽(A 操作数) TTRUE=槽(B 操作数) TFALSE=槽(收新格号)
;     C_AUX = 第三个操作数槽号 + 1（0 表示没给）
h_emit:
        mov     rax, [rdi+C_A]
        mov     rax, [rbx+rax*8]        ; 操作码
        cmp     rax, OP_COUNT
        jae     .skip
        mov     rdx, [rbp+TC_GENN]
        cmp     rdx, GEN_MAX
        jae     .skip
        mov     rcx, [rbp+TC_GENB]
        add     rcx, rdx                ; 新格号
        cmp     rcx, MAX_CELLS
        jae     .skip
        mov     r8, rcx
        shl     r8, 6
        add     r8, r12                 ; 新格指针
        mov     [r8+C_OP], rax
        mov     rax, [rdi+C_B]
        mov     rax, [rbx+rax*8]
        mov     [r8+C_A], rax
        mov     rax, [rdi+C_TTRUE]
        mov     rax, [rbx+rax*8]
        mov     [r8+C_B], rax
        ; 新格默认连到「下一格」：追加出来的格子是一条密排的直线块，
        ; 和编译器自己发表的格子表是同一种形状。块尾要接到哪，
        ; 由程序自己 patch（第 4 个参数可以一次给足，存在 C_VER 里，槽号+1）。
        lea     rax, [rcx+1]
        mov     [r8+C_NEXT], rax
        mov     qword [r8+C_VER], 0
        mov     r9, [rdi+C_VER]
        test    r9, r9
        jz      .nonx
        dec     r9
        mov     r9, [rbx+r9*8]
        mov     [r8+C_NEXT], r9
.nonx:
        mov     qword [r8+C_TTRUE], 0
        mov     qword [r8+C_TFALSE], 0
        mov     qword [r8+C_AUX], 0
        ; 可选第三个操作数 -> C_TTRUE
        mov     r9, [rdi+C_AUX]
        test    r9, r9
        jz      .noc
        dec     r9
        mov     r9, [rbx+r9*8]
        mov     [r8+C_TTRUE], r9
.noc:   inc     qword [rbp+TC_GENN]
        ; 边界寄存器 r10 是「本核可达的格数」。新格要立刻可达，
        ; 但 r10 只能变大不能变小（生成区本来就在静态表之外）。
        lea     r9, [rcx+1]
        cmp     r10, r9
        jae     .growok
        mov     r10, r9
        mov     [rbp+TC_NCELLS], r10
.growok:
        inc     qword [g_cell_edits]
        mov     rax, [rdi+C_TFALSE]     ; 把新格号交回程序
        mov     [rbx+rax*8], rcx
.skip:  lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

; patch：A=槽(格号) B=槽(字段 0..7) TTRUE=槽(新值)
; 字段号就是格内的 qword 下标：0=op 1=A 2=B 3=next 4=ver 5=true 6=false 7=aux
h_patch:
        mov     rax, [rdi+C_A]
        mov     rax, [rbx+rax*8]        ; 格号
        cmp     rax, r10
        jae     .skip
        mov     rdx, [rdi+C_B]
        mov     rdx, [rbx+rdx*8]        ; 字段号
        cmp     rdx, 8
        jae     .skip
        shl     rdx, 3
        shl     rax, 6
        add     rax, r12
        mov     rcx, [rdi+C_TTRUE]
        mov     rcx, [rbx+rcx*8]
        mov     [rax+rdx], rcx
        inc     qword [g_cell_edits]
.skip:  lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

; jmpi：跳到 A 槽里放着的格号。跳的是表上的位置，不是内存地址。
;
; 这也是「跳进运行期生成区」的唯一入口，所以热循环检测放在这里：
; 同一个目标被连续跳进来 JIT_HOT 次，说明那块生成出来的代码值得编译成
; 原生代码。这里只记数、只置标志，不编译——编译要重写代码页，必须等到
; 主循环退出来之后才能动手（见 vwalk 的返回原因 5）。
h_jmpi:
        ; jmpi 是「跳进运行期生成区」的唯一入口，也是生成区里密排块
        ; （gen14 那种 14 条 addi + 一条回边 = 1.21 格/工作项）的循环起点。
        ; 所以它必须能触发特化：同一个目标被连续跳进来 JIT_HOT 次，
        ; 就把 [目标, 生成区末尾) 整段编成原生码。
        ;
        ; 区间终点由 v_hot_end 延伸进生成区；起点就是目标格本身。
        ; 生成区里的回边（lt 的真分支指回块首）必须被 hasloop 认出来，
        ; 否则 jit_compile 会以 why1 拒绝——那是 v_jit_hasloop 的事。
        mov     rax, [rdi+C_A]
        mov     rax, [rbx+rax*8]        ; 目标格号
        cmp     qword [g_hot_off], 0
        jne     .plain
        mov     rdx, [rbp+TC_JHOT]
        inc     rdx
        mov     [rbp+TC_JHOT], rdx
        cmp     rdx, JIT_HOT
        jb      .plain
        mov     qword [rbp+TC_JHOT], 0
        mov     [g_hot_start], rax
        lea     rdx, [r15+1]
        call    v_hot_end
        inc     r14
        mov     r15, rax
        mov     qword [rsp], 5
        jmp     vw_out
.plain: inc     r14
        jmp     v_dispatch

;=====================================================================
;  sys - the one cell that reaches the OS
;
;  A  = slot that receives the result
;  B  = syscall index (an immediate; the compile-time verifier checks it)
;  TTRUE / TFALSE / AUX = argument slots, -1 when absent
;
;  Why this exists: the grid had 44 integer opcodes and no I/O channel
;  at all, so "write a normal program" (a server, a file tool) was
;  impossible -- not for lack of syntax, but for lack of a door. This is
;  the door, and it stays exactly one cell wide. It is an *extended
;  core*, not a change to the main loop: the JIT declines it and the
;  interpreter runs it.
;
;  bind() is synthesised: the language passes (fd, port) and the runtime
;  builds the sockaddr_in. Making every server lay out a 16-byte struct
;  by hand would be pure tax -- nothing about it is program-specific.
;=====================================================================
SYS_WSASTARTUP = 0
SYS_SOCKET     = 1
SYS_BIND       = 2
SYS_LISTEN     = 3
SYS_ACCEPT     = 4
SYS_RECV       = 5
SYS_SEND       = 6
SYS_CLOSESOCK  = 7
;
;  ---- 文件 (8..12) ----
;
;  同一扇门宽了五个号。程序里唯一能「命名文件」的方式是可变址的字节
;  数组，所以这里的 path 一律是 scratch 里的 word 下标，那里已经放着
;  一个 NUL 结尾的文件名。数据同理：word 下标 + 长度，u8[] 可以直接
;  交给 OS，中间不需要拷贝。
;
;  8  fopen(path, len)   -> handle，失败 -1
;  9  fread(fh, buf, len)-> 读到的字节数，EOF 是 0
;  10 fwrite(fh, buf, len)-> 写出的字节数
;  11 fclose(fh)         -> 0
;  12 fsize(fh)          -> 文件字节数
;  13 write(buf, len, 0) -> 把 scratch 缓冲原样写到 stdout，返回字节数
;     一格顶替 printf：解释器类程序先把字节拼在 u8[] 里再吐出去，
;     没有这条就只能 print 整数，字符串无处可走。
;
;  故意不给 seek：格子模型是顺序扫描器，而所有催生这组调用的场景
;  （读进来、过滤、写回去）都是往前走。有了 seek，程序就能四处乱跳，
;  那正是这门语言存在的意义要避开的形状。
;
SYS_FOPEN      = 8
SYS_FREAD      = 9
SYS_FWRITE     = 10
SYS_FCLOSE     = 11
SYS_FSIZE      = 12
SYS_WRITE      = 13
SYS_EPRINT     = 14      ; 把 scratch 缓冲写到 stderr，返回字节数
SYS_FREMOVE    = 15      ; 删文件
SYS_FRENAME    = 16      ; 重命名/移动
SYS_COUNT      = 17


h_sys:
        ; NOTE: r11 is the resident op_table pointer and r10 the resident
        ; cell count. Do not touch either before saving them -- reading the
        ; syscall index into r11 first was exactly the bug that crashed the
        ; first version: the handler "restored" the index into r11 and the
        ; next dispatch jumped through an integer.
        mov     rax, [rdi+C_B]          ; syscall index
        cmp     rax, SYS_COUNT
        jae     .bad
        push    r10
        push    r11
        sub     rsp, 0x40               ; 0x20 shadow + 0x10 sockaddr_in
        mov     [rsp+0x28], rax         ; keep the index across the call

        ; --- argument slots -> rcx / rdx / r8, -1 means absent ---
        xor     ecx, ecx
        mov     rax, [rdi+C_TTRUE]
        cmp     rax, -1
        je      .a1
        mov     rcx, [rbx+rax*8]
.a1:    xor     edx, edx
        mov     rax, [rdi+C_TFALSE]
        cmp     rax, -1
        je      .a2
        mov     rdx, [rbx+rax*8]
.a2:    xor     r8d, r8d
        mov     rax, [rdi+C_AUX]
        cmp     rax, -1
        je      .a3
        mov     r8, [rbx+rax*8]
.a3:
        mov     rax, [rsp+0x28]
        cmp     rax, SYS_WSASTARTUP
        je      .wsa
        cmp     rax, SYS_SOCKET
        je      .sock
        cmp     rax, SYS_BIND
        je      .bind
        cmp     rax, SYS_LISTEN
        je      .listen
        cmp     rax, SYS_ACCEPT
        je      .accept
        cmp     rax, SYS_CLOSESOCK
        je      .close
        cmp     rax, SYS_FOPEN
        je      .fopen
        cmp     rax, SYS_FREAD
        je      .fread
        cmp     rax, SYS_FWRITE
        je      .fwrite
        cmp     rax, SYS_FCLOSE
        je      .fclose
        cmp     rax, SYS_FSIZE
        je      .fsize
        cmp     rax, SYS_WRITE
        je      .swrite
        cmp     rax, SYS_EPRINT
        je      .swritee
        cmp     rax, SYS_FREMOVE
        je      .fremove
        cmp     rax, SYS_FRENAME
        je      .frename
        jmp     .bufop

.wsa:   mov     ecx, 0x202              ; version 2.2
        lea     rdx, [g_wsadata]
        call    [k_WSAStartup]
        jmp     .done
.sock:  call    [k_socket]              ; rcx=af rdx=type r8=proto
        jmp     .done
.listen:
        call    [k_listen]              ; rcx=fd rdx=backlog
        jmp     .done
.accept:
        xor     edx, edx
        xor     r8d, r8d
        call    [k_accept]              ; rcx=fd
        jmp     .done
.close: call    [k_closesocket]         ; rcx=fd
        jmp     .done
.bind:  ; rcx=fd, rdx=port -> build sockaddr_in at [rsp+0x20]
        ; Beyond the shadow space: a callee is allowed to scribble on
        ; [rsp..rsp+0x1f], and bind() reads this struct during the call.
        mov     word [rsp+0x20], 2      ; AF_INET
        mov     eax, edx
        rol     ax, 8                   ; htons
        mov     [rsp+0x22], ax
        mov     dword [rsp+0x24], 0     ; INADDR_ANY
        mov     qword [rsp+0x28], 0
        lea     rdx, [rsp+0x20]
        mov     r8d, 16
        call    [k_bind]                ; rcx=fd rdx=&sa r8=len
        jmp     .done
.bufop: ; recv / send (fd, buf word index, len)
        ; The buffer is ordinary scratch addressed by word index, so a
        ; program can fill a u8[] by hand and hand it straight over.
        mov     rax, rdx
        shl     rax, 3
        add     rax, [rbp+TC_MEM]
        mov     rdx, rax                ; rdx = real address
        xor     r9d, r9d                ; flags = 0
        cmp     qword [rsp+0x28], SYS_SEND
        je      .send
        call    [k_recv]
        jmp     .done
.send:  call    [k_send]
        jmp     .done

; ---- 文件 ----
;  path / buf 都是 scratch 的 word 下标，这里换算成真地址。
;  shl 3 + TC_MEM 与 recv/send 用的是同一条换算，程序可以把 u8[] 直接
;  交给 OS，中间没有拷贝。
.fopen: ; rcx = path word, rdx = len, r8 = mode (0 读 / 1 写)
        ; CreateFileA 有七个参数，第 5..7 个走栈：[rsp+0x20..0x30]。
        ; 本帧 0x40 够用，且此时 syscall 号已经用完，[rsp+0x28] 可以覆盖。
        mov     rax, rcx
        shl     rax, 3
        add     rax, [rbp+TC_MEM]
        mov     rcx, rax                ; rcx = path 地址
        mov     r10, GENERIC_READ_
        mov     r11d, OPEN_EXISTING_
        test    r8, r8
        jz      .fopenr
        mov     r10, GENERIC_WRITE_
        mov     r11d, CREATE_ALWAYS_
.fopenr:
        mov     [rsp+0x38], r8          ; 保住 mode —— 下面 mov r8d,1 会盖掉它
        mov     edx, r10d               ; dwDesiredAccess
        mov     r8d, 1                  ; FILE_SHARE_READ
        xor     r9d, r9d                ; no security
        ; mode: 0 = 读（必须存在），1 = 覆写（截断），2 = 追加（不截断）
        ; mode=2 以前会落进 CREATE_ALWAYS 而静默清空文件，那是最危险的
        ; 一个坑：程序以为自己只是"接着写"，实际把历史全删了。
        cmp     qword [rsp+0x38], 2
        jne     .fopen_plain
        ; 追加：以「打开或创建」的方式拿到句柄，再把文件指针挪到尾部。
        ; 不用 FILE_APPEND_DATA（那是另一种访问掩码，和 fwrite 的
        ; 现有路径不兼容），挪指针更简单，也复用同一套写入代码。
        mov     r10d, GENERIC_READ_ or GENERIC_WRITE_
        mov     edx, r10d
        mov     r11d, OPEN_ALWAYS_
.fopen_plain:
        mov     [rsp+0x20], r11         ; dwCreationDisposition
        mov     qword [rsp+0x28], FILE_ATTR_NORMAL
        mov     qword [rsp+0x30], 0
        call    [k_CreateFileA]
        cmp     rax, -1
        je      .done                   ; 失败原样回 -1
        ; 追加模式：SetFilePointer(fh, 0, NULL, FILE_END)
        push    rax
        mov     r10, rax
        cmp     qword [rsp+0x40], 2     ; push 之后 rsp 少了 8，mode 在 0x38+8
        jne     .fopen_done2
        mov     rcx, r10
        xor     edx, edx
        xor     r8d, r8d
        mov     r9d, FILE_END_
        call    [k_SetFilePointer]
.fopen_done2:
        pop     rax
        jmp     .done

.fread: ; rcx = fh, rdx = buf word, r8 = len
        mov     rax, rdx
        shl     rax, 3
        add     rax, [rbp+TC_MEM]
        mov     rdx, rax                ; lpBuffer
        lea     r9, [g_state+G_IOB]
        mov     qword [rsp+0x20], 0
        call    [k_ReadFile]
        test    rax, rax
        jz      .iozero
        mov     eax, dword [g_state+G_IOB]
        jmp     .done
.fwrite: ; rcx = fh, rdx = buf word, r8 = len
        mov     rax, rdx
        shl     rax, 3
        add     rax, [rbp+TC_MEM]
        mov     rdx, rax
        lea     r9, [g_state+G_IOB]
        mov     qword [rsp+0x20], 0
        call    [k_WriteFile]
        test    rax, rax
        jz      .iozero
        mov     eax, dword [g_state+G_IOB]
        jmp     .done
.iozero:
        xor     eax, eax
        jmp     .done
.fclose:
        call    [k_CloseHandle]
        xor     eax, eax
        jmp     .done
.fsize: ; GetFileSize 只回低 32 位；>4GB 的文件这个数不完整，够用
        xor     edx, edx
        call    [k_GetFileSize]
        jmp     .done
.swrite: ; rcx = buf word, rdx = len -> 原样写 stdout
        mov     rax, rcx
        shl     rax, 3
        add     rax, [rbp+TC_MEM]
        mov     r8, rdx
        mov     rdx, rax
        mov     rcx, [g_state+G_STDOUT]
        lea     r9, [g_state+G_IOB]
        mov     qword [rsp+0x20], 0
        call    [k_WriteFile]
        test    rax, rax
        jz      .iozero
        mov     eax, dword [g_state+G_IOB]
        jmp     .done
.swritee: ; 同上，但走 stderr —— 诊断信息不该混进 stdout 的数据流
        mov     rax, rcx
        shl     rax, 3
        add     rax, [rbp+TC_MEM]
        mov     r8, rdx
        mov     rdx, rax
        mov     rcx, [g_state+G_STDERR]
        lea     r9, [g_state+G_IOB]
        mov     qword [rsp+0x20], 0
        call    [k_WriteFile]
        test    rax, rax
        jz      .iozero
        mov     eax, dword [g_state+G_IOB]
        jmp     .done
.fremove: ; rcx = path word. 成功返回 1，失败 0
        mov     rax, rcx
        shl     rax, 3
        add     rax, [rbp+TC_MEM]
        mov     rcx, rax
        call    [k_DeleteFileA]
        jmp     .done
.frename: ; rcx = 旧路径 word, rdx = 新路径 word. 成功 1，失败 0
        mov     rax, rcx
        shl     rax, 3
        add     rax, [rbp+TC_MEM]
        mov     r10, rax
        mov     rax, rdx
        shl     rax, 3
        add     rax, [rbp+TC_MEM]
        mov     rcx, r10
        mov     rdx, rax
        call    [k_MoveFileA]
        jmp     .done
.done:  mov     rcx, [rdi+C_A]          ; rdx/rcx are dead by now; rdi is
        mov     [rbx+rcx*8], rax        ; nonvolatile under Win64, so the
                                        ; cell pointer survives the call
        add     rsp, 0x40
        pop     r11
        pop     r10
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch
.bad:   mov     rax, -1
        mov     rcx, [rdi+C_A]
        mov     [rbx+rcx*8], rax
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch

;=====================================================================
;  v_walk - the main loop
;
;   in : rcx = start cell number
;        rdx = step budget (0 = unlimited)
;        r8  = context
;   out: rax = stop reason (0 budget / 1 halt / 2 out of grid / 3 bad op)
;        rdx = steps executed
;        rcx = stop cell
;=====================================================================
;---------------------------------------------------------------------
;  热区间终点的计算：rdx = 回边格 + 1（调用方给的静态区间上界）
;  -> 返回 rdx = 实际编译上界（含生成区）
;
;  为什么要含生成区：emit 出来的格子落在静态表之后（g_hl_n .. g_hl_n+genn），
;  是 jmpi 的跳转目标。静态表里的回边（lt/jmp 跳回自己）只覆盖循环头...
;  回边格这一段，生成区在它外面；不并进来的话内核每轮都会在 jmpi 处退场，
;  生成区那段「1.21 格/工作项」的密排块永远享受不到原生码。
;
;  只在「已经生成了格子」时延伸，纯静态程序的热区间保持原样。
;---------------------------------------------------------------------
v_hot_end:
        push    rbx
        push    rcx
        push    r8
        mov     rbx, rbp                ; 当前核的上下文
        mov     rcx, [rbx+TC_GENN]
        test    rcx, rcx
        jz      .done                   ; 没有生成区：保持原上界
        mov     r8, [rbx+TC_GENB]
        add     r8, rcx                 ; 生成区末尾（不含）
        cmp     r8, rdx
        jbe     .done                   ; 生成区已经在区间内
        mov     rdx, r8
.done:  mov     [g_hot_end], rdx
        pop     r8
        pop     rcx
        pop     rbx
        ret

v_walk:
        push    rbx
        push    rbp
        push    rsi
        push    rdi
        push    r12
        push    r13
        push    r14
        push    r15
        push    r10
        push    r11
        sub     rsp, 0x28

        ; rcx=start cell, rdx=budget(0=inf), r8=ctx
        mov     r15, rcx
        ; 预算 0 表示无限：归一化成 -1，热路径就只需一条 cmp/jae，
        ; 不必每格先 test 一次预算是否为 0。
        mov     r13, rdx
        test    r13, r13
        jnz     .budget_set
        mov     r13, -1
.budget_set:
        mov     rbp, r8                 ; handlers read their history via rbp
        mov     rbx, [r8+TC_SLOTS]
        mov     r12, [r8+TC_CELLS]
        ; TC_OUTN 是活着的游标；TC_OUT 只是区域基址。
        ; v_walk 会被重入，每次从基址重来会覆掉已打印的值。
        ; 但 TC_OUTN 首次进来前还没被配，所以只有
        ; TC_OUTN 非零时才用它。
        mov     rax, [r8+TC_OUTN]
        test    rax, rax
        jnz     .outok
        mov     rax, [r8+TC_OUT]
.outok:
        mov     [rbx+S_OUT*8], rax
        mov     rax, [r8+TC_IN]
        mov     [rbx+S_IN*8], rax
        mov     rax, [rbp+TC_MASK]
        test    rax, rax
        jnz     .maskok
        mov     rax, [g_state+G_ILEN]
        dec     rax
.maskok:
        mov     [rbx+S_IMASK*8], rax    ; input index mask (ring buffer)
        mov     rax, [rbp+TC_MEM]
        test    rax, rax
        jnz     .memok
        mov     rax, [g_scratch]
        mov     [rbp+TC_MEM], rax
        mov     rax, SCRATCH_W
        dec     rax
        mov     [rbp+TC_MEMM], rax
.memok:
        ; 字节视图掩码：同一块 scratch 按字节索引，供 u8 数组使用。
        ; 必须无条件设置——它不在上面的 TC_MEM 分支里，否则第二次
        ; 进入内核（TC_MEM 已填）时会漏掉，u8 访问就拿到 0 掩码。
        mov     rcx, SCRATCH_W*8
        dec     rcx
        mov     [rbp+TC_BMEMM], rcx
        lea     r11, [op_table]         ; 常驻：每格省一次 lea
        mov     r10, [rbp+TC_NCELLS]    ; this core's own grid size
        test    r10, r10
        jnz     .ncok
        mov     r10, [g_state+G_NCELLS]
        mov     [rbp+TC_NCELLS], r10
.ncok:
        xor     r14, r14
        mov     [rbx+S_HALTAT*8], r15
        mov     qword [rbx+S_HALT*8], 0
        mov     [rsp+0x20], r8          ; keep ctx
        mov     qword [rsp], 0          ; stop reason
        mov     rax, [rbp+TC_HISTP]
        test    rax, rax
        jnz     .histok
        mov     rax, [g_hist]
        mov     [rbp+TC_HISTP], rax
.histok:
        ; 首次进入：rax 必须是起始格号（分派点第一件事就是 mov r15, rax）
        mov     rax, r15
        jmp     v_dispatch

;---------------------------------------------------------------------
;  尾调用链分派点
;
;  处理器结尾不再 ret，而是 jmp 回这里。rax 已经是下一格格号，
;  所以状态迁移（mov r15,rax / inc r14）只发生在分派点，
;  处理器自己的 ret 和主循环里的两条 mov 一并省掉。
;
;  预算与边界必须每格查，不能只在回边查。停机不用查：见下面注释。
;---------------------------------------------------------------------
v_dispatch:
        mov     r15, rax
        ; 停机不需要在这里查：S_HALT 唯一的置位点是 h_halt，而它直接
        ; 跳去 vw_halted，从不回到分派点；JIT 的 halt 同理走自己的回声。
        ; 所以「分派点看到 halt 标志」这条路径根本不存在，查它是白读一次内存。
        ;
        ; 预算与边界必须每格查，不能只在回边查。
        cmp     r14, r13                ; 无限步时 r13 = -1，永不成立
        jae     vw_budget
        cmp     r15, r10
        jae     vw_oob
        mov     rax, r15
        shl     rax, 6
        lea     rdi, [r12+rax]
        prefetcht0 [rdi+64]
        mov     rax, [rdi+C_OP]
        cmp     rax, OP_COUNT
        jae     vw_badop
        ; 最热的两个格子在分派点原地执行，省掉一次间接跳转。
        ; addi 和 lt 在多数程序里合计占半数以上，而处理器入口的间接
        ; 跳转是 Vylog 相对「C 的跳转表」唯一的劣势——C 的 switch 每格
        ; 也要跳一次，但它的表项少、目标集中。内联这两条等于把最热的
        ; 目标从内存取址变成静态比较，分支预测器可以学到。
        ; 内联谁现在走内存（g_inl_op1/2）而不是立即数：-prof 要能把
        ; 这两条也塞回 op_table 去计数，否则直方图里它们恒为 0——
        ; 而它们恰恰是最需要被量到的两条。
        cmp     rax, qword [g_inl_op1]
        je      .inl_addi
        cmp     rax, qword [g_inl_op2]
        je      .inl_lt
        ; op==0（nop）不能直接放行：生成区里还没写过的格子是全零，走到
        ; 那里说明造出来的块没接出口，顺着零格会滑回 0 号格无限绕圈。
        ; 这个区分挪进 h_nop 了——它是唯一关心这件事的处理器，放在热
        ; 路径上等于让每格都替它付一次 test/jz。
        jmp     qword [r11+rax*8]

.inl_addi:
        mov     rax, [rdi+C_A]
        mov     rcx, [rdi+C_B]
        add     [rbx+rax*8], rcx
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch
.inl_lt:
        mov     rax, [rdi+C_A]
        mov     rcx, [rdi+C_B]
        mov     rdx, [rbx+rax*8]
        cmp     rdx, [rbx+rcx*8]
        jae     .inl_lt_f
        mov     rax, [rdi+C_TTRUE]
        ; 回边热计数（内联路径同样要数，否则热循环永远发现不了）
        cmp     rax, r15
        ja      .inl_lt_go
        cmp     qword [g_hot_off], 0
        jne     .inl_lt_go
        mov     rdx, [rbp+TC_JHOT]
        inc     rdx
        mov     [rbp+TC_JHOT], rdx
        cmp     rdx, JIT_HOT
        jae     .inl_lt_hot
.inl_lt_go:
        inc     r14
        jmp     v_dispatch
.inl_lt_hot:
        mov     qword [rbp+TC_JHOT], 0
        mov     [g_hot_start], rax
        lea     rdx, [r15+1]
        call    v_hot_end
        inc     r14
        mov     r15, rax
        mov     qword [rsp], 5
        jmp     vw_out
.inl_lt_f:
        mov     rax, [rdi+C_TFALSE]
        inc     r14
        jmp     v_dispatch

vw_budget:
        mov     qword [rsp], 0
        jmp     vw_out
vw_halted:
        mov     qword [rsp], 1
        jmp     vw_out
vw_oob:
        mov     qword [rsp], 2
        jmp     vw_out
vw_badop:
        mov     qword [rsp], 3
        jmp     vw_out
vw_stray:
        mov     qword [rsp], 4
        jmp     vw_out
vw_out:
        mov     r8, [rsp+0x20]
        test    r8, r8
        jz      vw_skipctx
        mov     [r8+TC_CUR], r15
        mov     [r8+TC_STEPS], r14
        mov     rax, [rbx+S_OUT*8]
        mov     [r8+TC_OUTN], rax
        mov     rax, [rbx+S_HALTAT*8]
        mov     [r8+TC_HALT], rax
vw_skipctx:
        mov     rax, [rsp]
        mov     rdx, r14
        mov     rcx, r15
        add     rsp, 0x28
        pop     r11
        pop     r10
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rdi
        pop     rsi
        pop     rbp
        pop     rbx
        ret
