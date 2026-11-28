;=====================================================================
;  特化内核（JIT）—— 把格子表编译成原生直线代码
;
;  ------------------------------------------------------------------
;  兑现「循环格子 + 直接跳转」：
;
;  解释器每走一格都要做——取操作码、查表、间接跳转
;  jmp [op_table+op*8]。在特化内核里这一整套全部消失：连续格子被
;  翻译成一条直线，一格紧接一格往下流，只有真正的跳转才改变流向，
;  而且是原生 jmp / jcc，CPU 的分支预测器能学到。
;
;  为什么这在 Vylog 里是「免费」的：格子表本身就是控制流图。
;  一格 = 一个基本块，C_NEXT / C_TTRUE / C_TFALSE 就是三条边，
;  目标全是格号；不需要解析、SSA、活跃变量分析、支配树。
;  线性扫一遍照抄即可，格号直接变成代码偏移。
;
;  ------------------------------------------------------------------
;  寄存器约定（生成代码里）：
;
;    rdi -> 槽数组（第 16 格之后的 S_* 系统槽也从这里取）
;    rsi -> 输出游标
;    r9  -> 已执行格数
;    rax / rcx / rdx  运算中转
;
;  最热的 9 个槽被钉在 rbx rbp r8 r10 r11 r12 r13 r14 r15 上，
;  按「使用频次」挑，剩下的槽落在内存 [rdi+slot*8]。
;
;  这一条是性能的分水岭：槽全在内存时每格要「装载 / 运算 / 存回」
;  三次往返，store-to-load forwarding 有 4~5 周期延迟，实测 15.7
;  周期/格；槽在寄存器后每格只剩一两条运算指令。
;
;  步数统计按基本块累加：连续格子不各自 inc，跑到跳转处才一次性
;  add r9, K。这条串行依赖一去掉，每格的周期下限就没了。
;=====================================================================

JIT_MAXCODE = 262144
JIT_MAXLOOP = 4096
JIT_SENT    = -2
JIT_NSLOT   = 16
JIT_NREG    = 7

section '.data' data readable writeable

g_jit_code      dq 0
g_jit_used      dq 0
g_jit_ok        dq 0
g_jit_why       dq 0
g_jit_ncells    dq 0
g_jit_runs      dq 0
g_jit_cyc       dq 0
g_jit_cur       dq 0
g_jit_base      dq 0
g_jit_start     dq 0   ; 编译起点格号（0 = 从表头；运行期生成区从这里进入）
g_jit_end       dq 0   ; 编译终点格号（不含）
g_jit_exitcell  dq -1  ; 原生代码退出时要接着解释的格号（-1 = 不需要）
g_nat_lo        dq 0   ; 当前生效的原生区间 [lo, hi)
g_nat_hi        dq 0
g_nat_valid     dq 0   ; 0 = 没有生效的原生区间
g_jit_epi       dq 0
g_jit_budget    dq 2000000000
g_jit_badcell   dq -1
g_jit_badop     dq -1
g_jit_t0        dq 0
g_jit_t1        dq 0
g_jit_t2        dq 0
g_jit_t3        dq 0
g_jit_t4        dq 0
g_jit_cc        dq 0
g_jit_pend      dq 0
g_jit_res       dq 0
g_jit_ais       dq 0
g_jit_aval      dq 0
g_jit_bis       dq 0
g_jit_bval      dq 0
g_jit_sa        dq 0
g_jit_sb        dq 0
; 基本块内的常量传播状态：konst[s] = 1 表示槽 s 当前等于 kval[s]
g_jit_konst     dq JIT_NSLOT dup(?)
g_jit_kval      dq JIT_NSLOT dup(?)
g_jit_dead      dq JIT_MAXLOOP dup(?)
g_jit_dbgdump   dq 64 dup(?)
g_jit_ndead     dq 0
g_jit_cand      dq 0
g_jit_cand2     dq 0
g_jit_traced    dq 0
g_jit_rej1      dq 0
g_jit_rejcell   dq 0
g_jit_rej2      dq 0
g_jit_crossed   dq 0              ; 扫描中是否已跨过跳转落点
g_jit_ccop      dq 0              ; 扫描中的当前操作码（不与条件码暂存混用）
g_jit_map       dq JIT_NSLOT dup(?)
g_jit_freq      dq JIT_NSLOT dup(?)
g_jit_off       dq JIT_MAXLOOP dup(?)
g_jit_fixoff    dq JIT_MAXLOOP*2 dup(?)
g_jit_fixtgt    dq JIT_MAXLOOP*2 dup(?)
g_jit_nfix      dq 0
g_jit_target    dq JIT_MAXLOOP dup(?)   ; 每格是否是跳转落点
; 可分配给槽的物理寄存器（x86 编号）
g_jit_pool      db 3,5,8,10,11,13,15

s_jit_tag   db 13,10,'[JIT] ',0
s_jit_sp    db 'specialised (native straight-line kernel)',13,10,0
s_jit_fb    db 'fallback ',0
s_jit_why1  db 'no backward edge',13,10,0
s_jit_why2  db 'opcode not supported',13,10,0
s_jit_why3  db 'bad operand',13,10,0
s_jit_why4  db 'immediate too large',13,10,0
s_jit_why5  db 'no code page',13,10,0
s_jit_why6  db 'too many cells',13,10,0
s_k_jitc    db '  cells compiled',0
s_k_jitb    db '  machine code bytes',0

s_k_jitd    db '  cells eliminated',0
s_k_jitcd   db '  ldi candidates / after target check',0
s_k_r1 db '  rej: hit target',0
s_k_r2 db '  rej: bad read form',0
s_k_t1 db '  traced reads',0
s_k_tg db '  last reject cell',0
s_k_jitr    db '  kernel runs',0
s_k_jitcyc  db '  kernel cycles',0
s_k_jitns   db '  kernel wall (ns)',0
s_k_jitsp   db '  cells/s (kernel)',0
s_k_jitrg   db '  slots in registers',0
s_jit_bc    db '  at cell ',0
s_jit_bo    db '  op ',0

section '.text' code readable executable

;---------------------------------------------------------------------
;  字节发射器（只碰 rax / r8）
;---------------------------------------------------------------------
je_b:   mov     rax, [g_jit_cur]
        mov     [rax], r8b
        inc     rax
        mov     [g_jit_cur], rax
        ret

je_d:   mov     rax, [g_jit_cur]
        mov     [rax], r8d
        add     rax, 4
        mov     [g_jit_cur], rax
        ret

je_q:   mov     rax, [g_jit_cur]
        mov     [rax], r8
        add     rax, 8
        mov     [g_jit_cur], rax
        ret

; REX.W | bits   （bits = R<<2 | X<<1 | B）
jx_rex: and     r8b, 7
        or      r8b, 0x48
        jmp     je_b

; REX.W | B —— 寄存器落在 modrm.rm 时用（81 /0、FF /0 这类组指令）
;   r9 = 寄存器
jx_rexb:
        mov     r8d, r9d
        shr     r8d, 3
        and     r8d, 1
        jmp     jx_rex

; REX.W | R —— 寄存器落在 modrm.reg 时用（8B /r、89 /r、03 /r 这类）
;   r9 = 寄存器
jx_rexr:
        mov     r8d, r9d
        shr     r8d, 3
        shl     r8d, 2
        jmp     jx_rex

; REX.W | R | B —— reg 与 rm 都是扩展寄存器
;   r9 = reg 字段, r11 = rm 字段
jx_rexrb:
        mov     r8d, r9d
        shr     r8d, 3
        shl     r8d, 2
        mov     eax, r11d
        shr     eax, 3
        and     eax, 1
        or      r8d, eax
        jmp     jx_rex

; opc reg, [rdi+disp32]   /  opc [rdi+disp32], reg
;   r10b = 操作码, r9 = 寄存器(0..15), ecx = 位移
;   modrm.reg 只能是 0..7，REX.R 承载第 4 位
jx_rm:  call    jx_rexr
        mov     r8d, r10d
        call    je_b
        mov     r8d, r9d
        and     r8d, 7
        shl     r8d, 3
        or      r8d, 0x87
        call    je_b
        mov     r8d, ecx
        jmp    je_d

; opc reg, reg            （reg 在 modrm.reg，rm 在 modrm.rm）
;   r10b = 操作码, r9 = reg 字段, r11 = rm 字段
jx_rr:  call    jx_rexrb
        mov     r8d, r10d
        call    je_b
        mov     r8d, 0xC0
        mov     eax, r9d
        and     eax, 7
        shl     eax, 3
        or      r8d, eax
        mov     eax, r11d
        and     eax, 7
        or      r8d, eax
        jmp     je_b

.m:     xor     r9, r9
        mov     ecx, edx
        mov     r10b, 0x01              ; add [rdi+d], rax
        cmp     r15, 1
        jne     jx_rm
        mov     r10b, 0x29
        jmp     jx_rm

; mov r64, imm64    r9 = 寄存器, rdx = 立即数
jx_imm64:
        call    jx_rexb
        mov     r8d, r9d
        and     r8d, 7
        add     r8d, 0xB8
        call    je_b
        mov     r8, rdx
        jmp     je_q

; inc / dec r64     r9 = 寄存器, r10b = 0/1
jx_incd:
        call    jx_rexb
        mov     r8d, 0xFF
        call    je_b
        mov     r8d, r9d
        and     r8d, 7
        shl     r8d, 3
        mov     eax, r10d
        or      r8d, eax
        or      r8d, 0xC0
        jmp     je_b

; add r64, imm32    r9 = 寄存器, ecx = 立即数
jx_addimm:
        call    jx_rexb
        mov     r8d, 0x81
        call    je_b
        mov     r8d, r9d
        and     r8d, 7
        or      r8d, 0xC0
        call    je_b
        mov     r8d, ecx
        jmp     je_d

; imul r64, r/m64, imm32    r9 = 目标, r11 = 源寄存器, ecx = 立即数
jx_imulimm:
        call    jx_rexrb
        mov     r8d, 0x69
        call    je_b
        mov     r8d, 0xC0
        mov     eax, r9d
        and     eax, 7
        shl     eax, 3
        or      r8d, eax
        mov     eax, r11d
        and     eax, 7
        or      r8d, eax
        call    je_b
        mov     r8d, ecx
        jmp     je_d

; imul r64, r64     r9 = 目标, r11 = 源
jx_imulrr:
        call    jx_rexrb
        mov     r8d, 0x0F
        call    je_b
        mov     r8d, 0xAF
        call    je_b
        mov     r8d, 0xC0
        mov     eax, r9d
        and     eax, 7
        shl     eax, 3
        or      r8d, eax
        mov     eax, r11d
        and     eax, 7
        or      r8d, eax
        jmp     je_b

; imul r64, [rdi+disp]    r9 = 目标, ecx = 位移
jx_imulrm:
        call    jx_rexr
        mov     r8d, 0x0F
        call    je_b
        mov     r8d, 0xAF
        call    je_b
        mov     r8d, r9d
        and     r8d, 7
        shl     r8d, 3
        or      r8d, 0x87
        call    je_b
        mov     r8d, ecx
        jmp    je_d

; mov [rsi], r64    r9 = 源寄存器
jx_movsi:
        call    jx_rexr
        mov     r8d, 0x89
        call    je_b
        mov     r8d, r9d
        and     r8d, 7
        shl     r8d, 3
        or      r8d, 0x06
        jmp     je_b

;---------------------------------------------------------------------
;  rax 与槽之间搬运（madd/maddi 用）
;---------------------------------------------------------------------
; mov rax, <slot>；rcx = 槽号
jx_load_rax:
        call    jx_opnd
        test    rax, rax
        jz      .m
        mov     r9, 0                   ; reg 字段 = rax（目的地）
        mov     r11, rdx                ; rm 字段 = 源槽所在寄存器
        mov     r10b, 0x8B              ; mov rax, Rslot
        jmp     jx_rr
.m:     xor     r9, r9
        mov     ecx, edx
        mov     r10b, 0x8B
        jmp     jx_rm

; add <slot>, rax / sub /（乘由调用方先算好）；rcx = 槽号, r15 = 0 加 / 1 减
jx_add_rax:
        call    jx_opnd
        test    rax, rax
        jz      .m
        mov     r11, rdx                ; rm = 目标槽寄存器
        mov     r9, 0                   ; reg = rax
        mov     r10b, 0x01              ; add r/m64, r64 -> add Rt, rax
        cmp     r15, 1
        jne     jx_rr
        mov     r10b, 0x29              ; sub r/m64, r64
        jmp     jx_rr
.m:     xor     r9, r9
        mov     ecx, edx
        mov     r10b, 0x01              ; add [rdi+d], rax
        cmp     r15, 1
        jne     jx_rm
        mov     r10b, 0x29
        jmp     jx_rm

; 登记回填：rcx = rel32 偏移，rdx = 目标格号
je_fixadd:
        mov     rax, [g_jit_nfix]
        cmp     rax, JIT_MAXLOOP*2
        jae     .o
        mov     r9, rax
        shl     r9, 3
        mov     [g_jit_fixoff+r9], rcx
        mov     [g_jit_fixtgt+r9], rdx
        inc     qword [g_jit_nfix]
.o:     ret

; jmp rel32；rcx = 目标格号
je_jmp:
        push    rcx
        mov     r8d, 0xE9
        call    je_b
        pop     rcx
        push    rcx
        mov     rax, [g_jit_cur]
        sub     rax, [g_jit_base]
        mov     rcx, rax
        pop     rdx
        call    je_fixadd
        xor     r8d, r8d
        jmp     je_d

; 目标格在编译区间内？rcx = 目标，rax = 1/0（不破坏 rcx）
jx_inrange:
        xor     eax, eax
        cmp     rcx, [g_jit_start]
        jb      .o
        cmp     rcx, [g_jit_end]
        jae     .o
        mov     eax, 1
.o:     ret

; 条件跳转跳过紧随其后的退出块（块长由 jx_jcc_fix 回填）
jx_jcc_over:
        mov     [g_jit_t3], r8
        mov     r8d, 0x0F
        call    je_b
        mov     r8, [g_jit_t3]
        call    je_b
        mov     rax, [g_jit_cur]
        mov     [g_jit_t1], rax
        xor     r8d, r8d
        call    je_d
        ret

jx_jcc_fix:
        mov     rax, [g_jit_cur]
        mov     rcx, [g_jit_t1]
        lea     rdx, [rcx+4]
        sub     rax, rdx
        mov     [rcx], eax
        ret

; 退出原生代码，交回解释器从 rcx 格接着跑（先结算步数）
;
; 编译区间只覆盖热循环本身，循环外的格子不在机器码里。旧做法遇到这种
; 目标就整段放弃编译；现在改成把目标格号写进 S_JTGT 后正常退出，
; 由驱动方（vylog_hl）接着用解释器跑那一格。
; 前向 jmp 占位（rel32），位置记在 g_jit_t4
jx_jmpf:
        mov     r8d, 0xE9
        call    je_b
        mov     rax, [g_jit_cur]
        mov     [g_jit_t4], rax
        xor     r8d, r8d
        jmp    je_d

; 回填 g_jit_t4 处的前向 jmp 到当前
jx_jmpf_fix:
        mov     rax, [g_jit_cur]
        mov     rcx, [g_jit_t4]
        lea     rdx, [rcx+4]
        sub     rax, rdx
        mov     [rcx], eax
        ret

; movq xmm0, rax / movq rax, xmm0
jx_xmm_save:
        mov     r8d, 0x66
        call    je_b
        mov     r8d, 0x48
        call    je_b
        mov     r8d, 0x0F
        call    je_b
        mov     r8d, 0x6E
        call    je_b
        mov     r8d, 0xC0
        jmp     je_b
jx_xmm_load:
        mov     r8d, 0x66
        call    je_b
        mov     r8d, 0x48
        call    je_b
        mov     r8d, 0x0F
        call    je_b
        mov     r8d, 0x7E
        call    je_b
        mov     r8d, 0xC0
        jmp     je_b

je_exit:
        call    jx_flush
        mov     r8d, 0x48               ; mov qword [rdi+S_JTGT*8], imm32
        call    je_b
        mov     r8d, 0xC7
        call    je_b
        mov     r8d, 0x87
        call    je_b
        mov     r8d, S_JTGT*8
        call    je_d
        mov     r8d, ecx
        call    je_d
        mov     rcx, JIT_SENT
        jmp     je_jmp

; 条件跳转到 rcx 格；目标在区间内就编 jcc，在区间外就编成
; 「j!cc 跳过 ; 写 S_JTGT ; 退场」，即把循环出口交给解释器接力。
;   in: rcx = 目标格号, r8 = 条件码
jx_cond_to:
        mov     [g_jit_t0], rcx
        mov     [g_jit_t2], r8
        call    jx_inrange
        test    rax, rax
        jz      .out
        mov     rcx, [g_jit_t0]
        mov     r8, [g_jit_t2]
        jmp     je_jcc
.out:   mov     r8, [g_jit_t2]
        xor     r8, 1                   ; 取反：条件不成立时跳过退场块
        call    jx_jcc_over
        mov     rcx, [g_jit_t0]
        call    je_exit
        jmp     jx_jcc_fix

; 无条件跳转到 rcx 格；区间外则退场
jx_uncond_to:
        mov     [g_jit_t0], rcx
        call    jx_inrange
        test    rax, rax
        jz      .out
        mov     rcx, [g_jit_t0]
        jmp     je_jmp
.out:   mov     rcx, [g_jit_t0]
        jmp     je_exit

; jcc rel32；rcx = 目标格号，r8b = 条件码
je_jcc:
        push    rcx
        push    r8
        mov     r8d, 0x0F
        call    je_b
        pop     r8
        mov     [g_jit_t0], r8
        call    je_b
        pop     rcx
        push    rcx
        mov     rax, [g_jit_cur]
        sub     rax, [g_jit_base]
        mov     rcx, rax
        pop     rdx
        call    je_fixadd
        xor     r8d, r8d
        jmp     je_d

v_jit_fail:
        mov     [g_jit_why], rcx
        mov     qword [g_jit_ok], 0
        xor     eax, eax
        ret

;---------------------------------------------------------------------
;  有没有回边（跳转目标 <= 自己）
;
;  gen14 / diff1 / search 的热循环回边全是条件跳转（lt 真分支回块首），
;  只看 jmp 会全部漏掉——那三个用例正是最需要加速的。
;---------------------------------------------------------------------
v_jit_hasloop:
        push    rbx
        push    r12
        mov     rbx, [g_state+G_CELLS]
        mov     r12, [g_jit_end]
        mov     rcx, [g_jit_start]
.l:     cmp     rcx, r12
        jae     .no
        mov     rax, rcx
        shl     rax, 6
        add     rax, rbx
        mov     rdx, [rax+C_OP]
        cmp     rdx, OP_JMP
        jne     .trycond
        mov     rdx, [rax+C_NEXT]
        cmp     rdx, rcx
        jbe     .yes
        jmp     .nx
.trycond:
        cmp     rdx, OP_LT
        je      .cond
        cmp     rdx, OP_JZ
        je      .cond
        cmp     rdx, OP_JNZ
        jne     .nx
.cond:  mov     rdx, [rax+C_TTRUE]
        cmp     rdx, rcx
        jbe     .yes
        mov     rdx, [rax+C_TFALSE]
        cmp     rdx, rcx
        jbe     .yes
.nx:    inc     rcx
        jmp     .l
.no:    xor     eax, eax
        jmp     .o
.yes:   mov     eax, 1
.o:     pop     r12
        pop     rbx
        ret

v_alloc_rw:
        sub     rsp, 0x28
        mov     rdx, rcx
        xor     ecx, ecx
        mov     r8d, 3000h
        mov     r9d, 4
        call    [k_VirtualAlloc]
        add     rsp, 0x28
        ret

;---------------------------------------------------------------------
;  槽 -> 操作数描述
;   in: rcx = 槽号
;   out: rax = 1 寄存器 / 0 内存；rdx = 寄存器号 或 位移
;---------------------------------------------------------------------
jx_opnd:
        mov     rax, [g_jit_map+rcx*8]
        cmp     rax, -1
        je      .mem
        mov     rdx, rax
        mov     eax, 1
        ret
.mem:   mov     rdx, rcx
        shl     rdx, 3
        xor     eax, eax
        ret

;---------------------------------------------------------------------
;  步数按基本块结算
;
;  逐格 inc r9 是一条严格串行的依赖链：每格至少 1 周期，四个格子的
;  循环体就被钉死在 4 周期上，再快的运算也白搭。改成「一块一加」后
;  这条链每块只走一次，格子之间可以重叠执行。
;
;  不变量：pend 记录「自上次结算以来发了多少格」，任何跳转指令、
;  halt、尾声之前必须结算，因为它们是块的出口。
;---------------------------------------------------------------------
jx_bump:
        inc     qword [g_jit_pend]
        ret

; add r9, pend   （49 83 C1 ib）
jx_flush:
        mov     r11, [g_jit_pend]
        test    r11, r11
        jz      .o
        mov     qword [g_jit_pend], 0
        mov     r8d, 0x49
        call    je_b
        mov     r8d, 0x83
        call    je_b
        mov     r8d, 0xC1
        call    je_b
        mov     r8d, r11d
        jmp     je_b
.o:     ret

; 回边预算闸：cmp r9, budget ; jae 尾声
jx_gate:
        mov     r8d, 0x49
        call    je_b
        mov     r8d, 0x81
        call    je_b
        mov     r8d, 0xF9
        call    je_b
        mov     r8d, dword [g_jit_budget]
        call    je_d
        mov     rcx, JIT_SENT
        mov     r8d, 0x83
        jmp     je_jcc

;---------------------------------------------------------------------
;  二元累加：A = A op B
;   in: rcx = A 槽, rdx = B 槽, r15 = 0(加) / 1(减) / 2(乘)
;---------------------------------------------------------------------
jx_acc: mov     [g_jit_sa], rcx
        mov     [g_jit_sb], rdx
        call    jx_opnd                 ; A
        mov     [g_jit_ais], rax
        mov     [g_jit_aval], rdx
        mov     rcx, [g_jit_sb]
        call    jx_opnd                 ; B
        mov     [g_jit_bis], rax
        mov     [g_jit_bval], rdx

        cmp     qword [g_jit_ais], 0
        jne     .areg
        ; A 在内存：rax = [A]，运算，再存回
        xor     r9, r9
        mov     ecx, dword [g_jit_aval]
        mov     r10b, 0x8B
        call    jx_rm
        mov     r9, 0
        call    .doop
        xor     r9, r9
        mov     ecx, dword [g_jit_aval]
        mov     r10b, 0x01              ; add [A], rax
        cmp     r15, 2
        je      .st2
        mov     r10b, 0x29              ; sub [A], rax
        cmp     r15, 1
        je      .st2
        mov     r10b, 0x01
.st2:   call    jx_rm
        ret
.areg:  mov     r9, [g_jit_aval]
        call    .doop
        ret

.doop:  cmp     r15, 2
        je      .im
        mov     r10b, 0x03              ; add
        cmp     r15, 1
        jne     .g1
        mov     r10b, 0x2B              ; sub
.g1:    cmp     qword [g_jit_bis], 0
        je      .g2
        mov     r11, [g_jit_bval]
        call    jx_rr
        ret
.g2:    mov     ecx, dword [g_jit_bval]
        call    jx_rm
        ret
.im:    cmp     qword [g_jit_bis], 0
        je      .im2
        mov     r11, [g_jit_bval]
        call    jx_imulrr
        ret
.im2:   mov     ecx, dword [g_jit_bval]
        call    jx_imulrm
        ret

; mov <reg>, <slot>   rcx = 槽号, r9 = 目标寄存器
jx_gslot:
        mov     [g_jit_t0], r9
        call    jx_opnd
        mov     r9, [g_jit_t0]
        test    rax, rax
        jz      .m
        mov     r11, rdx
        mov     r10b, 0x8B
        jmp     jx_rr
.m:     mov     ecx, edx
        mov     r10b, 0x8B
        jmp     jx_rm

; mov <slot>, <reg>   rcx = 槽号, r9 = 源寄存器
jx_sslot:
        mov     [g_jit_t0], r9
        call    jx_opnd
        mov     r9, [g_jit_t0]
        test    rax, rax
        jz      .m
        mov     r11, rdx
        mov     r10b, 0x89
        jmp     jx_rr
.m:     mov     ecx, edx
        mov     r10b, 0x89
        jmp     jx_rm

; mov rcx, imm32；ecx = 立即数
jx_ecx_imm:
        mov     r8d, 0xB9
        call    je_b
        mov     r8d, ecx
        jmp     je_d

; and rcx, r12   （4D 21 E1）
jx_maskrcx:
        mov     r8d, 0x4D
        call    je_b
        mov     r8d, 0x21
        call    je_b
        mov     r8d, 0xE1
        jmp     je_b

; mov rax, [r14+rcx*8]   （49 8B 04 CE）
jx_memload:
        mov     r8d, 0x49
        call    je_b
        mov     r8d, 0x8B
        call    je_b
        mov     r8d, 0x04
        call    je_b
        mov     r8d, 0xCE
        jmp     je_b

; mov [r14+rcx*8], rax   （49 89 04 CE）
jx_memstore:
        mov     r8d, 0x49
        call    je_b
        mov     r8d, 0x89
        call    je_b
        mov     r8d, 0x04
        call    je_b
        mov     r8d, 0xCE
        jmp     je_b

; mov rdx, imm64
jx_rdx_imm:
        mov     r8d, 0x48
        call    je_b
        mov     r8d, 0xBA
        call    je_b
        mov     r8, rcx
        jmp    je_q

; mov [r14+rcx*8], rdx   （49 89 14 CE）
jx_memstore_rdx:
        mov     r8d, 0x49
        call    je_b
        mov     r8d, 0x89
        call    je_b
        mov     r8d, 0x14
        call    je_b
        mov     r8d, 0xCE
        jmp    je_b

;=====================================================================
;  编译：逐格发码。一格一段，跳转用格号定位，最后统一回填。
;  -> rax = 1 成功 / 0 失败
;=====================================================================
v_jit_compile:
        push    rbx
        push    rbp
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x28

        ; 编译区间默认是整张静态表；调用方（运行期生成区的热循环）
        ; 可以预先设置 g_jit_start / g_jit_end 只编译那一段。
        cmp     qword [g_jit_end], 0
        jne     .rngok
        mov     rax, [g_hl_n]
        mov     [g_jit_end], rax
.rngok:
        mov     qword [g_jit_ok], 0
        mov     qword [g_jit_why], 0
        mov     qword [g_jit_nfix], 0
        mov     qword [g_jit_pend], 0
        mov     qword [g_jit_ndead], 0
        mov     qword [g_jit_cand], 0
        mov     qword [g_jit_cand2], 0
        mov     qword [g_jit_traced], 0
        mov     qword [g_jit_rej1], 0
        mov     qword [g_jit_rej2], 0
        mov     qword [g_jit_budget], 2000000000

        call    v_jit_hasloop
        test    rax, rax
        jz      .why1

        mov     rax, [g_jit_end]
        sub     rax, [g_jit_start]      ; 编译区间长度
        cmp     rax, JIT_MAXLOOP
        jbe     .cok
        mov     rcx, 6
        call    v_jit_fail
        jmp     .out
.cok:   call    v_jit_mark
        ; 块内死存储消除（DSE）写过一版，实测在所有用例上消掉 0 格：
        ; 编译器生成的「搬运用临时槽」几乎都紧挨着条件跳转落点，
        ; 保守规则一遇到落点就必须放弃；放宽到允许跨落点则需要支配分析。
        ; 所以这里不装 DSE，宁可少消，不可错消。
        ; call    v_jit_dce
        ;  ^ 仍停用：跨跳转落点消格不安全。被消掉的 ldi 不再写槽，
        ;    从落点进入的路径会读到旧值（core.vy 因此算错）。
        ;    那需要支配分析。
        mov     rax, [g_jit_code]
        test    rax, rax
        jnz     .havepg
        mov     rcx, JIT_MAXCODE
        call    v_alloc_rw
        test    rax, rax
        jz      .why5
        mov     [g_jit_code], rax
.havepg:
        mov     rbp, [g_jit_code]
        mov     [g_jit_cur], rbp
        mov     [g_jit_base], rbp

        ; ---- 分配寄存器：按使用频次挑最热的 9 个槽 ----
        call    v_jit_alloc

        ; ---- 序言 ----
        mov     [g_jit_cur], rbp
        mov     r8d, 0x48               ; mov rdi, rcx
        call    je_b
        mov     r8d, 0x89
        call    je_b
        mov     r8d, 0xCF
        call    je_b
        mov     r8d, 0x48               ; mov rsi, rdx
        call    je_b
        mov     r8d, 0x89
        call    je_b
        mov     r8d, 0xD6
        call    je_b
        mov     r8d, 0x45               ; xor r9d, r9d
        call    je_b
        mov     r8d, 0x31
        call    je_b
        mov     r8d, 0xC9
        call    je_b
        ; 载入钉在寄存器上的槽（入口处它们可能非零）
        xor     r13, r13
.pre:   cmp     r13, JIT_NSLOT
        jae     .pred
        mov     r9, [g_jit_map+r13*8]
        cmp     r9, -1
        je      .pren
        mov     r10b, 0x8B
        mov     rcx, r13
        shl     rcx, 3
        call    jx_rm
.pren:  inc     r13
        jmp     .pre
.pred:
        ; mov r14, <g_scratch>   —— 程序内存基址
        mov     r8d, 0x49
        call    je_b
        mov     r8d, 0xBE               ; mov r14, imm64
        call    je_b
        mov     r8, [g_scratch]
        call    je_q
        ; mov r12, SCRATCH_W-1   —— 环形下标掩码
        mov     r8d, 0x49
        call    je_b
        mov     r8d, 0xBC               ; mov r12, imm64
        call    je_b
        mov     r8, SCRATCH_W-1
        call    je_q
        mov     rcx, [g_jit_start]
        call    jx_flush
        call    je_jmp

        ; ---- 逐格 ----
        mov     r13, [g_jit_start]
.cell:  cmp     r13, [g_jit_end]
        jae     .celld
        mov     rax, [g_jit_cur]
        sub     rax, rbp
        mov     [g_jit_off+r13*8], rax

        ; 跳转落点：从别处进来的入口，常量状态必须清空
        call    v_is_target
        test    rax, rax
        jz      .knc
        call    v_kclear
.knc:
        ; 被消除的 ldi：整格不发，但它仍然是一次「执行」（步数要算）
        cmp     qword [g_jit_dead+r13*8], 0
        je      .kb
        ; 这条 ldi 不发码，但它的常量要登记，下一格才能用立即数比较
        mov     rcx, [r14+0]           ; 占位，r14 尚未指向本格
        mov     rax, r13
        shl     rax, 6
        add     rax, [g_state+G_CELLS]
        mov     rcx, [rax+C_A]
        mov     rdx, [rax+C_B]
        call    v_kset
        call    jx_bump
        inc     r13
        jmp     .cell
.kb:    call    jx_bump

        mov     r14, r13
        shl     r14, 6
        add     r14, [g_state+G_CELLS]

        ; 本格若写槽 A，先把 A 的常量状态作废。否则像
        ;   ldi 11, 0 / ldax 11, 2 / lt 10, 11
        ; 这种序列会把格 11 的「0」当成仍然是常量，把比较编成
        ; cmp r10, 0。ldi 自己随后会重新登记，所以这里一律作废。
        call    v_kill_a

        mov     rax, [r14+C_OP]
        mov     [g_jit_badcell], r13
        mov     [g_jit_badop], rax

        cmp     rax, OP_NOP
        je      .plain
        cmp     rax, OP_HALT
        je      .c_halt
        cmp     rax, OP_LDI
        je      .c_ldi
        cmp     rax, OP_MOV
        je      .c_mov
        cmp     rax, OP_ADD
        je      .c_add
        cmp     rax, OP_SUB
        je      .c_sub
        cmp     rax, OP_MUL
        je      .c_mul
        cmp     rax, OP_ADDI
        je      .c_addi
        cmp     rax, OP_MULI
        je      .c_muli
        cmp     rax, OP_INC
        je      .c_inc
        cmp     rax, OP_DEC
        je      .c_dec
        cmp     rax, OP_OUT
        je      .c_out
        cmp     rax, OP_JMP
        je      .c_jmp
        cmp     rax, OP_JZ
        je      .c_jz
        cmp     rax, OP_JNZ
        je      .c_jnz
        cmp     rax, OP_LT
        je      .c_lt
        cmp     rax, OP_MADD
        je      .c_madd
        cmp     rax, OP_MADDI
        je      .c_maddi
        cmp     rax, OP_LDIN
        je      .why2
        cmp     rax, OP_LDIW
        je      .c_ldiw
        cmp     rax, OP_LDW
        je      .c_ldw
        cmp     rax, OP_STW
        je      .c_stw
        cmp     rax, OP_LDA
        je      .c_lda
        cmp     rax, OP_STA
        je      .c_sta
        cmp     rax, OP_LDAX
        je      .c_ldax
        cmp     rax, OP_STAX
        je      .c_stax
        cmp     rax, OP_DIV
        je      .c_div
        cmp     rax, OP_MOD
        je      .c_mod
        cmp     rax, OP_MODI
        je      .c_modi
        cmp     rax, OP_JMPI
        je      .c_jmpi
        jmp     .why2

;----------------- 落到下一格 / 跳转
.plain: mov     rcx, [r14+C_NEXT]
        lea     rax, [r13+1]
        cmp     rcx, rax
        je      .nextc
        call    jx_inrange
        test    rax, rax
        jz      .pexit                  ; 下一格在区间外：直接交回解释器
        mov     rcx, [r14+C_NEXT]
        cmp     rcx, r13
        ja      .jfw
        call    jx_flush
        call    jx_gate
        mov     rcx, [r14+C_NEXT]
        call    je_jmp
        inc     r13
        jmp     .cell
.pexit: mov     rcx, [r14+C_NEXT]
        call    je_exit
        inc     r13
        jmp     .cell
.jfw:           mov     rcx, [r14+C_NEXT]
        call    jx_flush
        call    je_jmp
        inc     r13
        jmp     .cell
.nextc: lea     rcx, [r13+1]
        cmp     qword [g_jit_target+rcx*8], 0
        je      .nc2
        call    jx_flush                ; 下一格是落点：本块到此为止
.nc2:   inc     r13
        jmp     .cell
.celld: jmp     .epi

;----------------- nop
;----------------- ldi A, imm
.c_ldi: mov     rcx, [r14+C_A]
        mov     rdx, [r14+C_B]
        call    v_kset                ; 登记常量（后续格子可以直接用立即数）
        call    jx_opnd
        test    rax, rax
        jz      .ldi_mem
        mov     r9, rdx
        mov     rdx, [r14+C_B]
        call    jx_imm64
        jmp     .plain
.ldi_mem:
        mov     [g_jit_aval], rdx
        xor     r9, r9
        mov     rdx, [r14+C_B]
        call    jx_imm64
        xor     r9, r9
        mov     ecx, dword [g_jit_aval]
        mov     r10b, 0x89
        call    jx_rm
        jmp     .plain

;----------------- mov A, B
.c_mov: mov     rcx, [r14+C_A]
        call    jx_opnd
        mov     [g_jit_ais], rax
        mov     [g_jit_aval], rdx
        mov     rcx, [r14+C_B]
        call    jx_opnd
        mov     [g_jit_bis], rax
        mov     [g_jit_bval], rdx
        cmp     qword [g_jit_ais], 0
        je      .mov_amem
        cmp     qword [g_jit_bis], 0
        je      .mov_ab
        ; dst=reg, src=reg：mov dst, src
        mov     r9, [g_jit_aval]
        mov     r11, [g_jit_bval]
        mov     r10b, 0x8B
        call    jx_rr
        jmp     .plain
.mov_ab:
        mov     r9, [g_jit_aval]
        mov     ecx, dword [g_jit_bval]
        mov     r10b, 0x8B
        call    jx_rm
        jmp     .plain
.mov_amem:
        cmp     qword [g_jit_bis], 0
        je      .mov_mm
        mov     r9, [g_jit_bval]
        mov     ecx, dword [g_jit_aval]
        mov     r10b, 0x89
        call    jx_rm
        jmp     .plain
.mov_mm:
        xor     r9, r9
        mov     ecx, dword [g_jit_bval]
        mov     r10b, 0x8B
        call    jx_rm
        xor     r9, r9
        mov     ecx, dword [g_jit_aval]
        mov     r10b, 0x89
        call    jx_rm
        jmp     .plain

;----------------- A = A op B
.c_add: xor     r15, r15
        jmp     .bin
.c_sub: mov     r15, 1
        jmp     .bin
.c_mul: mov     r15, 2
.bin:   mov     rcx, [r14+C_A]
        mov     rdx, [r14+C_B]
        call    jx_acc
        jmp     .plain

;----------------- addi A, imm32
.c_addi:
        mov     rdx, [r14+C_B]
        movsxd  rax, edx
        cmp     rax, rdx
        jne     .why4
        mov     rcx, [r14+C_A]
        call    jx_opnd
        test    rax, rax
        jz      .addi_mem
        mov     r9, rdx
        mov     ecx, dword [r14+C_B]
        call    jx_addimm
        jmp     .plain
.addi_mem:
        mov     [g_jit_aval], rdx
        xor     r9, r9
        mov     ecx, dword [g_jit_aval]
        mov     r10b, 0x8B
        call    jx_rm
        xor     r9, r9
        mov     ecx, dword [r14+C_B]
        call    jx_addimm
        xor     r9, r9
        mov     ecx, dword [g_jit_aval]
        mov     r10b, 0x89
        call    jx_rm
        jmp     .plain

;----------------- muli A, imm32
.c_muli:
        mov     rdx, [r14+C_B]
        movsxd  rax, edx
        cmp     rax, rdx
        jne     .why4
        mov     rcx, [r14+C_A]
        call    jx_opnd
        test    rax, rax
        jz      .muli_mem
        mov     r9, rdx
        mov     r11, rdx
        mov     ecx, dword [r14+C_B]
        call    jx_imulimm
        jmp     .plain
.muli_mem:
        mov     [g_jit_aval], rdx
        xor     r9, r9
        mov     ecx, dword [g_jit_aval]
        mov     r10b, 0x8B
        call    jx_rm
        xor     r9, r9
        xor     r11, r11
        mov     ecx, dword [r14+C_B]
        call    jx_imulimm
        xor     r9, r9
        mov     ecx, dword [g_jit_aval]
        mov     r10b, 0x89
        call    jx_rm
        jmp     .plain

;----------------- inc / dec A
.c_inc: xor     r15, r15
        jmp     .idec
.c_dec: mov     r15, 1
.idec:  mov     rcx, [r14+C_A]
        call    jx_opnd
        test    rax, rax
        jz      .idec_mem
        mov     r9, rdx
        mov     r10, r15
        call    jx_incd
        jmp     .plain
.idec_mem:
        mov     r9, r15                 ; modrm.reg = /0 inc  /1 dec
        mov     ecx, edx
        mov     r10b, 0xFF
        call    jx_rm
        jmp     .plain

;----------------- out A
.c_out: mov     rcx, [r14+C_A]
        call    jx_opnd
        test    rax, rax
        jz      .out_mem
        mov     r9, rdx
        call    jx_movsi
        jmp     .out_adv
.out_mem:
        xor     r9, r9
        mov     ecx, edx
        mov     r10b, 0x8B
        call    jx_rm
        call    jx_movsi
.out_adv:
        mov     r8d, 0x48               ; add rsi, 8
        call    je_b
        mov     r8d, 0x83
        call    je_b
        mov     r8d, 0xC6
        call    je_b
        mov     r8d, 8
        call    je_b
        jmp     .plain

;----------------- jmp
.c_jmp: mov     rcx, [r14+C_NEXT]
        cmp     rcx, r13
        ja      .cj2
        call    jx_flush
        call    jx_gate
        mov     rcx, [r14+C_NEXT]
        call    jx_uncond_to
        inc     r13
        jmp     .cell
.cj2:           mov     rcx, [r14+C_NEXT]
        call    jx_flush
        call    jx_uncond_to
        inc     r13
        jmp     .cell

;----------------- 条件跳转：cmp A,B ; jcc T ; jmp F
;
; 分支目标可能落在编译区间之外（热循环的出口）。旧做法是一律整段放弃，
; 于是 diff1/diff2 这种「内核在生成区、出口在静态区」的程序永远编不了。
; 现在区间外的目标编成「写 S_JTGT + 退场」，由驱动方接着解释。
.c_jz:  mov     r15, 0x84
        jmp     .cc
.c_jnz: mov     r15, 0x85
        jmp     .cc
.c_lt:  mov     r15, 0x82
.cc:    mov     [g_jit_cc], r15
        call    jx_flush                ; 必须在 cmp 之前：add r9 会改标志位
        mov     rcx, [r14+C_A]
        call    jx_opnd
        mov     [g_jit_ais], rax
        mov     [g_jit_aval], rdx
        mov     rcx, [r14+C_B]
        mov     [g_jit_sb], rcx
        call    jx_opnd
        mov     [g_jit_bis], rax
        mov     [g_jit_bval], rdx
        cmp     qword [g_jit_ais], 0
        jne     .cc_areg
        xor     r9, r9
        mov     ecx, dword [g_jit_aval]
        mov     r10b, 0x8B
        call    jx_rm
        mov     r9, 0
        jmp     .cc_cmp
.cc_areg:
        mov     r9, [g_jit_aval]
.cc_cmp:
        ; 语义是 A < B。若 B 是块内已知常量，cmp 直接吃立即数。
        ; 注意方向：lt/jz/jnz 的条件码是 A 与 B 比较得出的，换成
        ; A vs imm 后方向不变，可以照用。
        mov     rcx, [g_jit_sb]
        call    v_kget
        test    rax, rax
        jz      .cc_notk
        mov     rdx, [g_jit_kval+rcx*8]   ; rcx 未被破坏，仍是 B 槽号
        movsxd  rax, edx
        cmp     rax, rdx
        jne     .cc_notk                  ; 超出 imm32，退回寄存器比较
        ; A 槽若是内存（不在寄存器池里），值不在任何寄存器中，必须
        ; 编成 cmp qword [rdi+slot*8], imm32；若是寄存器则 cmp r64, imm32。
        cmp     qword [g_jit_ais], 0
        je      .cc_kamem
        mov     r9, [g_jit_aval]
        mov     r8d, r9d                 ; cmp r64, imm32
        shr     r8d, 3
        and     r8d, 1
        or      r8d, 0x48                ; REX.W | REX.B
        call    je_b
        mov     r8d, 0x81
        call    je_b
        mov     r8d, 0xF8
        mov     eax, r9d
        and     eax, 7
        or      r8d, eax
        call    je_b
        mov     r8d, dword [g_jit_kval+rcx*8]
        call    je_d
        jmp     .cc_t
.cc_kamem:
        ; cmp qword [rdi+disp32], imm32  ->  48 81 BF disp32 imm32
        mov     r8d, 0x48
        call    je_b
        mov     r8d, 0x81
        call    je_b
        mov     r8d, 0xBF
        call    je_b
        mov     r8d, dword [g_jit_aval]
        call    je_d
        mov     r8d, dword [g_jit_kval+rcx*8]
        call    je_d
        jmp     .cc_t
.cc_notk:
        cmp     qword [g_jit_bis], 0
        jne     .cc_br
        mov     ecx, dword [g_jit_bval]
        mov     r10b, 0x3B
        call    jx_rm
        jmp     .cc_t
.cc_br: mov     r11, [g_jit_bval]
        mov     r10b, 0x3B
        call    jx_rr
.cc_t:  mov     rcx, [r14+C_TTRUE]
        ; if 的典型形状：真分支就是下一格
        ;   lt a,K -> T=下一格  F=跳过
        ; 这时 jcc T 跳到紧邻的下一格是白跳。改成一条反向条件跳转
        ;   j!cc F
        ; 一条分支代替两条，且走通分支时是完全顺序的直线。
        lea     rax, [r13+1]
        cmp     rcx, rax
        jne     .cc_t2
        mov     rdx, [r14+C_TFALSE]
        cmp     rdx, rax
        je      .cc_t2                  ; 两分支同格：没有可省的
        mov     r8, [g_jit_cc]
        xor     r8, 1                   ; jl<->jge, je<->jne
        mov     rcx, rdx
        call    jx_cond_to
        inc     r13
        jmp     .cell
.cc_t2: mov     r8, [g_jit_cc]
        call    je_jcc
        mov     rcx, [r14+C_TFALSE]
        call    jx_uncond_to
        inc     r13
        jmp     .cell

;----------------- madd A, B, C -> A += B*C
.c_madd:
        mov     rcx, [r14+C_B]
        call    jx_load_rax
        mov     rcx, [r14+C_TTRUE]
        call    jx_opnd
        test    rax, rax
        jz      .md_cm
        mov     r11, rdx
        mov     r9, 0
        call    jx_imulrr             ; imul rax, Rc
        jmp     .md_add
.md_cm: mov     r9, 0
        mov     ecx, edx
        call    jx_imulrm
.md_add:
        mov     rcx, [r14+C_A]
        xor     r15, r15
        call    jx_add_rax
        jmp     .plain

;----------------- maddi A, B, imm -> A += B*imm
.c_maddi:
        mov     rdx, [r14+C_TTRUE]
        movsxd  rax, edx
        cmp     rax, rdx
        jne     .why4
        mov     rcx, [r14+C_B]
        call    jx_load_rax
        xor     r9, r9
        xor     r11, r11
        mov     ecx, dword [r14+C_TTRUE]
        call    jx_imulimm
        mov     rcx, [r14+C_A]
        xor     r15, r15
        call    jx_add_rax
        jmp     .plain

;----------------- 内存类：r14 = 基址, r12 = 掩码
; 生成代码只拿 rax / rcx / rdx 当临时寄存器，它们都不在寄存器池里，
; 所以内存类操作码不会和钉住的槽打架。

; ldiw A: mem[A] = imm(B)
.c_ldiw:
        mov     rcx, [r14+C_A]
        mov     r9, 1
        call    jx_gslot                ; mov rcx, A
        call    jx_maskrcx
        mov     rcx, [r14+C_B]
        call    jx_rdx_imm              ; mov rdx, imm
        call    jx_memstore_rdx
        jmp     .plain

; ldw A, B : A = mem[B]
.c_ldw:
        mov     rcx, [r14+C_B]
        mov     r9, 1
        call    jx_gslot                ; mov rcx, B
        call    jx_maskrcx
        call    jx_memload              ; mov rax, [r14+rcx*8]
        mov     rcx, [r14+C_A]
        xor     r9, r9
        call    jx_sslot                ; mov A, rax
        jmp     .plain

; stw A, B : mem[A] = B
.c_stw:
        mov     rcx, [r14+C_B]
        xor     r9, r9
        call    jx_gslot                ; mov rax, B
        mov     rcx, [r14+C_A]
        mov     r9, 1
        call    jx_gslot                ; mov rcx, A
        call    jx_maskrcx
        call    jx_memstore
        jmp     .plain

; lda A, addr : A = mem[addr]（addr 是编译期常数，掩码也编译期算完）
.c_lda:
        mov     rcx, [r14+C_B]
        and     rcx, SCRATCH_W-1
        call    jx_ecx_imm
        call    jx_memload
        mov     rcx, [r14+C_A]
        xor     r9, r9
        call    jx_sslot
        jmp     .plain

; sta A, addr : mem[addr] = A
.c_sta:
        mov     rcx, [r14+C_A]
        xor     r9, r9
        call    jx_gslot                ; mov rax, A
        mov     rcx, [r14+C_B]
        and     rcx, SCRATCH_W-1
        call    jx_ecx_imm
        call    jx_memstore
        jmp     .plain

; ldax A, (base<<32|idx) : A = mem[base + Ridx]
.c_ldax:
        mov     rax, [r14+C_B]
        mov     rcx, rax
        shr     rcx, 32
        and     eax, 0FFFFh
        mov     [g_jit_sb], rcx         ; 基址
        mov     rcx, rax
        mov     r9, 1
        call    jx_gslot                ; mov rcx, Ridx
        mov     r8d, 0x48               ; add rcx, base
        call    je_b
        mov     r8d, 0x81
        call    je_b
        mov     r8d, 0xC1
        call    je_b
        mov     r8d, dword [g_jit_sb]
        call    je_d
        call    jx_maskrcx
        call    jx_memload
        mov     rcx, [r14+C_A]
        xor     r9, r9
        call    jx_sslot
        jmp     .plain

; stax A, (base<<32|idx) : mem[base + Ridx] = A
.c_stax:
        mov     rax, [r14+C_B]
        mov     rcx, rax
        shr     rcx, 32
        and     eax, 0FFFFh
        mov     [g_jit_sb], rcx
        mov     rcx, rax
        mov     r9, 1
        call    jx_gslot                ; mov rcx, Ridx
        mov     r8d, 0x48
        call    je_b
        mov     r8d, 0x81
        call    je_b
        mov     r8d, 0xC1
        call    je_b
        mov     r8d, dword [g_jit_sb]
        call    je_d
        call    jx_maskrcx
        mov     rcx, [r14+C_A]
        xor     r9, r9
        call    jx_gslot                ; mov rax, A（放在最后，避免被 rcx 计算冲掉）
        call    jx_memstore             ; 但 store 源是 rax，已在上一步被覆盖
        jmp     .plain

;----------------- div A, B : A = A / B（除 0 得 0）
; idiv 要求被除数在 rdx:rax，所以先用 rax 装除数，再换进 rcx。
.c_div: mov     r15, 0
        jmp     .dvm
.c_mod: mov     r15, 1
.dvm:   mov     rcx, [r14+C_B]
        xor     r9, r9
        call    jx_gslot                ; mov rax, B
        mov     r8d, 0x48               ; mov rcx, rax（除进 rcx）
        call    je_b
        mov     r8d, 0x89
        call    je_b
        mov     r8d, 0xC1
        call    je_b
        mov     rcx, [r14+C_A]
        xor     r9, r9
        call    jx_gslot                ; mov rax, A
        mov     r8d, 0x48               ; test rcx, rcx
        call    je_b
        mov     r8d, 0x85
        call    je_b
        mov     r8d, 0xC9
        call    je_b
        mov     rcx, [r14+C_A]
        xor     r9, r9
        call    jx_opnd                 ; 除数为 0 时 A 保持不变，直接跳过
        mov     [g_jit_ais], rax
        mov     [g_jit_aval], rdx
        ; jz -> 跳过整段（占位，稍后回填到本格结束）
        mov     r8d, 0x74               ; je rel8
        call    je_b
        mov     r8d, 0x00
        call    je_b
        mov     r8d, 0x48               ; cqo
        call    je_b
        mov     r8d, 0x99
        call    je_b
        mov     r8d, 0x48               ; idiv rcx
        call    je_b
        mov     r8d, 0xF7
        call    je_b
        mov     r8d, 0xF9
        call    je_b
        ; 结果：div 在 rax，mod 在 rdx
        mov     rcx, [r14+C_A]
        test    r15, r15
        jnz     .dvm_mod
        mov     r9, 0
        call    jx_sslot                ; mov A, rax
        jmp     .dvm_done
.dvm_mod:
        mov     r9, 2                   ; rdx
        call    jx_sslot
.dvm_done:
        ; 用一段 nop 占位把 je 的 rel8 跨过去
        mov     r8d, 0x90
        call    je_b
        jmp     .plain

; modi A, imm : A = A mod imm（imm=0 时不变）
;
; 64 位 idiv 要 30+ 周期，biz 里这一条占整轮一半以上。常数除数的余数
; 可以用「乘逆元取高位 - 回乘」算出来，全是 3~4 周期的整数指令：
;     q = mulhi(A, m)      m = floor((2^64-1)/d)+1
;     r = A - q*d
; 逆元只在小被除数下严格精确：误差项 A*e/(d*2^64) 在 A<2^31、d<2^31
; 时上界 2^-33，远小于一个商单位。所以 A 与 d 都 < 2^31 走快速路径，
; 其余退回 idiv。实际负载里慢路径从不执行。
.c_modi:
        mov     rcx, [r14+C_B]
        test    rcx, rcx
        jz      .plain                  ; imm = 0：不变
        cmp     rcx, 1
        je      .modi_one
        mov     [g_jit_sb], rcx
        ; 2 的幂走位与：A mod 2^k 就是 A 的低 k 位，带符号修正即可。
        ; 这比乘逆元还短（省掉一次 64 位 mul 和一次回乘），也是 d 的
        ; 位型 xx..xx10..0 天然分辨得出来的一类。
        ;   非负：A & (d-1)
        ;   负  ：-((-A) & (d-1))   —— 与 idiv 的余数符号规则一致
        ; 写成无分支：mask = A>>63（0 或 -1），abs = (A^mask)-mask，
        ; 取位后 (r^mask)-mask 还原符号。INT64_MIN 也自洽。
        mov     rax, rcx
        dec     rax
        test    rax, rcx
        jnz     .modi_notpow
        mov     [g_jit_kval+0], rax     ; d-1
        mov     rcx, [r14+C_A]
        xor     r9, r9
        call    jx_gslot                ; mov rax, A
        mov     r8d, 0x48               ; mov rdx, rax
        call    je_b
        mov     r8d, 0x89
        call    je_b
        mov     r8d, 0xC2
        call    je_b
        mov     r8d, 0x48               ; sar rdx, 63
        call    je_b
        mov     r8d, 0xC1
        call    je_b
        mov     r8d, 0xFA
        call    je_b
        mov     r8d, 0x3F
        call    je_b
        mov     r8d, 0x48               ; xor rax, rdx
        call    je_b
        mov     r8d, 0x31
        call    je_b
        mov     r8d, 0xD0
        call    je_b
        mov     r8d, 0x48               ; sub rax, rdx
        call    je_b
        mov     r8d, 0x29
        call    je_b
        mov     r8d, 0xD0
        call    je_b
        mov     r8d, 0x48               ; and rax, imm32
        call    je_b
        mov     r8d, 0x25
        call    je_b
        mov     r8d, dword [g_jit_kval+0]
        call    je_d
        mov     r8d, 0x48               ; xor rax, rdx
        call    je_b
        mov     r8d, 0x31
        call    je_b
        mov     r8d, 0xD0
        call    je_b
        mov     r8d, 0x48               ; sub rax, rdx
        call    je_b
        mov     r8d, 0x29
        call    je_b
        mov     r8d, 0xD0
        call    je_b
        mov     rcx, [r14+C_A]
        xor     r9, r9
        call    jx_sslot
        jmp     .plain
.modi_notpow:
        mov     rcx, [r14+C_B]
        mov     rax, rcx
        shr     rax, 31
        jnz     .modi_idiv              ; d >= 2^31：保守
        ; m = floor((2^64-1)/d)+1，编译期算一次
        mov     rax, -1
        xor     edx, edx
        div     rcx
        inc     rax
        mov     [g_jit_kval+0], rax

        mov     rcx, [r14+C_A]
        xor     r9, r9
        call    jx_gslot                ; mov rax, A
        mov     r8d, 0x48               ; mov rdx, rax
        call    je_b
        mov     r8d, 0x89
        call    je_b
        mov     r8d, 0xC2
        call    je_b
        mov     r8d, 0x48               ; shr rdx, 32
        call    je_b
        mov     r8d, 0xC1
        call    je_b
        mov     r8d, 0xEA
        call    je_b
        mov     r8d, 0x20
        call    je_b
        mov     r8d, 0x0F               ; jnz -> 慢路径
        call    je_b
        mov     r8d, 0x85
        call    je_b
        mov     rax, [g_jit_cur]
        mov     [g_jit_t3], rax
        xor     r8d, r8d
        call    je_d

        ; ---- 快速路径（A, d 都是非负且 < 2^31）----
        call    jx_xmm_save             ; 保住 A（mul 毁 rdx:rax）
        mov     r8d, 0x48               ; mov rcx, imm64
        call    je_b
        mov     r8d, 0xB9
        call    je_b
        mov     r8, [g_jit_kval+0]
        call    je_q
        mov     r8d, 0x48               ; mul rcx -> rdx:rax
        call    je_b
        mov     r8d, 0xF7
        call    je_b
        mov     r8d, 0xE1
        call    je_b
        mov     r8d, 0x48               ; imul rdx, rdx, imm32
        call    je_b
        mov     r8d, 0x69
        call    je_b
        mov     r8d, 0xD2
        call    je_b
        mov     r8d, dword [g_jit_sb]
        call    je_d
        call    jx_xmm_load             ; rax = A
        mov     r8d, 0x48               ; sub rax, rdx
        call    je_b
        mov     r8d, 0x29
        call    je_b
        mov     r8d, 0xD0
        call    je_b
        mov     rcx, [r14+C_A]
        xor     r9, r9
        call    jx_sslot
        call    jx_jmpf                 ; 跳过慢路径（末尾回填）

        ; ---- 慢路径：idiv（被除数 >= 2^31 或除数为负）----
        mov     rax, [g_jit_cur]
        mov     rcx, [g_jit_t3]
        lea     rdx, [rcx+4]
        sub     rax, rdx
        mov     [rcx], eax
        ; 除数是编译期常数，但慢路径入口的 rcx 已被 jnz 前的比较毁掉，
        ; 这里必须从 g_jit_sb 重新取。
        mov     ecx, dword [g_jit_sb]
        call    jx_ecx_imm
        mov     rcx, [r14+C_A]
        xor     r9, r9
        call    jx_gslot
        mov     r8d, 0x48               ; cqo
        call    je_b
        mov     r8d, 0x99
        call    je_b
        mov     r8d, 0x48               ; idiv rcx
        call    je_b
        mov     r8d, 0xF7
        call    je_b
        mov     r8d, 0xF9
        call    je_b
        mov     rcx, [r14+C_A]
        mov     r9, 2
        call    jx_sslot
        call    jx_jmpf_fix
        jmp     .plain

; mod imm 且 A 走 idiv 的两条收尾路径
.modi_one:
        xor     r8d, r8d                ; xor eax, eax
        mov     r8d, 0x31
        call    je_b
        mov     r8d, 0xC0
        call    je_b
        mov     rcx, [r14+C_A]
        xor     r9, r9
        call    jx_sslot
        jmp     .plain

.modi_idiv:
        mov     ecx, dword [g_jit_sb]
        call    jx_ecx_imm              ; mov rcx, imm
        mov     rcx, [r14+C_A]
        xor     r9, r9
        call    jx_gslot
        mov     r8d, 0x48               ; cqo
        call    je_b
        mov     r8d, 0x99
        call    je_b
        mov     r8d, 0x48               ; idiv rcx
        call    je_b
        mov     r8d, 0xF7
        call    je_b
        mov     r8d, 0xF9
        call    je_b
        mov     rcx, [r14+C_A]
        mov     r9, 2                   ; rdx（余数）
        call    jx_sslot
        jmp     .plain

;----------------- jmpi A：跳到 A 槽里放着的格号
; 目标格在编译期是未知的（它由运行期的表决定），所以原生代码不试图跳进去，
; 而是把目标格号写进 S_JTGT 后退出（ret 回 v_jit_run）。调用方看到 S_JTGT
; 非 0 就知道该让解释器从那格接着跑。这样 jmpi 不再让整段特化被放弃。
.c_jmpi:
        mov     rcx, [r14+C_A]
        xor     r9, r9                  ; 目标寄存器 = rax
        call    jx_gslot                ; mov rax, A
        mov     r8d, 0x48               ; mov qword [rdi+S_JTGT*8], rax
        call    je_b
        mov     r8d, 0x89
        call    je_b
        mov     r8d, 0x87
        call    je_b
        mov     r8d, S_JTGT*8
        call    je_d
        call    jx_flush
        mov     rcx, JIT_SENT
        call    je_jmp
        inc     r13
        jmp     .cell

;----------------- halt
.c_halt:
        mov     r8d, 0x48               ; mov qword [rdi+S_HALTAT*8], cell
        call    je_b
        mov     r8d, 0xC7
        call    je_b
        mov     r8d, 0x87
        call    je_b
        mov     r8d, S_HALTAT*8
        call    je_d
        mov     r8d, r13d
        call    je_d
        mov     r8d, 0x48               ; mov qword [rdi+S_HALT*8], 1
        call    je_b
        mov     r8d, 0xC7
        call    je_b
        mov     r8d, 0x87
        call    je_b
        mov     r8d, S_HALT*8
        call    je_d
        mov     r8d, 1
        call    je_d
        mov     rcx, JIT_SENT
        call    jx_flush
        call    je_jmp

;=====================================================================
;  尾声
;=====================================================================
.epi:
        call    jx_flush
        mov     rax, [g_jit_cur]
        sub     rax, rbp
        mov     [g_jit_epi], rax
        ; 把钉在寄存器上的槽写回数组
        xor     r13, r13
.epw:   cmp     r13, JIT_NSLOT
        jae     .epwd
        mov     r9, [g_jit_map+r13*8]
        cmp     r9, -1
        je      .epwn
        mov     r10b, 0x89
        mov     rcx, r13
        shl     rcx, 3
        call    jx_rm
.epwn:  inc     r13
        jmp     .epw
.epwd:
        mov     r8d, 0x48               ; mov [rdi+S_OUT*8], rsi
        call    je_b
        mov     r8d, 0x89
        call    je_b
        mov     r8d, 0xB7
        call    je_b
        mov     r8d, S_OUT*8
        call    je_d
        mov     r8d, 0x4C               ; mov rax, r9
        call    je_b
        mov     r8d, 0x89
        call    je_b
        mov     r8d, 0xC8
        call    je_b
        mov     r8d, 0xC3               ; ret
        call    je_b

        ; ---- 回填 ----
        xor     r13, r13
.fx:    cmp     r13, [g_jit_nfix]
        jae     .fxd
        mov     rax, r13
        shl     rax, 3
        mov     rcx, [g_jit_fixoff+rax]
        mov     rdx, [g_jit_fixtgt+rax]
        cmp     rdx, JIT_SENT
        je      .fxe
        cmp     rdx, [g_jit_start]
        jb      .fxbad
        cmp     rdx, [g_jit_end]
        jae     .fxbad
        mov     rax, [g_jit_off+rdx*8]
        jmp     .fxg
.fxbad: mov     [g_jit_badcell], rdx
        jmp     .why2
.fxe:   mov     rax, [g_jit_epi]
.fxg:   lea     r10, [rcx+4]
        sub     rax, r10
        add     rcx, rbp
        mov     [rcx], eax
        inc     r13
        jmp     .fx
.fxd:   mov     rax, [g_jit_cur]
        sub     rax, rbp
        mov     [g_jit_used], rax
        mov     rax, [g_jit_end]
        sub     rax, [g_jit_start]
        mov     [g_jit_ncells], rax

        mov     rcx, rbp
        mov     rdx, rax
        mov     r8d, 0x20
        lea     r9, [g_jit_t0]
        call    [k_VirtualProtect]

        mov     qword [g_jit_ok], 1
        mov     rax, 1
        jmp     .out

.why1:  mov     rcx, 1
        call    v_jit_fail
        jmp     .out
.why2:  mov     rcx, 2
        call    v_jit_fail
        jmp     .out
.why4:  mov     rcx, 4
        call    v_jit_fail
        jmp     .out
.why5:  mov     rcx, 5
        call    v_jit_fail
        jmp     .out
.out:   add     rsp, 0x28
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbp
        pop     rbx
        ret

;---------------------------------------------------------------------
;  基本块内常量传播
;
;  编译器生成的格子表里有大量这种形状：
;
;      ldi 10, 20      ; 常量装进临时槽
;      lt  3, 10       ; 拿它当比较右操作数
;
;  第二条里的 10 在编译期就是已知的 20。把右操作数换成立即数，那条
;  ldi 就变成了死代码，可以整格不发。biz.vy 的 22 个格子里有 6 个
;  这样的搬运（27%），这就是要打的靶子。
;
;  只在基本块内做：跳转落点清空状态，绝不跨块传播。
;---------------------------------------------------------------------
v_kclear:
        xor     rcx, rcx
.l:     mov     qword [g_jit_konst+rcx*8], 0
        inc     rcx
        cmp     rcx, JIT_NSLOT
        jb      .l
        ret

; r13 是当前格号；这一格是不是跳转落点
v_is_target:
        cmp     r13, JIT_MAXLOOP
        jae     .no
        mov     rax, [g_jit_target+r13*8]
        ret
.no:    xor     eax, eax
        ret

; 槽 rcx 若是编译期常量：rax=1, rdx=值；否则 rax=0
v_kget:
        xor     eax, eax
        cmp     rcx, JIT_NSLOT
        jae     .no
        cmp     qword [g_jit_konst+rcx*8], 0
        je      .no
        mov     rdx, [g_jit_kval+rcx*8]
        mov     eax, 1
.no:    ret

; 把槽 rcx 标记为常量 rdx / 或（rdx 传 -1 表示作废）
v_kset:
        cmp     rcx, JIT_NSLOT
        jae     .no
        cmp     rdx, -1
        je      .dead
        mov     qword [g_jit_konst+rcx*8], 1
        mov     [g_jit_kval+rcx*8], rdx
        ret
.dead:  mov     qword [g_jit_konst+rcx*8], 0
.no:    ret

; 本格（r14）若把 A 当目的地，就作废槽 A 的常量状态。
; 需要与 .writes_t 的目的地判定保持一致，但这里不能动 r15。
v_kill_a:
        mov     rdx, [r14+C_OP]
        cmp     rdx, OP_LDI
        je      .ka
        cmp     rdx, OP_MOV
        je      .ka
        cmp     rdx, OP_ADD
        je      .ka
        cmp     rdx, OP_SUB
        je      .ka
        cmp     rdx, OP_MUL
        je      .ka
        cmp     rdx, OP_ADDI
        je      .ka
        cmp     rdx, OP_MULI
        je      .ka
        cmp     rdx, OP_INC
        je      .ka
        cmp     rdx, OP_DEC
        je      .ka
        cmp     rdx, OP_DIV
        je      .ka
        cmp     rdx, OP_MOD
        je      .ka
        cmp     rdx, OP_MODI
        je      .ka
        cmp     rdx, OP_LDW
        je      .ka
        cmp     rdx, OP_LDA
        je      .ka
        cmp     rdx, OP_LDAX
        je      .ka
        cmp     rdx, OP_LDIN
        je      .ka
        cmp     rdx, OP_MADD
        je      .ka
        cmp     rdx, OP_MADDI
        je      .ka
        ret
.ka:    mov     rcx, [r14+C_A]
        cmp     rcx, JIT_NSLOT
        jae     .kano
        mov     qword [g_jit_konst+rcx*8], 0
.kano:  ret

;---------------------------------------------------------------------
;  块内常量传播（把 ldi 消成立即数）
;
;  编译器写出来的格子表长这样：
;
;      ldi 10, 20      ; 常量装进临时槽
;      lt  3, 10       ; 拿它当比较右操作数
;      ...
;      ldi 10, 50      ; 同一个临时槽换个常量
;      lt  3, 10
;
;  槽 10 一共被读五次——所以「只读一次」的判定会全部落空。真正的
;  规则是块内前向传播：从这条 ldi 往下，遇到下一次写 10 之前，所有
;  对 10 的读都可以换成立即数；如果这些读全都能吃立即数，这条 ldi
;  就是死代码。
;
;  遇到跳转落点必须停：别的路径可能从那里进来，那时槽 10 里不是这
;  个常量。
;---------------------------------------------------------------------
v_jit_dce:
        push    rbx
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x20

        mov     r12, [g_hl_n]
        mov     rbx, [g_state+G_CELLS]

        xor     rcx, rcx
.czd:   cmp     rcx, JIT_MAXLOOP
        jae     .czdd
        mov     qword [g_jit_dead+rcx*8], 0
        inc     rcx
        jmp     .czd
.czdd:

        xor     r13, r13
.ds:    cmp     r13, r12
        jae     .dsd
        mov     r14, r13
        shl     r14, 6
        add     r14, rbx
        cmp     qword [r14+C_OP], OP_LDI
        jne     .dnext
        inc     qword [g_jit_cand]
        cmp     qword [g_jit_target+r13*8], 0
        jne     .dnext                  ; 落点不消（别的路径也用它）
        inc     qword [g_jit_cand2]
        mov     rcx, [r14+C_A]          ; T
        cmp     rcx, JIT_NSLOT
        jae     .dnext
        mov     rdx, [r14+C_B]          ; K
        movsxd  rax, edx
        cmp     rax, rdx
        jne     .dnext                  ; 放不进 imm32

        ; 往下扫，直到 ① T 被写 ② 跨落点后又读到 T ③ 走到表尾
        mov     [g_jit_sa], rcx         ; T
        mov     [g_jit_sb], rdx         ; K
        mov     qword [g_jit_crossed], 0
        lea     r15, [r13+1]
.scan:  cmp     r15, r12
        jae     .kill                   ; 扫到表尾都没人重写：可消
        cmp     qword [g_jit_target+r15*8], 0
        je      .sc2
        ; 落点：从这里还可能从别处进来。跨过它之后就不再传播，
        ; 但只要此后没有读 T，这条 ldi 仍然是死代码。
        mov     qword [g_jit_crossed], 1
.sc2:   mov     rax, r15
        shl     rax, 6
        add     rax, rbx
        mov     rcx, [g_jit_sa]
        mov     rdx, [rax+C_OP]
        mov     [g_jit_ccop], rdx       ; 保住操作码：两个 call 都会冲掉 rdx

        ; 这一格会不会写 T？
        call    .writes_t
        test    rax, rax
        jnz     .kill                   ; 被重写：本段结束。中间都能吃立即数 -> 可消
        ; 这一格读 T 吗？读了就必须能吃立即数
        call    .reads_t
        test    rax, rax
        jz      .scannext
        inc     qword [g_jit_traced]
        ; 跨过落点之后才读到 T：不同入口的值可能不同，放弃
        cmp     qword [g_jit_crossed], 0
        jne     .crej
        ; 读 T 的地方：只有 lt/jz/jnz 且 T 在 B 位才接受
        mov     rdx, [g_jit_ccop]
        cmp     rdx, OP_LT
        je      .chkb
        cmp     rdx, OP_JZ
        je      .chkb
        cmp     rdx, OP_JNZ
        je      .chkb
.crej:  inc     qword [g_jit_rej2]
        mov     [g_jit_rejcell], r15
        jmp     .keep                    ; 别的读取形式 —— 放弃
.chkb:  mov     rax, r15
        shl     rax, 6
        add     rax, rbx
        mov     rcx, [g_jit_sa]
        cmp     qword [rax+C_B], rcx
        jne     .keep                   ; T 不在 B 位：放弃
.scannext:
        inc     r15
        jmp     .scan
.kill:  mov     qword [g_jit_dead+r13*8], 1
        inc     qword [g_jit_ndead]
.keep:
.dnext: inc     r13
        jmp     .ds
.dsd:
        add     rsp, 0x20
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        ret

; 空格子 cell@[r15] 是否写槽 [g_jit_sa] -> rax=1/0（只用 rax rcx rdx r11）
.writes_t:
        mov     rax, r15
        shl     rax, 6
        add     rax, rbx
        mov     rdx, [rax+C_OP]
        xor     r11, r11
        cmp     rdx, OP_HALT
        je      .wt_done
        cmp     rdx, OP_JMP
        je      .wt_done
        cmp     rdx, OP_OUT
        je      .wt_done
        cmp     rdx, OP_STW
        je      .wt_done
        cmp     rdx, OP_STA
        je      .wt_done
        cmp     rdx, OP_STAX
        je      .wt_done
        cmp     rdx, OP_EMIT
        je      .wt_done
        cmp     rdx, OP_PATCH
        je      .wt_done
        cmp     rdx, OP_SAVE
        je      .wt_done
        ; 这些操作码的 A 位是「目的地」
        cmp     rdx, OP_LDI
        je      .wt_a
        cmp     rdx, OP_MOV
        je      .wt_a
        cmp     rdx, OP_ADD
        je      .wt_a
        cmp     rdx, OP_SUB
        je      .wt_a
        cmp     rdx, OP_MUL
        je      .wt_a
        cmp     rdx, OP_ADDI
        je      .wt_a
        cmp     rdx, OP_MULI
        je      .wt_a
        cmp     rdx, OP_INC
        je      .wt_a
        cmp     rdx, OP_DEC
        je      .wt_a
        cmp     rdx, OP_DIV
        je      .wt_a
        cmp     rdx, OP_MOD
        je      .wt_a
        cmp     rdx, OP_MODI
        je      .wt_a
        cmp     rdx, OP_LDW
        je      .wt_a
        cmp     rdx, OP_LDA
        je      .wt_a
        cmp     rdx, OP_LDAX
        je      .wt_a
        cmp     rdx, OP_LDIN
        je      .wt_a
        cmp     rdx, OP_MADD
        je      .wt_a
        cmp     rdx, OP_MADDI
        je      .wt_a
        jmp     .wt_done
.wt_a:  mov     rcx, [rax+C_A]
        cmp     rcx, qword [g_jit_sa]
        jne     .wt_done
        mov     r11, 1
.wt_done:
        mov     rax, r11
        ret

; 空格子 cell@[r15] 是否读槽 [g_jit_sa] -> rax=1/0（只用 rax rcx rdx）
.reads_t:
        mov     rax, r15
        shl     rax, 6
        add     rax, rbx
        mov     rdx, [rax+C_OP]
        cmp     rdx, OP_LT
        je      .rt_ab
        cmp     rdx, OP_JZ
        je      .rt_ab
        cmp     rdx, OP_JNZ
        je      .rt_ab
        cmp     rdx, OP_ADD
        je      .rt_ab
        cmp     rdx, OP_SUB
        je      .rt_ab
        cmp     rdx, OP_MUL
        je      .rt_ab
        cmp     rdx, OP_MOV
        je      .rt_b
        cmp     rdx, OP_STW
        je      .rt_b
        cmp     rdx, OP_MADD
        je      .rt_abc
        cmp     rdx, OP_STA
        je      .rt_a
        cmp     rdx, OP_ADDI
        je      .rt_a
        cmp     rdx, OP_MULI
        je      .rt_a
        cmp     rdx, OP_OUT
        je      .rt_a
        cmp     rdx, OP_JMP
        je      .rt_no
        cmp     rdx, OP_HALT
        je      .rt_no
        ; 不认识的操作码一律当作「读」——宁可少消，不可错消
        jmp     .rt_yes
.rt_no: xor     eax, eax
        ret
.rt_ab: mov     rcx, [g_jit_sa]
        cmp     qword [rax+C_A], rcx
        je      .rt_yes
        cmp     qword [rax+C_B], rcx
        je      .rt_yes
        xor     eax, eax
        ret
.rt_a:  mov     rcx, [g_jit_sa]
        cmp     qword [rax+C_A], rcx
        je      .rt_yes
        xor     eax, eax
        ret
.rt_b:  mov     rcx, [g_jit_sa]
        cmp     qword [rax+C_B], rcx
        je      .rt_yes
        xor     eax, eax
        ret
.rt_abc:
        mov     rcx, [g_jit_sa]
        cmp     qword [rax+C_A], rcx
        je      .rt_yes
        cmp     qword [rax+C_B], rcx
        je      .rt_yes
        cmp     qword [rax+C_TTRUE], rcx
        je      .rt_yes
        xor     eax, eax
        ret
.rt_yes:
        mov     eax, 1
        ret

;---------------------------------------------------------------------
;  标记所有跳转落点：这些格可能从别处进来，编译期累计的步数不能在
;  它们内部结算，必须先清零。
;---------------------------------------------------------------------
v_jit_mark:
        push    rbx
        push    r12
        push    r13
        push    r14
        sub     rsp, 0x20

        mov     r12, [g_hl_n]
        xor     r13, r13
.mz:    cmp     r13, JIT_MAXLOOP
        jae     .mzd
        mov     qword [g_jit_target+r13*8], 0
        inc     r13
        jmp     .mz
.mzd:   mov     rbx, [g_state+G_CELLS]
        mov     r13, [g_jit_start]
        ; 编译区间的第一格永远是落点：它是这段代码的唯一入口，
        ; 和「别的格子跳过来」在语义上等价（寄存器状态必须从内存重读）。
        mov     rcx, r13
        call    .set
.ms:    cmp     r13, [g_jit_end]
        jae     .msd
        mov     r14, r13
        shl     r14, 6
        add     r14, rbx
        mov     rax, [r14+C_OP]
        cmp     rax, OP_JMP
        jne     .mj1
        mov     rcx, [r14+C_NEXT]
        call    .set
        jmp     .msn
.mj1:   cmp     rax, OP_JZ
        je      .mj2
        cmp     rax, OP_JNZ
        je      .mj2
        cmp     rax, OP_LT
        jne     .msn
.mj2:   mov     rcx, [r14+C_TTRUE]
        call    .set
        mov     rcx, [r14+C_TFALSE]
        call    .set
.msn:   inc     r13
        jmp     .ms
.msd:   add     rsp, 0x20
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        ret
.set:   cmp     rcx, JIT_MAXLOOP
        jae     .sr
        mov     qword [g_jit_target+rcx*8], 1
.sr:    ret

;---------------------------------------------------------------------
;  标记所有跳转落点
;---------------------------------------------------------------------
v_jit_alloc:
        push    rbx
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x20

        ; 清零频次表与映射表
        xor     rcx, rcx
.fz:    mov     qword [g_jit_freq+rcx*8], 0
        mov     qword [g_jit_map+rcx*8], -1
        inc     rcx
        cmp     rcx, JIT_NSLOT
        jb      .fz

        ; 扫编译区间，统计操作数槽
        mov     rbx, [g_state+G_CELLS]
        mov     r13, [g_jit_start]
.sc:    cmp     r13, [g_jit_end]
        jae     .scd
        mov     r14, r13
        shl     r14, 6
        add     r14, rbx
        mov     rcx, [r14+C_A]
        cmp     rcx, JIT_NSLOT
        jae     .s1
        inc     qword [g_jit_freq+rcx*8]
.s1:    mov     rcx, [r14+C_B]
        cmp     rcx, JIT_NSLOT
        jae     .s2
        inc     qword [g_jit_freq+rcx*8]
.s2:    mov     rax, [r14+C_OP]
        cmp     rax, OP_MADD
        je      .s3
        cmp     rax, OP_MADDI
        jne     .s4
.s3:    mov     rcx, [r14+C_TTRUE]
        cmp     rcx, JIT_NSLOT
        jae     .s4
        inc     qword [g_jit_freq+rcx*8]
.s4:    inc     r13
        jmp     .sc
.scd:
        xor     r15, r15
.sel:   cmp     r15, JIT_NREG
        jae     .seld
        xor     rcx, rcx
        mov     r8, -1
        xor     r9, r9
.sl:    cmp     rcx, JIT_NSLOT
        jae     .sld
        cmp     qword [g_jit_map+rcx*8], -1
        jne     .sln
        mov     rax, [g_jit_freq+rcx*8]
        cmp     rax, r9
        jbe     .sln
        mov     r9, rax
        mov     r8, rcx
.sln:   inc     rcx
        jmp     .sl
.sld:   cmp     r8, -1
        je      .seld
        test    r9, r9
        jz      .seld
        lea     rax, [g_jit_pool]
        movzx   eax, byte [rax+r15]
        mov     [g_jit_map+r8*8], rax
        inc     r15
        jmp     .sel
.seld:  mov     [g_jit_t1], r15        ; 钉住的槽数，报表用

        add     rsp, 0x20
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        ret

;---------------------------------------------------------------------
;  跑一次内核：rcx = 槽数组，rdx = 输出游标 -> rax = 步数
;---------------------------------------------------------------------
v_jit_run:
        push    rbx
        push    rbp
        push    rsi
        push    rdi
        push    r8
        push    r10
        push    r11
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x20
        call    v_tsc
        mov     [rsp+0x18], rax
        mov     rcx, [g_state+G_SLOTBASE]
        mov     rdx, [g_state+G_OUTBUF]
        call    qword [g_jit_code]
        mov     [g_jit_res], rax
        call    v_tsc
        sub     rax, [rsp+0x18]
        add     [g_jit_cyc], rax
        inc     qword [g_jit_runs]
        mov     rax, [g_jit_res]
        add     rsp, 0x20
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     r11
        pop     r10
        pop     r8
        pop     rdi
        pop     rsi
        pop     rbp
        pop     rbx
        ret

;---------------------------------------------------------------------
;  打印一次特化结果
;---------------------------------------------------------------------
v_jit_report:
        push    rbx
        sub     rsp, 0x20
        lea     rcx, [s_jit_tag]
        call    v_puts
        cmp     qword [g_jit_ok], 0
        je      .no
        lea     rcx, [s_jit_sp]
        call    v_puts
        lea     rcx, [s_k_jitc]
        mov     rdx, [g_jit_ncells]
        call    v_kv
        lea     rcx, [s_k_jitb]
        mov     rdx, [g_jit_used]
        call    v_kv

        lea     rcx, [s_k_jitd]
        mov     rdx, [g_jit_ndead]
        call    v_kv
        lea     rcx, [s_k_jitcd]
        mov     rdx, [g_jit_cand2]
        call    v_kv
        lea     rcx, [s_k_r1]
        mov     rdx, [g_jit_rej1]
        call    v_kv
        lea     rcx, [s_k_r2]
        mov     rdx, [g_jit_rej2]
        call    v_kv
        lea     rcx, [s_k_t1]
        mov     rdx, [g_jit_traced]
        call    v_kv
        lea     rcx, [s_k_tg]
        mov     rdx, [g_jit_rejcell]
        call    v_kv
        lea     rcx, [s_k_jitrg]
        mov     rdx, [g_jit_t1]
        call    v_kv
        jmp     .out
.no:    lea     rcx, [s_jit_fb]
        call    v_puts
        mov     rax, [g_jit_why]
        cmp     rax, 1
        jne     .n2
        lea     rcx, [s_jit_why1]
        jmp     .p
.n2:    cmp     rax, 2
        jne     .n3
        lea     rcx, [s_jit_why2]
        call    v_puts
        lea     rcx, [s_jit_bc]
        call    v_puts
        mov     rcx, [g_jit_badcell]
        call    v_u64
        lea     rcx, [s_jit_bo]
        call    v_puts
        mov     rcx, [g_jit_badop]
        call    v_u64
        lea     rcx, [s_nl]
        call    v_puts
        jmp     .out
.n3:    cmp     rax, 4
        jne     .n5
        lea     rcx, [s_jit_why4]
        jmp     .p
.n5:    cmp     rax, 5
        jne     .n6
        lea     rcx, [s_jit_why5]
        jmp     .p
.n6:    lea     rcx, [s_jit_why6]
.p:     call    v_puts
.out:   add     rsp, 0x20
        pop     rbx
        ret
