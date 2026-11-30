;=====================================================================
;  -prof: opcode execution histogram
;
;  这套东西回答一个很具体的问题：分派点该内联哪两条处理器？
;
;  现在 v_dispatch 里内联的是 addi 和 lt，理由写在注释里——「这两个
;  合计占半数以上」。那是估计，从来没量过。而分派点偏偏是唯一不能
;  随手加计数的地方：那里每多一条指令，每一格都要替它付一次钱。
;
;  所以计数不做在分派点，而是换掉 op_table。表本来就是可写数据，
;  换表项就是换语义（-patch 一直在用这条路）。每格先跳进一个 11 字节
;  的桩，桩里 inc 一个计数器，再跳到真正的处理器。
;
;  桩必须在可写又可执行的页上，所以运行期生成。生成器只发两条指令：
;      48 FF 05 <rel32>    inc qword [rip+rel32]
;      E9 <rel32>          jmp 处理器
;  两条都不碰任何通用寄存器，所以桩对被它截走的那份寄存器状态完全
;  透明——处理器看到的现场和直接跳进来时一模一样。
;
;  -prof 同时做两件事，否则数出来的是假数：
;    1. 关掉 JIT（g_nocomp=1）。整表被编成原生码之后解释器几乎不执行，
;       直方图会是一片 0。
;    2. 关掉内联的两条（g_inl_op1/g_inl_op2 置成 -1 这个不可能的号）。
;       不关的话 addi 和 lt 永远不走 op_table，直方图里它们恒为 0——
;       而它们恰恰是最需要被量到的两条。
;
;  这两条决定了读数只对「解释执行」成立。本来要量的也就是解释器，
;  所以这不是妥协，是把口径写清楚。
;=====================================================================

section '.data' data readable writeable

g_prof_on       dq 0
g_prof_page     dq 0
g_opcnt         dq OP_COUNT dup(?)
g_proforder     dq OP_COUNT dup(?)

section '.data' data readable writeable
s_prof_head     db 13,10,'  ---- opcode profile (interpreter, JIT off) ----',13,10,0
s_prof_none     db '  (no cells executed)',13,10,0
s_prof_ind      db '    ',0
s_prof_sp2      db ' ',0
s_sp            db ' ',0
s_pdot          db '.',0
s_zero          db '0',0

section '.text' code readable executable

;---------------------------------------------------------------------
;  装桩。重复调用只装一次：桩套桩会让计数翻倍，而翻倍的直方图
;  比没有直方图更坏——它看起来仍然像一个可信的数。
;---------------------------------------------------------------------
v_prof_install:
        cmp     qword [g_prof_page], 0
        jne     .o
        push    rbx
        push    r12
        push    r13
        push    r14
        push    r15
        push    rdi
        sub     rsp, 0x28

        lea     rdi, [g_opcnt]
        mov     ecx, OP_COUNT
        xor     eax, eax
        rep stosq

        ; 不能用 v_alloc_rw：它申请的是 PAGE_READWRITE，
        ; 跳进去就是应用程序崩溃（实测踩过：EXIT=139）。
        ; 桩这个东西必须同时可写可执行。
        mov     rcx, OP_COUNT*16
        call    v_prof_alloc_x
        test    rax, rax
        jz      .done
        mov     [g_prof_page], rax
        mov     r12, rax                ; 桩页基址
        xor     r13, r13                ; i
.l:     cmp     r13, OP_COUNT
        jae     .ldone
        mov     r14, r13
        shl     r14, 4
        add     r14, r12                ; 本桩地址

        mov     byte [r14], 48h         ; REX.W
        mov     byte [r14+1], 0FFh      ; /0 = inc
        mov     byte [r14+2], 05h       ; modrm: rip+rel32
        lea     rax, [g_opcnt]
        mov     rcx, r13
        shl     rcx, 3
        add     rax, rcx                ; 计数器地址
        ; inc qword [rip+rel32] 是 7 字节，
        ; rel32 的基准是下一条指令 = r14+7。
        ; 写成 +6 会让计数器地址整体偏移 1 字节——
        ; 那就不是累加 qword，而是在邻字节上每次 +256（实测踩过）。
        lea     rcx, [r14+7]
        sub     rax, rcx
        mov     [r14+3], eax

        mov     byte [r14+7], 0E9h      ; jmp rel32
        lea     rax, [op_table]
        mov     rax, [rax+r13*8]        ; 真处理器
        lea     rcx, [r14+12]
        sub     rax, rcx
        mov     [r14+8], eax

        lea     rcx, [op_table]
        mov     [rcx+r13*8], r14
        inc     r13
        jmp     .l
.ldone:
        mov     qword [g_inl_op1], -1
        mov     qword [g_inl_op2], -1
        mov     qword [g_nocomp], 1
        ; 还得关掉回边的 tier-up。实测：sum.vy 走了 1220 万步，
        ; 直方图只计到 100 万——因为计数桩装上之后，热循环仍然
        ; 在第 1000 次回边把自己编成了原生码，剩下的步数全部绕过了桩。
        mov     qword [g_hot_off], 1
.done:  add     rsp, 0x28
        pop     rdi
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
.o:     ret

;---------------------------------------------------------------------
;  rcx = 字节数 -> rax = 可写可执行页（0 = 失败）
;---------------------------------------------------------------------
v_prof_alloc_x:
        sub     rsp, 0x28
        mov     rdx, rcx
        xor     ecx, ecx
        mov     r8d, 3000h              ; MEM_COMMIT | MEM_RESERVE
        mov     r9d, 40h                ; PAGE_EXECUTE_READWRITE
        call    [k_VirtualAlloc]
        add     rsp, 0x28
        ret

;---------------------------------------------------------------------
;  rcx = count, rdx = total -> 打印 "31.2"
;
;  用千分比再拆一位小数，是为了让 0.3% 这个量级的格子也能显示出来。
;  只打整数百分比的话，「看着是 0」和「真的是 0」分辨不了，而这门
;  语言里绝大多数操作码就是 0.3% 这个量级。
;---------------------------------------------------------------------
v_pct10:
        push    rbx
        push    rbp
        sub     rsp, 0x28
        mov     rbx, rdx
        test    rbx, rbx
        jz      .z
        mov     rax, rcx
        mov     r8, 1000
        mul     r8
        div     rbx
        xor     edx, edx
        mov     rcx, 10
        div     rcx
        mov     rbp, rdx
        mov     rcx, rax
        call    v_u64
        lea     rcx, [s_pdot]
        call    v_puts
        mov     rcx, rbp
        call    v_u64
        jmp     .o
.z:     lea     rcx, [s_zero]
        call    v_puts
.o:     add     rsp, 0x28
        pop     rbp
        pop     rbx
        ret

;---------------------------------------------------------------------
;  报表：按执行次数降序取前 8 条
;
;  选择排序而不是快排：62 项、O(n^2) 也才 3800 次比较，而且不用递归，
;  在这门「一切都能线性扫描」的语言里没必要为一次诊断输出引入递归。
;---------------------------------------------------------------------
v_prof_report:
        push    rbx
        push    rbp
        push    rsi
        push    rdi
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x28

        lea     rcx, [s_prof_head]
        call    v_puts

        xor     r12, r12                ; total
        xor     r13, r13
.st:    cmp     r13, OP_COUNT
        jae     .std
        lea     rax, [g_opcnt]
        add     r12, [rax+r13*8]
        inc     r13
        jmp     .st
.std:   test    r12, r12
        jnz     .have
        lea     rcx, [s_prof_none]
        call    v_puts
        jmp     .out
.have:
        xor     r13, r13
.ini:   cmp     r13, OP_COUNT
        jae     .inid
        lea     rax, [g_proforder]
        mov     [rax+r13*8], r13
        inc     r13
        jmp     .ini
.inid:
        xor     r14, r14                ; i
.sel:   cmp     r14, OP_COUNT
        jae     .seld
        lea     rbx, [g_proforder]
        mov     rbp, [rbx+r14*8]        ; 目前最大的操作码
        mov     r15, r14                ; 它的位置
        mov     r13, r14
        inc     r13
.s2:    cmp     r13, OP_COUNT
        jae     .s2d
        mov     rax, [rbx+r13*8]
        lea     rcx, [g_opcnt]
        mov     rdx, [rcx+rax*8]
        mov     rsi, [rcx+rbp*8]
        cmp     rdx, rsi
        jbe     .s2n
        mov     rbp, rax
        mov     r15, r13
.s2n:   inc     r13
        jmp     .s2
.s2d:   mov     rax, [rbx+r14*8]
        mov     rcx, [rbx+r15*8]
        mov     [rbx+r14*8], rcx
        mov     [rbx+r15*8], rax
        inc     r14
        jmp     .sel
.seld:
        xor     r14, r14
.pr:    cmp     r14, 8
        jae     .prd
        lea     rbx, [g_proforder]
        mov     r15, [rbx+r14*8]        ; 操作码

        lea     rcx, [s_prof_ind]
        call    v_puts
        lea     rbx, [op_names]
        mov     rcx, [rbx+r15*8]
        call    v_puts
        mov     rcx, [rbx+r15*8]
        call    v_strlen
        mov     r13, 10
        sub     r13, rax
        jle     .pad0
.pad:   lea     rcx, [s_sp]
        call    v_puts
        dec     r13
        jnz     .pad
.pad0:
        lea     rcx, [g_opcnt]
        mov     rbp, [rcx+r15*8]        ; 次数
        mov     rcx, rbp
        call    v_u64
        lea     rcx, [s_prof_sp2]
        call    v_puts
        mov     rcx, rbp
        mov     rdx, r12
        call    v_pct10
        lea     rcx, [s_nl]
        call    v_puts
        inc     r14
        jmp     .pr
.prd:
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
