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
;  最热的 7 个槽被钉在 rbx rbp r8 r10 r11 r13 r15 上，
;  按「使用频次」挑，剩下的槽落在内存 [rdi+slot*8]。
;
;  这一条是性能的分水岭：槽全在内存时每格要「装载 / 运算 / 存回」
;  三次往返，store-to-load forwarding 有 4~5 周期延迟，实测 15.7
;  周期/格；槽在寄存器后每格只剩一两条运算指令。
;
;  步数统计按基本块累加：连续格子不各自 inc，跑到跳转处才一次性
;  add r9, K。这条串行依赖一去掉，每格的周期下限就没了。
;=====================================================================

JIT_MAXCODE = 524288
JIT_MAXLOOP = 16384
JIT_NFIX    = JIT_MAXLOOP*8   ; 回填表容量；-nocount 下块更长、跳转更密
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
g_bench_n       dq 0
g_bench_i       dq 0
g_jit_pad       dq 0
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
g_jit_gskip     dq 0      ; jx_gate_loop 的 jnz 短跳占位位置
g_jit_gjmp      dq 0      ; jx_gate_loop 的 jae 长跳占位位置
g_jit_t5        dq 0
g_jit_t6        dq 0
g_jit_t7        dq 0      ; 魔法数除法的 add 变体标志
g_jit_t8        dq 0      ; maddi 内存路径：B 槽的位移
g_jit_mt        dq 0      ; 除数里 2 的因子个数 t
g_jit_md        dq 0      ; d >> t（奇数）
g_jit_cc        dq 0
g_jit_pend      dq 0
g_jit_leaoff    dq 0      ; 最近一条 lea r9,[r9+k] 的立即数字段地址（0 = 无）
g_jit_leaw      dq 0      ; 该立即数宽度（1 / 4）
g_jit_leak      dq 0      ; 该 lea 已累计进立即数的格数
g_jit_leabr     dq 0      ; 该 lea 之后已发过跨块跳转（不能再并）
g_jit_res       dq 0
g_jit_outcur    dq 0      ; 调用方传的输出游标（v_tsc 会毁 rdx）
g_jit_ais       dq 0
g_jit_aval      dq 0
g_jit_bis       dq 0
g_jit_bval      dq 0
g_jit_fuse_next dq 0
g_jit_utmp      dq 0
g_jit_sa        dq 0
g_jit_sb        dq 0
g_jit_bp        dq 0      ; 位图的位号（bt/bts/btr 第二操作数）
g_jit_stax_v    dq 0   ; stax 的源值寄存器（算地址前先存下）
; 基本块内的常量传播状态：konst[s] = 1 表示槽 s 当前等于 kval[s]
g_jit_konst     dq JIT_NSLOT dup(?)
g_jit_kval      dq JIT_NSLOT dup(?)
g_jit_dead      dq JIT_MAXLOOP dup(?)
g_jit_pend2     dq JIT_NSLOT dup(?)      ; 每槽在飞的 ldi 候选格号（-1 = 无）
g_jit_badin     dq JIT_NSLOT dup(?)      ; 该候选之后出现过真正读走槽值的格
g_jit_xarr      dq JIT_NSLOT dup(?)      ; 该候选已越过跳转落点（常量表已清空）
g_jit_nw        dq JIT_NSLOT dup(?)      ; 倒扫用：该槽最近一次被写的格号
g_jit_qnext     dq JIT_MAXLOOP dup(?)    ; 该 ldi 之后最近一次写同槽的格号（0 = 无）
g_jit_dbgdump   dq 64 dup(?)
g_jit_ndead     dq 0
g_jit_cand      dq 0
g_jit_cand2     dq 0
g_jit_traced    dq 0
g_jit_rej1      dq 0
g_jit_rejcell   dq 0
g_jit_rej2      dq 0
g_jit_crossed   dq 0              ; 扫描中是否已跨过跳转落点
g_jit_cop       dq 0              ; cmp 发码器暂存的操作码
g_jit_cw        dq 0              ; cmp 发码器暂存的立即数字节数
g_jit_aimm      dq 0              ; maddi 的 A 寄存器号
g_jit_ccop      dq 0              ; 扫描中的当前操作码（不与条件码暂存混用）
g_jit_map       dq JIT_NSLOT dup(?)
g_jit_freq      dq JIT_NSLOT dup(?)
g_jit_off       dq JIT_MAXLOOP dup(?)
g_jit_fixoff    dq JIT_NFIX dup(?)
g_jit_fixtgt    dq JIT_NFIX dup(?)
g_jit_nfix      dq 0
g_jit_target    dq JIT_MAXLOOP dup(?)   ; 每格是否是跳转落点
g_jit_backedge  dq JIT_MAXLOOP dup(?)   ; 每格是否是回边目标（格首要插预算闸）
; 可分配给槽的物理寄存器（x86 编号）
g_jit_pool      db 3,5,8,10,11,13,15
g_un_dbgT       dq 0
g_un_dbgE       dq 0
g_un_dbgD       dq 0
g_unroll_on     dq 0      ; -unroll：循环展开 x2（默认关，实验性）
g_un_dbgN       dq 0

s_dumppath  db '.jxcode',0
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
;
; 立即数放进 imm8 有符号范围时发 83 /0 id（4 字节），而不是 81 /0 id
; （7 字节）。取指带宽是真的瓶颈：biz 的循环体 175 字节，而 addi 0xb
; / addi 1 这类短立即数占了 21 字节。
jx_addimm:
        cmp     ecx, 127
        jg      .w32
        cmp     ecx, -128
        jl      .w32
        call    jx_rexb
        mov     r8d, 0x83
        call    je_b
        mov     r8d, r9d
        and     r8d, 7
        or      r8d, 0xC0
        call    je_b
        mov     r8d, ecx
        jmp     je_b
.w32:
        call    jx_rexb
        mov     r8d, 0x81
        call    je_b
        mov     r8d, r9d
        and     r8d, 7
        or      r8d, 0xC0
        call    je_b
        mov     r8d, ecx
        jmp     je_d

;---------------------------------------------------------------------
;  cmp r64, imm    r9 = 寄存器, rdx = 立即数
;
;  立即数落在 imm8 有符号范围内就发 83 /7 ib（4 字节），否则 81 /7 id
; （7 字节）。取指带宽是瓶颈：biz 的循环体 175 字节里有三个 cmp，
;  全部走 imm32 时多花 9 字节。
;
;  pushfq/popfq 保住入口标志位：调用点（.cc_bk）刚用 cmp rax,rdx 判过
;  「能否放进 imm32」，紧接着的 jne 依赖那次比较的结果。这里的范围
;  判断自己也要用 cmp，会覆盖掉它，所以进出各存一次。
;  两条 pushfq/popfq 只影响编译期（每次 JIT 编译跑一遍），不进热路径。
;  自己重算。这里改成完全不依赖入口标志：调用点自行决定是否调用。
;---------------------------------------------------------------------
jx_cmpimm:
        pushfq
        mov     [g_jit_cop], 0x81
        mov     qword [g_jit_cw], 4
        cmp     rdx, 127
        jg      .w
        cmp     rdx, -128
        jl      .w
        mov     [g_jit_cop], 0x83
        mov     qword [g_jit_cw], 1
.w:     call    jx_rexb
        mov     r8, [g_jit_cop]
        call    je_b
        mov     r8d, 0xF8               ; /7
        mov     eax, r9d
        and     eax, 7
        or      r8d, eax
        call    je_b
        mov     r8d, edx
        cmp     qword [g_jit_cw], 1
        je      .cb
        call    je_d
        popfq
        ret
.cb:    call    je_b
        popfq
        ret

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

; imul rax, qword [rdi+disp32], imm32   ->  48 69 87 disp32 imm32
;   ecx = 位移, edx = 立即数
; 让「A += B*K」里的 B 直接从内存取，省掉「先 mov rax,[mem]」那一条。
jx_imulmemimm:
        mov     r8d, 0x48
        call    je_b
        mov     r8d, 0x69
        call    je_b
        mov     r8d, 0x87
        call    je_b
        mov     r8d, ecx
        call    je_d
        mov     r8d, edx
        jmp    je_d

;---------------------------------------------------------------------
;  lea Rt, [Rt + Rb*k]      k in {2,4,8}
;
;  「A += B*k」在 k 是 2/4/8 时本来要两条（imul rax,Rb,k / add Rt,rax），
;  lea 的缩放变址一条就够，而且不写标志位、不占 imul 端口。
;  编码：REX.W 8D modrm=0x04 sib=(log2k<<6)|(Rb<<3)|Rt
;    base 为 rbp 时必须 mod=01 补一个 disp8=0（mod=00 的 rm=101 是 RIP 相对）
;    index 不能是 rsp —— 池里没有 rsp(4)，但 Rt 作 base 时 rbp 要特判
;  in: r9 = 目标/累加寄存器, r11 = 乘数源寄存器, r15 = k
;---------------------------------------------------------------------
jx_lea_add:
        ; REX = W | R(dest) | X(index=r11) | B(base=r9)
        mov     r8d, r9d
        shr     r8d, 3
        and     r8d, 1
        mov     eax, r8d
        shl     eax, 2
        or      r8d, eax                ; R |= B（dest 与 base 同寄存器）
        mov     eax, r11d
        shr     eax, 3
        and     eax, 1
        shl     eax, 1
        or      r8d, eax                ; | X
        or      r8d, 0x48
        call    je_b
        mov     r8d, 0x8D
        call    je_b
        ; modrm: reg = dest，rm = 100(sib)
        mov     r8d, r9d
        and     r8d, 7
        shl     r8d, 3
        or      r8d, 0x04
        cmp     r9, 5                   ; base 是 rbp：mod=00 会变成 RIP 相对
        jne     .lam
        or      r8d, 0x40
.lam:   call    je_b
        ; sib: scale | index<<3 | base
        mov     r8d, 0
        cmp     r15, 2
        jne     .la4
        mov     r8d, 0x40
        jmp     .las
.la4:   cmp     r15, 4
        jne     .la8
        mov     r8d, 0x80
        jmp     .las
.la8:   mov     r8d, 0xC0
.las:   mov     eax, r11d
        and     eax, 7
        shl     eax, 3
        or      r8d, eax
        mov     eax, r9d
        and     eax, 7
        or      r8d, eax
        call    je_b
        cmp     r9, 5
        jne     .lad
        xor     r8d, r8d                ; disp8 = 0
        jmp     je_b
.lad:   ret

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

; imul r64, r/m64  r9 = reg field, r11 = rm field
jx_imulbf:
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

; imul r64, qword [rdi+disp32]   r9 = reg field, ecx = disp
jx_imulbf_rm:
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
        jmp     je_d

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
;  把当前发出位置对齐到 64 字节（一个完整的取指/uop bundle）。
;
;  实测：同一份 .jxcode，仅代码基址偏移不同，arr 的耗时能差 15.7%。
;  热循环跨越 bundle 边界时，取指单元每轮要多取一次；对齐后这一段
;  的布局就与基址无关，A/B 才测得到「代码质量」而不是「代码位置」。
;---------------------------------------------------------------------
jx_align:
        mov     rax, [g_jit_cur]
        sub     rax, [g_jit_base]
        neg     rax
        and     eax, 63
        jz      .ao
        mov     ecx, eax
.af:    mov     r8d, 0x90
        call    je_b
        dec     ecx
        jnz     .af
.ao:    ret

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
        cmp     rax, JIT_NFIX
        jae     .o

        mov     r9, rax
        shl     r9, 3
        mov     [g_jit_fixoff+r9], rcx
        mov     [g_jit_fixtgt+r9], rdx
        inc     qword [g_jit_nfix]
.o:     ret

; jmp rel32；rcx = 目标格号
;
; 回边（目标 <= 当前格）的预算闸不在这里：闸门由调用点在判定出
; 回边之后显式发（见 .plain / .jfw 分支），这样 jmp 本身保持最短，
; 而闸门只加在真正的回边上。
je_jmp:
        mov     qword [g_jit_leabr], 1  ; 跳转之后的 lea 不再参与合并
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

; cmp rax, [rip+addr]     rdx = 目标符号地址
; 必须用 modrm=0x05（RIP 相对）；用 imm32 的话 64 位的格号会被截断。
jx_cmprax_rip:
        mov     r8d, 0x48
        call    je_b
        mov     r8d, 0x3B
        call    je_b
        mov     r8d, 0x05
        call    je_b
        ; 不能用 rax 算 disp：调用方正拿 rax 装着目标格号。
        mov     r11, [g_jit_cur]
        add     r11, 4
        mov     rcx, rdx
        sub     rcx, r11
        mov     r8d, ecx
        jmp     je_d

; mov rax, [rip+addr]     rdx = 目标符号地址
jx_movrax_rip:
        mov     r8d, 0x48
        call    je_b
        mov     r8d, 0x8B
        call    je_b
        mov     r8d, 0x05
        call    je_b
        mov     r11, [g_jit_cur]
        add     r11, 4
        mov     rcx, rdx
        sub     rcx, r11
        mov     r8d, ecx
        jmp    je_d

; inc qword [rip+addr]    rdx = 目标符号地址
jx_incq_rip:
        mov     r8d, 0x48
        call    je_b
        mov     r8d, 0xFF
        call    je_b
        mov     r8d, 0x05
        call    je_b
        mov     r11, [g_jit_cur]
        add     r11, 4
        mov     rcx, rdx
        sub     rcx, r11
        mov     r8d, ecx
        jmp     je_d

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

; 出口的「延后结算」版本。
;
; je_exit 里那条 jx_flush 在不对称分支的热路径上是纯开销：
; 内层循环每轮都要付一条 lea r9,[r9+K]，而循环里真正的结算点
; （回边）本来就会把 pend 一起结掉。
;
; 正确性：pend 只是「待结算的格数」，没有结算就退场时，
;\        g_jit_pend 留在全局变量里，下一段内核的第一次结算
;\        会把它一起算进去，步数语义不变。唯一例外是 
;\        -nocount，那条路径本来就不发 lea。
je_exit_lazy:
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
        ; 回边（目标 <= 当前格）先插低频预算闸。
        ; 直线内核（sum/arr 那种整表编译）不经过 .plain 的回边分支，
        ; 条件回边全从这里出去，所以闸门必须挂在这个公共出口上，
        ; 否则进了原生码就再也没有检查点。
        jmp     je_jcc
.out:   mov     r8, [g_jit_t2]
        xor     r8, 1                   ; 取反：条件不成立时跳过退场块
        call    jx_jcc_over
        mov     rcx, [g_jit_t0]
        call    je_exit
        jmp     jx_jcc_fix

; 目标 rcx <= 当前格号（回边）时插一道低频预算闸。
;
; 判据用编译期的 r13（当前格号），不需要看运行期值：
; 回边就是「目标格号不大于自己」，和运行期跳不跳无关。
; 只写标志、只读 r9，不碰任何槽寄存器。
;
; in: rcx = 目标格号（保持不被破坏）
;---------------------------------------------------------------------
;  回边低频预算闸：每 256 轮查一次，而不是每轮。
;
;  为什么要它：jx_gate 只在「进内核」那一刻查一次预算。一旦进了原生
;  内核，热回边上没有任何检查——写错的死循环会把进程钉死。实测过：
;      for i < 5 { s = s + 1 }   （体内忘了 i = i + 1）
;  在 JIT 下一直挂着，只能靠 timeout 杀。
;
;  为什么不是每轮查：热循环体常常只有 8 条指令，每轮多付 cmp+jcc 两条
;  就是 25% 开销。用 r9 自身的低 8 位做门控，不需要额外寄存器：
;
;      test r9b, 0xFF     ; 3 字节
;      jnz  <回边继续>     ; 每 256 轮才走一次下面
;      cmp  r9, budget
;      jae  <尾声>
;
;  漏检窗口 ≤ 255 格，对 20 亿的预算可忽略；对死循环仍是毫秒级停住。
;
;  不调用 jx_gate / je_jcc：那两个会写 g_jit_t0 与回填表，而调用点
;  （jx_cond_to）正把跳转目标存在 g_jit_t0 里。这里全部自己发，
;  只碰 g_jit_gskip 和 g_jit_gjmp 两个私有变量。
;---------------------------------------------------------------------
jx_gate_loop:
        ; 低频预算闸。只发 4 条指令：
        ;   test r9b,0xFF / jnz +0F / cmp r9,imm32 / jae <尾声>
        ;
        ; jae 的目标是尾声，编译末尾才知道，所以必须登记进 fixup 表。
        ; 这里用 je_fixadd（rcx=rel32 字段偏移，rdx=目标），
        ; 目标写 JIT_SENT 表示「尾声」——和 jx_gate 用的是同一条约定。
        ;
        ; 注意：本函数不 push/pop 任何寄存器。曾经在这里保护 rbx/rbp，
        ; 结果与 .nofix 的弹栈配错（多 pop 了一次），把返回地址弹飞，
        ; 编译期直接段错误。闸门只碰 rax/rcx/rdx/r8，与调用方无冲突。
        mov     r8d, 0x41               ; REX.B：rm 指向 r9b
        call    je_b
        mov     r8d, 0xF6               ; test r/m8, imm8
        call    je_b
        mov     r8d, 0xC1               ; mod=11 reg=000 rm=001 -> r9b
        call    je_b
        mov     r8d, 0xFF               ; 掩码 0xFF
        call    je_b
        mov     r8d, 0x75               ; jnz rel8
        call    je_b
        mov     rax, [g_jit_cur]
        mov     [g_jit_gskip], rax      ; rel8 字段位置（闸门私有全局）
        xor     r8d, r8d
        call    je_b
        ; cmp r9, imm32
        mov     r8d, 0x49
        call    je_b
        mov     r8d, 0x81
        call    je_b
        mov     r8d, 0xF9
        call    je_b
        mov     r8d, dword [g_jit_budget]
        call    je_d
        ; jae rel32 -> 尾声
        mov     r8d, 0x0F
        call    je_b
        mov     r8d, 0x83
        call    je_b
        mov     rcx, [g_jit_cur]
        sub     rcx, [g_jit_base]       ; rel32 字段相对代码基址的偏移
        xor     r8d, r8d
        call    je_d                     ; 发 4 字节占位并推进 g_jit_cur
        mov     rdx, JIT_SENT
        call    je_fixadd               ; rcx 已被 je_d 破坏？不——je_d 只碰 rax/r8
        ; 回填 jnz 的 rel8：跳过 jae 的 4 字节
        mov     rax, [g_jit_cur]
        mov     rcx, [g_jit_gskip]
        add     rcx, 1
        sub     rax, rcx                ; rel8 从字段+1 算到当前
        mov     rcx, [g_jit_gskip]
        mov     [rcx], al
        mov     qword [g_jit_leabr], 1
        ret

; 目标 rcx <= 当前格号（回边）时插一道低频预算闸。
;
; 判据用编译期的 r13（当前格号），不需要看运行期值：
; 回边就是「目标格号不大于自己」，和运行期跳不跳无关。
; 只写标志、只读 r9，不碰任何槽寄存器。
;
; in: rcx = 目标格号（保持不被破坏）
;---------------------------------------------------------------------
;  回边低频预算闸：每 256 轮查一次，而不是每轮。
;
;  为什么要它：jx_gate 只在「进内核」那一刻查一次预算。一旦进了原生
;  内核，热回边上没有任何检查——写错的死循环会把进程钉死。实测过：
;      for i < 5 { s = s + 1 }   （体内忘了 i = i + 1）
;  在 JIT 下一直挂着，只能靠 timeout 杀。
;
;  为什么不是每轮查：热循环体常常只有 8 条指令，每轮多付 cmp+jcc 两条
;  就是 25% 开销。用 r9 自身的低 8 位做门控，不需要额外寄存器：
;
;      test r9b, 0xFF     ; 3 字节
;      jnz  <回边继续>     ; 每 256 轮才走一次下面
;      cmp  r9, budget
;      jae  <尾声>
;
;  漏检窗口 ≤ 255 格，对 20 亿的预算可忽略；对死循环仍是毫秒级停住。
;
;  不调用 jx_gate / je_jcc：那两个会写 g_jit_t0 与回填表，而调用点
;  （jx_cond_to）正把跳转目标存在 g_jit_t0 里。这里全部自己发，
;  只碰 g_jit_gskip 和 g_jit_gjmp 两个私有变量。

; 目标 rcx <= 当前格号（回边）时插一道低频预算闸。
;
; 判据用编译期 r13（当前格号）：回边就是「目标格号不大于自己」，
; 与运行期是否真的跳无关。
;
; in: rcx = 目标格号（保持不被破坏）
jx_gate_bwd:
        push    rcx
        push    r8                       ; 条件码：调用方（jx_cond_to）还要用它发 jcc
        cmp     rcx, r13
        ja      .no
        call    jx_gate_loop
.no:    pop     r8
        pop     rcx
        ret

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
        mov     qword [g_jit_leabr], 1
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
        je      .cond
        ; par for 的体尾 PAREND 把 NEXT 指回体首，这就是一段热循环。
        ; 不认它的话 par for 区间永远编不出内核，worker 只好走解释器。
        cmp     rdx, OP_PAREND
        je      .ploop
        jmp     .nx
.ploop: mov     rdx, [rax+C_NEXT]
        cmp     rdx, rcx
        jbe     .yes
        jmp     .nx
.cond:  mov     rdx, [rax+C_TTRUE]
        cmp     rdx, rcx
        jbe     .yes
        mov     rdx, [rax+C_TFALSE]
        cmp     rdx, rcx
        jbe     .yes
.nx:    inc     rcx
        jmp     .l
.no:    mov     [g_jit_badcell], rcx
        mov     [g_jit_ndead], r12
        xor     eax, eax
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
        ; 加一段固定偏移：ASLR 让每次运行的代码基址不同，同一份
        ; .jxcode 在不同 exe / 不同次运行里能差出 5% 的耗时（实测
        ; 两个逐字节相同的产物 min 0.99x / med 1.048x）。把内核基址
        ; 推到一个固定的页内偏移，A/B 才落在同一个取指布局上。
        test    rax, rax
        jz      .o
        add     rax, [g_jit_pad]
        and     rax, -64
.o:     add     rsp, 0x28
        ret

;---------------------------------------------------------------------
;  槽 -> 操作数描述
;   in: rcx = 槽号
;   out: rax = 1 寄存器 / 0 内存；rdx = 寄存器号 或 位移
;---------------------------------------------------------------------
jx_opnd:
        ; 槽号越界（>= JIT_NSLOT 的是 S_* 系统槽或数组下标）必须走内存。
        ; 不检查就直接读 g_jit_map+rcx*8，会读到 map 数组之外的相邻变量；
        ; 那恰好是 -1 时侥幸无事，一旦寄存器池或布局变化就成了「给系统槽
        ; 发的 ldi 被编成 movabs rX,imm，踩掉一个真实槽」的静默错误。
        cmp     rcx, JIT_NSLOT
        jae     .mem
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

; lea r9, [r9+pend]   （4D 8D 49/89 id）
;
; 用 lea 而不是 add：两者都是 1 条 1 周期，性能上实测没有差别（core.vy
; 的差异在噪声范围内）。真正的价值是 lea **不写标志位**，于是「必须先
; flush 再 cmp」这条约束不存在了，flush 的摆位可以只看控制流、不必迁就
; 标志位。
;
; 但摆位仍然有两条硬约束：flush 必须在真/假分支的共同编译路径上（曾经
; 挪进分支内部，arr.vy 的步数直接漏计 64%），也不能插在 cmp 与 jcc 之间
; （会拆散可宏融合的 cmp/jcc，sum.vy 慢 11%）。现在放在 .cc 入口。
;
; 宽度必须按块长选：一律发 imm8 时块长超过 127 格高位会被截掉——dot.vy
; 的数组字面量是一整块 16000 格，步数因此报成 25314 而不是 1600 万。
; REX.W|R = 0x4D 在这里是对的：B 位扩展的是 rm 字段，而 rm 正是 r9
; （与 jx_maskrcx 的 0x4C 不同，那里的 rm 是 rcx）。
; 合并：若上一条发出的指令正好是 lea r9,[r9+k]（中间没插进任何字节），
; 就改写那个立即数，而不是再发一条。lea 全部写 r9，是一条 1 周期/条的
; 串行依赖链，少一条就是实打实少一周期，不只是少一条指令。
; 步数语义不变：被合并的格数加进了同一个 lea 的立即数。
jx_flush:
        mov     r11, [g_jit_pend]
        test    r11, r11
        jz      jf_o
        cmp     qword [g_nocount], 0
        jne     jf_nc
        mov     qword [g_jit_pend], 0

        cmp     qword [g_jit_leabr], 0
        jne     .new                    ; 上一条 lea 之后有跳转：不能并
        mov     rax, [g_jit_leaoff]
        add     rax, [g_jit_leaw]
        jz      .new                    ; 没有可合并的 lea
        cmp     rax, [g_jit_cur]
        jne     .new                    ; 中间发过别的指令
        mov     rdx, [g_jit_leak]
        add     rdx, r11
        cmp     qword [g_jit_leaw], 1
        jne     .mg4
        cmp     rdx, 127
        ja      .new                    ; imm8 放不下
        mov     rax, [g_jit_leaoff]
        mov     [rax], dl
        mov     [g_jit_leak], rdx
        ret
.mg4:   mov     rax, [g_jit_leaoff]
        mov     [rax], edx
        mov     [g_jit_leak], rdx
        ret

.new:   ; 步数累加器只用 r9。
        ;
        ; 试过拆成 r9/r12 两条链交替（把「每块至少 1 周期」的依赖链
        ; 减半），实测**没有收益**：biz 只快 0.6%（噪声级），
        ; 却因为多占一个寄存器、打乱 7 个槽的分配，让 matmul 掉 6.4%。
        ; 结论记在这里，别再重试。
        mov     r8d, 0x4D               ; REX.W|R|B
        call    je_b
        cmp     r11, 127
        ja      .w32
        mov     r8d, 0x8D               ; lea r9, [r9+imm8]
        call    je_b
        mov     r8d, 0x49
        call    je_b
        mov     rax, [g_jit_cur]        ; 立即数字段 = 前缀 3 字节之后
        mov     [g_jit_leaoff], rax
        mov     qword [g_jit_leaw], 1
        mov     qword [g_jit_leabr], 0
        mov     [g_jit_leak], r11
        mov     r8d, r11d
        jmp     je_b
.w32:  mov     r8d, 0x8D               ; lea r9, [r9+imm32]
        call    je_b
        mov     r8d, 0x89
        call    je_b
        mov     rax, [g_jit_cur]
        mov     [g_jit_leaoff], rax
        mov     qword [g_jit_leaw], 4
        mov     qword [g_jit_leabr], 0
        mov     [g_jit_leak], r11
        mov     r8d, r11d
        jmp     je_d
jf_o:   ret

; 回边专用的步数结算：能并就并，并不了就正常发。
;
; 热循环的回边每轮都要走一次，多一条 lea 就是实打实多一个周期。
; 回边之前刚刚发过 lea（比如 addi 的步数）且中间没有跳转，
; 就把这块的格数并进去，不再发新的。
jf_nc:  mov     qword [g_jit_pend], 0
        ret

jx_flush_merge:
        mov     r11, [g_jit_pend]
        test    r11, r11
        jz      fm_o
        cmp     qword [g_nocount], 0
        jne     fm_nc
        ; 上一条必须是 lea r9 且未被跳转阻断
        cmp     qword [g_jit_leabr], 0
        jne     jx_flush                ; 有跳转：退回普通路径
        mov     rax, [g_jit_leaoff]
        add     rax, [g_jit_leaw]
        jz      jx_flush
        cmp     rax, [g_jit_cur]
        jne     jx_flush                ; 中间发过别的指令
        ; imm8 位不够时改写 imm32：原 lea 的立即数在长块里很容超 127
        mov     rdx, [g_jit_leak]
        add     rdx, r11
        cmp     qword [g_jit_leaw], 1
        jne     fm_m4
        cmp     rdx, 127
        ja      jx_flush
        mov     rax, [g_jit_leaoff]
        mov     [rax], dl
        mov     [g_jit_leak], rdx
        mov     qword [g_jit_pend], 0
        ret
fm_m4:    mov     rax, [g_jit_leaoff]
        mov     [rax], edx
        mov     [g_jit_leak], rdx
        mov     qword [g_jit_pend], 0
        ret
fm_nc:    mov     qword [g_jit_pend], 0
        ret
fm_o:     ret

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
;  回边低频预算闸：每 256 轮查一次，而不是每轮。
;
;  为什么需要它：jx_gate 只在「进内核」那一刻查一次预算。一旦进了原生
;  内核，热回边上没有任何检查——一个写错的死循环会把进程钉死，跑分和
;  长驻服务都救不回来。这不是理论问题，实测过：
;      for i < 5 { s = s + 1 }   （体内忘了 i = i + 1）
;  在 JIT 下会一直挂着，timeout 才杀得掉。
;
;  为什么不是每轮查：热循环体往往只有 8 条指令，每轮多付 cmp+jae 两条
;  就是 25% 的开销。用 r9 自身的低位做门控不需要额外寄存器：
;
;      test r9b, 0xFF     ; 3 字节，r9b 是 r9 的低 8 位
;      jnz  <回边继续>
;      cmp  r9, budget
;      jae  <尾声>
;
;  代价：每 256 格才付一次 cmp。漏检窗口 = 至多 255 格，对 20 亿的预算
;  来说可以忽略，对死循环来说仍是毫秒级就能停下。
;
;  正确性：r9 只在计数路径上被 lea 推进；-nocount 下 r9 恒为 0，
;  test r9b,0xFF 恒为 0，于是每轮都查，但 cmp 0,budget 永不成立——
;  这条路径本来就关掉了计步，闸门也就退化成无害的空操作。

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
        ; 写回必须是 mov [A], rax —— rax 里已经是算完的结果。
        ; 这里曾经发的是 add/sub，等于把运算做了第二遍：
        ;   mul A,B（A 在内存）变成 A = A + A*B，sub 变成 A = A - (A-B)。
        ; 寄存器池按频次挑最热的 7 个槽，小基准里 A 几乎总在寄存器上，
        ; 这条内存路径根本走不到；矩阵乘的临时槽频繁落内存才把它挖出来。
        xor     r9, r9
        mov     ecx, dword [g_jit_aval]
        mov     r10b, 0x89              ; mov [A], rax
        call    jx_rm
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

; mov rcx, imm64   （REX.W + B9 + imm64）
; ecx/rdx = 64 位立即数，用 rdx 才不会截断
jx_imm64_rcx:
        mov     r8d, 0x48
        call    je_b
        mov     r8d, 0xB9
        call    je_b
        mov     r8, rdx
        jmp     je_q

; REX.W (0x48) 单独发一个字节
jx_rexw:
        mov     r8d, 0x48
        jmp     je_b

; and rcx, r12
; REX.W|R = 0x4C, NOT 0x4D: the B bit extends the rm field, and rm here
; is rcx (not r9). With 0x4D the CPU executes `and r9, r12`, i.e. it
; masks the step counter instead of the address -- that is exactly the
; "steps short by a multiple of 65536" bug, and it cost ~5%% as well.
jx_maskrcx:
        cmp     qword [g_nobounds], 0
        jne     .nbmret
        ; and ecx, imm32   ->  81 E1 imm32
        ; 旧版是 and rcx, r12，为此常年占住 r12 存掩码。掩码是编译期常量
        ; （SCRATCH_W-1），低 16 位全 1、高位全 0，所以 32 位与运算的结果
        ; 与 64 位逐位相同 —— 直接把立即数编进指令，省掉一个常驻寄存器，
        ; 也省掉每次寻址前的一条寄存器搬运。
        mov     r8d, 0x81
        call    je_b
        mov     r8d, 0xE1
        call    je_b
        mov     r8d, SCRATCH_W-1
        jmp     je_d
.nbmret: ret

; and ecx, SCRATCH_W*8-1 —— u8 数组的字节视图掩码
; 同一块 scratch 按字节索引，所以掩码是 word 掩码的 8 倍。
jx_bmaskrcx:
        cmp     qword [g_nobounds], 0
        jne     .nbret
        mov     r8d, 0x81
        call    je_b
        mov     r8d, 0xE1
        call    je_b
        mov     r8d, SCRATCH_W*8-1
        jmp    je_d
.nbmret: ret
.nbret: ret

; movzx eax, byte [r14+rcx]   （41 0F B6 04 0E）
; 零扩展到 rax：u8 语义是无符号字节，回写时用 mov [..], al 截断即可。
jx_bmemload:
        mov     r8d, 0x41
        call    je_b
        mov     r8d, 0x0F
        call    je_b
        mov     r8d, 0xB6
        call    je_b
        mov     r8d, 0x04
        call    je_b
        mov     r8d, 0x0E
        jmp    je_b

; mov [r14+rcx], al   （41 88 04 0E）
jx_bmemstore:
        mov     r8d, 0x41
        call    je_b
        mov     r8d, 0x88
        call    je_b
        mov     r8d, 0x04
        call    je_b
        mov     r8d, 0x0E
        jmp    je_b

; lea rcx, [rIdx+disp32]     —— 地址 = 基址常量 + 环形索引
;   r11 = 索引寄存器（0..15），ecx = 基址字节偏移
;
; 旧发码是 `mov rcx,rIdx` + `add rcx,imm32` 两条，各 3+7 字节。
; 一条 lea 既是 3+4 字节又省掉一次对 rcx 的写依赖。数组访问的热路径
; 每次都要做一遍这个加法（nsieve 的内层每元素一次）。
jx_learcx:
        mov     r8d, r11d
        shr     r8d, 3
        and     r8d, 1
        or      r8d, 0x48
        call    je_b
        mov     r8d, 0x8D
        call    je_b
        mov     r8d, 0x88
        mov     eax, r11d
        and     eax, 7
        or      r8d, eax
        call    je_b
        mov     r8d, ecx
        jmp    je_d

; mov byte [r14+rcx], imm8    （41 C6 04 0E ib）
;   ecx = 源值（只取低 8 位，与 u8 的截断语义一致）
;
; 源是块内已知常量时走这条路：旧路径要先把常量搬进一个寄存器
; （movabs + mov reg,reg 两条），再用 al 存字节。常量写字节在 x86 上
; 本来就有立即数形态，一条就够。
jx_bmemstore_i:
        mov     r8d, 0x41
        call    je_b
        mov     r8d, 0xC6
        call    je_b
        mov     r8d, 0x04
        call    je_b
        mov     r8d, 0x0E
        call    je_b
        mov     r8d, ecx
        jmp    je_b
; mov byte [r14 + rIdx + disp8/disp32], imm8
;   r11 = 索引寄存器号, ecx = 基址字节偏移, [g_jit_aval] = 立即数
;
; 无掩码模式下的字节常量写。地址不必先算进 rcx：基址直接写进 SIB 的
; disp 字段，于是「地址算术 + 存字节」两条并成一条。nsieve 内层筛环
; 每元素一次，这一条就是整个内层循环的 1/7。
jx_bmemstore_i_sib:
        ; REX = 0x40 | (X<<1) | 1(B=r14)
        mov     eax, r11d
        shr     eax, 3
        and     eax, 1
        shl     eax, 1
        or      eax, 0x41
        mov     r8d, eax
        call    je_b
        mov     r8d, 0xC6               ; mov r/m8, imm8
        call    je_b
        mov     eax, ecx
        movsxd  rdx, eax
        cmp     rdx, rcx
        jne     .sib32
        cmp     eax, -128
        jl      .sib32
        cmp     eax, 127
        jg      .sib32
        mov     r8d, 0x44               ; mod=01 disp8
        call    je_b
        mov     r8d, r11d
        and     r8d, 7
        shl     r8d, 3
        or      r8d, 0x06               ; base=r14
        call    je_b
        mov     r8d, ecx
        call    je_b
        mov     r8d, dword [g_jit_aval]
        jmp     je_b
.sib32: mov     r8d, 0x84               ; mod=10 disp32
        call    je_b
        mov     r8d, r11d
        and     r8d, 7
        shl     r8d, 3
        or      r8d, 0x06
        call    je_b
        mov     r8d, ecx
        call    je_d
        mov     r8d, dword [g_jit_aval]
        jmp     je_b

; movzx rDst, byte [r14 + rIdx + disp8/disp32]
;   r11 = 索引寄存器号, ecx = 基址字节偏移, r9 = 目标寄存器
;
; 读取侧的对称形态。旧路径是 lea 算地址 + movzx，两条；折进 SIB 后
; 一条。目标寄存器落在 REX.R 位，基址 r14 走 REX.B，索引走 REX.X。
jx_bmemload_sib:
        mov     eax, r9d                ; REX.R = 目标
        shr     eax, 3
        and     eax, 1
        shl     eax, 2
        mov     edx, r11d               ; REX.X = 索引
        shr     edx, 3
        and     edx, 1
        shl     edx, 1
        or      eax, edx
        or      eax, 0x49               ; REX.W | B(r14)
        mov     r8d, eax
        call    je_b
        mov     r8d, 0x0F               ; 0F B6 = movzx r32, r/m8
        call    je_b
        mov     r8d, 0xB6
        call    je_b
        ; modrm: reg=目标, rm=100(SIB)
        mov     eax, r9d
        and     eax, 7
        shl     eax, 3
        or      eax, 0x04
        mov     edx, ecx
        movsxd  rdx, edx
        cmp     rdx, rcx
        jne     .r32
        cmp     edx, -128
        jl      .r32
        cmp     edx, 127
        jg      .r32
        or      eax, 0x40               ; mod=01 disp8
        mov     r8d, eax
        call    je_b
        mov     r8d, r11d               ; SIB: scale=1, index, base=r14
        and     r8d, 7
        shl     r8d, 3
        or      r8d, 0x06
        call    je_b
        mov     r8d, ecx
        jmp     je_b
.r32:   or      eax, 0x80               ; mod=10 disp32
        mov     r8d, eax
        call    je_b
        mov     r8d, r11d
        and     r8d, 7
        shl     r8d, 3
        or      r8d, 0x06
        call    je_b
        mov     r8d, ecx
        jmp     je_d

; mov rcx, <slot> + base   —— 数组下标取址
;   rcx = 槽号, [g_jit_sb] = 基址字节偏移
;
; 寄存器槽走一条 lea；内存槽退回 mov + add。旧路径无条件发
; 「mov rcx,Ridx / add rcx,imm32」两条，而 lea 一条就够。
jx_gslot_base:
        mov     [g_jit_t0], r9
        call    jx_opnd
        test    rax, rax
        jz      .m
        cmp     qword [g_jit_sb], 0
        je      .plainmov
        mov     r11, rdx
        mov     ecx, dword [g_jit_sb]
        jmp     jx_learcx
.plainmov:
        mov     r11, rdx
        mov     r9d, 1
        mov     r10b, 0x8B
        jmp     jx_rr
.m:     mov     ecx, edx
        mov     r10b, 0x8B
        xor     r9, r9
        call    jx_rm
        cmp     qword [g_jit_sb], 0
        je      .o
        mov     r8d, 0x48
        call    je_b
        mov     r8d, 0x81
        call    je_b
        mov     r8d, 0xC1
        call    je_b
        mov     r8d, dword [g_jit_sb]
        jmp    je_d
.o:     ret


;---------------------------------------------------------------------
;  位图：bt / bts / btr [r14+rcx], rax
;  r10b = 0xA3(bt) / 0xAB(bts) / 0xB3(btr)
;  操作数 [r14+rcx] 走 SIB 形式：modrm=0x04, sib=0x0E；
;  REX 必须 0x49（W|B，base=r14）。
;---------------------------------------------------------------------
;   r11d = modrmï¼ä½å·å¨ raxæ¶ 0x04ï¼å¨ rdx æ¶ 0x14ï¼
jx_bitmem:
        mov     r8d, 0x49
        call    je_b
        mov     r8d, 0x0F
        call    je_b
        mov     r8d, r10d
        call    je_b
        mov     r8d, r11d
        call    je_b
        mov     r8d, 0x0E
        jmp     je_b

; bt / bts / btr [r14+rcx], imm8
;   r10d = modrm（0x24 /4 bt、0x2C /5 bts、0x34 /6 btr），r11d = 位号
jx_bitmem_i:
        mov     r8d, 0x49
        call    je_b
        mov     r8d, 0x0F
        call    je_b
        mov     r8d, 0xBA
        call    je_b
        mov     r8d, r10d
        call    je_b
        mov     r8d, 0x0E
        call    je_b
        mov     r8d, r11d
        jmp     je_b

; CF -> rax 的干净 0/1（setc 只写低 8 位，高位还留着位号）
jx_cf_to_rax:
        mov     r8d, 0x0F
        call    je_b
        mov     r8d, 0x92
        call    je_b
        mov     r8d, 0xC0
        call    je_b
        mov     r8d, 0x0F
        call    je_b
        mov     r8d, 0xB6
        call    je_b
        mov     r8d, 0xC0
        jmp     je_b

; rcx = Ridxï¼[g_jit_sb] = åºå*8
;   -> rcx = å­èåç§» = base*8 + (Ridx>>3)ï¼rax = ä½å· = Ridx&7
;
; é¡ºåºä¸è½é¢ ï¼åºåå¿é¡»å å¨>>3 ä¹åï¼ä¸å add ä¼ç¨ rax åä¸´æ¶ï¼
; æä»¥ä½å·è¦å¨ add ä¹åæä» rdx åå raxã
;---------------------------------------------------------------------
;  位图地址：rcx = Ridx  ->  r12b = 掩码(1<<(idx&7))，rcx = 字节偏移
;
;  [g_jit_sb] = 基址*8。rdx 保留 Ridx，调用方还要用它取位号。
;
;  这段以前是「算一遍地址取掩码，再把整套地址连 jx_gslot 一起重算一遍」，
;  等于每条位图访问多一次槽装载 + 一次完整地址运算。nsieve 里这是
;  1.65ms 对 C 的 0.80ms 的主要差额。
;---------------------------------------------------------------------
jx_bitprep:
        mov     r8d, 0x48               ; mov rdx, rcx   （留住 Ridx）
        call    je_b
        mov     r8d, 0x89
        call    je_b
        mov     r8d, 0xCA
        call    je_b
        mov     r8d, 0x49               ; mov r12, 1
        call    je_b
        mov     r8d, 0xC7
        call    je_b
        mov     r8d, 0xC4
        call    je_b
        mov     r8d, 1
        call    je_d
        mov     r8d, 0x48               ; mov rcx, rdx
        call    je_b
        mov     r8d, 0x89
        call    je_b
        mov     r8d, 0xD1
        call    je_b
        mov     r8d, 0x83               ; and ecx, 7
        call    je_b
        mov     r8d, 0xE1
        call    je_b
        mov     r8d, 7
        call    je_b
        mov     r8d, 0x49               ; shl r12, cl
        call    je_b
        mov     r8d, 0xD3
        call    je_b
        mov     r8d, 0xE4
        call    je_b
        mov     r8d, 0x48               ; mov rcx, rdx   （还原 Ridx）
        call    je_b
        mov     r8d, 0x89
        call    je_b
        mov     r8d, 0xD1
        call    je_b
        mov     r8d, 0x48               ; shr rcx, 3
        call    je_b
        mov     r8d, 0xC1
        call    je_b
        mov     r8d, 0xE9
        call    je_b
        mov     r8d, 3
        call    je_b
        cmp     qword [g_jit_sb], 0     ; 基址为 0 时不发那条白交的 add
        je      .nob
        mov     r8d, 0x48
        call    je_b
        mov     r8d, 0x81
        call    je_b
        mov     r8d, 0xC1
        call    je_b
        mov     r8d, dword [g_jit_sb]
        call    je_d
.nob:   jmp     jx_bmaskrcx

jx_bitaddr:
        mov     r8d, 0x48               ; mov rdx, rcx
        call    je_b
        mov     r8d, 0x89
        call    je_b
        mov     r8d, 0xCA
        call    je_b
        mov     r8d, 0x48               ; shr rcx, 3
        call    je_b
        mov     r8d, 0xC1
        call    je_b
        mov     r8d, 0xE9
        call    je_b
        mov     r8d, 3
        call    je_b
        cmp     qword [g_jit_sb], 0
        je      .nb
        mov     r8d, 0x48               ; add rcx, base*8
        call    je_b
        mov     r8d, 0x81
        call    je_b
        mov     r8d, 0xC1
        call    je_b
        mov     r8d, dword [g_jit_sb]
        call    je_d
.nb:    mov     r8d, 0x48               ; mov rax, rdx
        call    je_b
        mov     r8d, 0x89
        call    je_b
        mov     r8d, 0xD0
        call    je_b
        mov     r8d, 0x83               ; and eax, 7
        call    je_b
        mov     r8d, 0xE0
        call    je_b
        mov     r8d, 7
        jmp     je_b

; mov <reg>, [r14+rcx*8]    r9 = 目标寄存器（0..15）
; 49 8B /r  04 CE  —— modrm.reg 承载目标，REX.R 扩展第 4 位
;
; 旧版固定写 rax，调用方再发一条 `mov rbx,rax` 把值搬进目标槽：
; 两条指令、一条纯搬运。arr 的内层循环（s = s + a[j]）就是被这条
; 白交的搬运拖慢的。
jx_memload_r:
        mov     r8d, r9d
        shr     r8d, 3
        and     r8d, 1
        shl     r8d, 2
        or      r8d, 0x49               ; REX.W|B|R
        call    je_b
        mov     r8d, 0x8B
        call    je_b
        mov     r8d, 0x04
        mov     eax, r9d
        and     eax, 7
        shl     eax, 3
        or      r8d, eax                ; modrm.reg = 目标
        call    je_b
        mov     r8d, 0xCE
        jmp     je_b

; mov rax, [r14+rcx*8]   （49 8B 04 CE）
jx_memload:
        xor     r9, r9
        jmp     jx_memload_r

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
;---------------------------------------------------------------------
;  循环展开（unroll x2，最内层 jmp 回边）
;
;  热循环每走一轮都要付：一次回边跳转、一次步数结算、一次循环条件比较。
;  把循环体复制一份，这些开销摊到两轮上——C 编译器的自动展开做的是同一件事。
;
;  副本必须就地插在循环体之后，不能追加到表尾：halt 之后的格子 JIT 根本
;  不会发（它把 halt 当区间终点），副本会整段消失。代价是插入点之后的每
;  一格都要搬，格号整体 +L，跳转目标跟着改。
;
;  布局（T = 循环头，E = 回边格+1，L = 体长，N = 旧格数）：
;
;      [0,T)      不动，指向 >= E 的目标 +L
;      [T,E)      原件，指向 >= E 的 +L，回边 jmp 改成 jmp E
;      [E,E+L)    副本，指向 [T,E) 的目标 +L（指到副本自己）
;      [E+L,N+L)  原来的 [E,N) 后移 L，指向 >= E 的 +L
;
;  统一规则：目标 t >= 阈值 → t + L。普通区阈值 E，副本区阈值 T。
;  TTRUE/TFALSE 只有分支类是格号，其余是操作数槽号，按操作码区分——
;  槽号落进区间会被误改（踩过）。
;
;  体里出现自修改 / 系统调用就不展开：副本与原件会分叉。
;
;  in : g_state+G_CELLS 是格子表, g_hl_n 是当前格数
;  out: rax = 新格数（未展开时原样返回）
;---------------------------------------------------------------------
v_unroll:
        push    rbx
        push    rbp
        push    rsi
        push    rdi
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x20

        mov     rbx, [g_state+G_CELLS]
        mov     r12, [g_hl_n]           ; N
        cmp     r12, 4
        jb      .same

        ; ---- 倒扫找最后一个 jmp 回边（最内层的特征：最靠后）----
        mov     r15, r12
.sb:    dec     r15
        cmp     r15, 1
        jb      .same
        mov     rax, r15
        shl     rax, 6
        add     rax, rbx
        cmp     qword [rax+C_OP], OP_JMP
        jne     .sb
        mov     r14, [rax+C_NEXT]       ; T = 循环头
        cmp     r14, r15                ; 目标 <= 自身才是回边
        ja      .sb
        lea     r13, [r15+1]            ; E = 体尾（不含）
        mov     r15, r13
        sub     r15, r14                ; L = 体长
        cmp     r15, 3
        jb      .same
        cmp     r15, 256
        ja      .same

        ; ---- 容量 ----
        lea     rcx, [r12+r15]
        cmp     rcx, MAX_CELLS-1
        jae     .same

        ; ---- 体里不许有自修改 / 系统调用 / 存档 / 停机 ----
        mov     r9, r14
.chk:   cmp     r9, r13
        jae     .chkd
        mov     rdx, r9
        shl     rdx, 6
        add     rdx, rbx
        mov     rcx, [rdx+C_OP]
        cmp     rcx, OP_EMIT
        je      .same
        cmp     rcx, OP_PATCH
        je      .same
        cmp     rcx, OP_JMPI
        je      .same
        cmp     rcx, OP_SYS
        je      .same
        cmp     rcx, OP_SAVE
        je      .same
        cmp     rcx, OP_HALT
        je      .same
        inc     r9
        jmp     .chk
.chkd:

        ; ---- 1. [E,N) 倒着后移 L 格 ----
        mov     r9, r12
.sh:   dec     r9
        cmp     r9, r13
        jb      .shd
        mov     rax, r9
        shl     rax, 6
        add     rax, rbx
        mov     rdx, r9
        add     rdx, r15
        shl     rdx, 6
        add     rdx, rbx
        mov     rcx, [rax+0]
        mov     [rdx+0], rcx
        mov     rcx, [rax+8]
        mov     [rdx+8], rcx
        mov     rcx, [rax+16]
        mov     [rdx+16], rcx
        mov     rcx, [rax+24]
        mov     [rdx+24], rcx
        mov     rcx, [rax+32]
        mov     [rdx+32], rcx
        mov     rcx, [rax+40]
        mov     [rdx+40], rcx
        mov     rcx, [rax+48]
        mov     [rdx+48], rcx
        mov     rcx, [rax+56]
        mov     [rdx+56], rcx
        jmp     .sh
.shd:

        ; ---- 2. 体 [T,E) 拷到 [E,E+L) ----
        mov     r9, r14
        mov     r8, r13
.cp:   cmp     r9, r13
        jae     .cpd
        mov     rax, r9
        shl     rax, 6
        add     rax, rbx
        mov     rdx, r8
        shl     rdx, 6
        add     rdx, rbx
        mov     rcx, [rax+0]
        mov     [rdx+0], rcx
        mov     rcx, [rax+8]
        mov     [rdx+8], rcx
        mov     rcx, [rax+16]
        mov     [rdx+16], rcx
        mov     rcx, [rax+24]
        mov     [rdx+24], rcx
        mov     rcx, [rax+32]
        mov     [rdx+32], rcx
        mov     rcx, [rax+40]
        mov     [rdx+40], rcx
        mov     rcx, [rax+48]
        mov     [rdx+48], rcx
        mov     rcx, [rax+56]
        mov     [rdx+56], rcx
        mov     qword [rdx+32], 0      ; 副本版本号从 0 起，不冒充原件历史
        inc     r9
        inc     r8
        jmp     .cp
.cpd:
        lea     rbp, [r12+r15]          ; 新格数
        mov     [g_hl_n], rbp

        ; ---- 3. 重定位 ----
        ; rdi = 阈值, rsi = 区间上界
        xor     r9, r9                  ; [0,T)   阈值 E
        mov     rsi, r13
.r0:   cmp     r9, r14
        jae     .r0d
        mov     rax, r9
        shl     rax, 6
        add     rax, rbx
        mov     rdi, r13
        call    .rel
        inc     r9
        jmp     .r0
.r0d:   mov     r9, r14                 ; [T,E)   阈值 E
.r1:   cmp     r9, r13
        jae     .r1d
        mov     rax, r9
        shl     rax, 6
        add     rax, rbx
        mov     rdi, r13
        call    .rel
        inc     r9
        jmp     .r1
.r1d:   mov     r9, r13                 ; [E,E+L) 阈值 T
        lea     rsi, [r13+r15]
.r2:   cmp     r9, rsi
        jae     .r2d
        mov     rax, r9
        shl     rax, 6
        add     rax, rbx
        mov     rdi, r14
        call    .rel
        inc     r9
        jmp     .r2
.r2d:   lea     r9, [r13+r15]           ; [E+L,N+L) 阈值 E
.r3:   cmp     r9, rbp
        jae     .r3d
        mov     rax, r9
        shl     rax, 6
        add     rax, rbx
        mov     rdi, r13
        call    .rel
        inc     r9
        jmp     .r3
.r3d:

        ; ---- 4. 两条回边 ----
        ; 原件回边（E-1）进副本；副本回边（E+L-1）回循环头。
        mov     rax, r13
        dec     rax
        shl     rax, 6
        add     rax, rbx
        mov     [rax+C_NEXT], r13
        lea     rax, [r13+r15-1]
        shl     rax, 6
        add     rax, rbx
        mov     [rax+C_NEXT], r14

        mov     rax, rbp
        jmp     .o

.same:  mov     rax, r12
.o:     add     rsp, 0x20
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rdi
        pop     rsi
        pop     rbp
        pop     rbx
        ret

; 重定位一格：目标 t 满足 rdi <= t < rsi 就 +L（r15）
.rel:   mov     rcx, [rax+C_NEXT]
        cmp     rcx, rdi
        jb      .rl1
        cmp     rcx, rsi
        jae     .rl1
        add     rcx, r15
        mov     [rax+C_NEXT], rcx
.rl1:   mov     rcx, [rax+C_OP]
        cmp     rcx, OP_JMP
        je      .rl2
        cmp     rcx, OP_JZ
        je      .rl2
        cmp     rcx, OP_JNZ
        je      .rl2
        cmp     rcx, OP_LT
        jne     .rl9
.rl2:   mov     rcx, [rax+C_TTRUE]
        cmp     rcx, rdi
        jb      .rl3
        cmp     rcx, rsi
        jae     .rl3
        add     rcx, r15
        mov     [rax+C_TTRUE], rcx
.rl3:   mov     rcx, [rax+C_TFALSE]
        cmp     rcx, rdi
        jb      .rl9
        cmp     rcx, rsi
        jae     .rl9
        add     rcx, r15
        mov     [rax+C_TFALSE], rcx
.rl9:   ret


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
        mov     qword [g_jit_leaoff], 0
        mov     qword [g_jit_leaw], 0
        mov     qword [g_jit_leak], 0
        mov     qword [g_jit_leabr], 0
        mov     qword [g_jit_ndead], 0
        mov     qword [g_jit_cand], 0
        mov     qword [g_jit_cand2], 0
        mov     qword [g_jit_traced], 0
        mov     qword [g_jit_rej1], 0
        mov     qword [g_jit_rej2], 0
        mov     qword [g_jit_budget], 2000000000
        mov     qword [g_jit_fuse_next], -1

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

        ; 块内死存储消除：只消「块内被重写、且期间没人真正读过」的 ldi。
        ; 可折的读（条件跳转的 B 操作数）不算真读；越过落点后常量表被
        ; 清空，可折读退化成真读，由 xarr 标记处理；跳转逃逸用 qnext 判。
        call    v_jit_dce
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
        ; r14 = program memory base = 3rd argument (r8).
        ; Must be captured FIRST: r8 is itself in the register pool
        ; (g_jit_pool), so loading pinned slots below would clobber it.
        ; Not baked in as mov r14, imm64: under -shared=N every user
        ; needs its own scratch, so the caller picks the base.
        mov     r8d, 0x4D               ; mov r14, r8
        call    je_b
        mov     r8d, 0x89
        call    je_b
        mov     r8d, 0xC6
        call    je_b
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
        ; 入口预算闸：只在进内核时查一次，
        ; 不再放在热回边上。
        call    jx_gate
.align32:
        mov     rax, [g_jit_cur]
        sub     rax, rbp
        and     eax, 31
        jz      .aldone
        mov     ecx, 32
        sub     ecx, eax
.alfill:
        mov     r8d, 0x90
        call    je_b
        dec     ecx
        jnz     .alfill
.aldone:
        mov     rcx, [g_jit_start]
        call    jx_flush
        call    je_jmp

        ; ---- 逐格 ----
        mov     r13, [g_jit_start]
.cell:  cmp     r13, [g_jit_end]
        jae     .celld
        cmp     r13, [g_jit_fuse_next]
        jne     .nofuse
        mov     qword [g_jit_fuse_next], -1
        mov     rax, [g_jit_cur]
        sub     rax, rbp
        mov     [g_jit_off+r13*8], rax
        call    jx_bump
        inc     r13
        jmp     .cell
.nofuse:
        mov     rax, [g_jit_cur]
        sub     rax, rbp
        mov     [g_jit_off+r13*8], rax

        ; 回边目标格的格首插预算闸。
        ;
        ; 闸门必须挂在「循环头」而不是「跳转发射器」里：
        ;   - 发射器（jx_cond_to/jx_uncond_to）运行时 r8 正持有条件码，
        ;     且 g_jit_t0 存着跳转目标，插闸会撞坏 fixup 表（实测段错误）；
        ;   - 挂在格首是纯代码生成，不依赖任何运行期寄存器约定。
        ; 频率等于回边频率（bj 循环体本身），直线代码一格都不付。

        ; 跳转落点：从别处进来的入口，常量状态必须清空
        call    v_is_target
        test    rax, rax
        jz      .knc
        call    v_kclear
        ; 跳转落点：上一条 lea 不能被本块的结算合并。落点是另一条入口，
        ; 从那儿进来时那条 lea 根本没执行，把格数并进它的立即数就会漏计
        ; （biz 每轮四个 if 各漏一次）。这里把可合并标记清掉。
        mov     qword [g_jit_leaw], 0
.knc:
        ; 被消除的格：整格不发，但它仍然是一次「执行」（步数要算）
        cmp     qword [g_jit_dead+r13*8], 0
        je      .kb
        ; r14 在这里还没有指向本格（它在 .kb 之后才赋值），
        ; 所以只能按 r13 现算格指针，绝不能读 [r14]。
        mov     rax, r13
        shl     rax, 6
        add     rax, [g_state+G_CELLS]
        cmp     qword [rax+C_OP], OP_MOV
        je      .kdead_mov
        mov     rcx, [rax+C_A]
        mov     rdx, [rax+C_B]
        call    v_kset
        jmp     .kdead_bump
.kdead_mov:
        ; 死 mov 的目标槽值在编译期未知，只能把它的常量状态作废，
        ; 绝不能登记成常量——那会让后续比较折成错误的立即数。
        mov     rcx, [rax+C_A]
        mov     rdx, -1
        call    v_kset
.kdead_bump:
        call    jx_bump
        ; 被消除的 ldi 若正好是回边目标，闸门也必须插在这里。
        ; 否则循环头是 DCE 掉的 ldi 时，整圈都没有预算检查点——
        ; 实测：for 循环的循环头正是 `ldi 10,5`（比较常量被折叠进
        ; cmp 立即数），这条路径绕过了 .kb 之后的闸门，死循环照挂。

        inc     r13
        jmp     .cell
.kb:    call    jx_bump

        mov     r14, r13
        shl     r14, 6
        add     r14, [g_state+G_CELLS]

        ; 回边目标格的格首插预算闸。
        ;
        ; 位置必须是这里（r14 已就绪、且完全在跳转发射器之外）：
        ;   - 发射器里 r8 持有条件码、g_jit_t0 存着跳转目标，插闸会撞坏
        ;     fixup 表（实测段错误）；
        ;   - 也不能放在 .nofuse 处，那里紧跟在 jx_bump 之后、r14 还没
        ;     指向本格，闸门会把一个错的格起点记进 g_jit_off（实测段错误）。
        ; 频率等于回边频率（只在循环头付），直线代码一格都不付。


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
        cmp     rax, OP_LDB
        je      .c_ldb
        cmp     rax, OP_STB
        je      .c_stb
        cmp     rax, OP_LDBI
        je      .c_ldbi
        cmp     rax, OP_STBI
        je      .c_stbi
        cmp     rax, OP_BT
        je      .c_bt
        cmp     rax, OP_BTS
        je      .c_bts
        cmp     rax, OP_BTR
        je      .c_btr
        cmp     rax, OP_BTI
        je      .c_bti
        cmp     rax, OP_BTSI
        je      .c_btsi
        cmp     rax, OP_BTRI
        je      .c_btri
        cmp     rax, OP_DIV
        je      .c_div
        cmp     rax, OP_MOD
        je      .c_mod
        cmp     rax, OP_MODI
        je      .c_modi
        cmp     rax, OP_JMPI
        je      .c_jmpi
        cmp     rax, OP_SHRI
        je      .c_shri
        cmp     rax, OP_SHR
        je      .c_shr
        cmp     rax, OP_ANDI
        je      .c_andi
        ; sys talks to the OS: not inlinable, hand it to the interpreter
        cmp     rax, OP_SYS
        je      .why2
        ; batch 调手写 AVX2 内核，不能内联——但这一格本身可以编。
        ; 以前这里直接 .why2，于是只要程序里有一个 batch 格，**整个程序**
        ; 都退回解释器。sumv 就是这样丢了 6 倍：8 个格子的循环控制每轮
        ; 82 周期，而内核本体只要 13 周期。
        cmp     rax, OP_BATCH
        je      .c_batch
        ; emit / patch 不进内核：它们会重写表本身，而区间内的跳转在编译期
        ; 已经解析成 rel32，改一个字段就可能让整段机器码失效。这类程序
        ; （diff2 那种自演化内核）继续走解释器，收益留给普通热循环。
        cmp     rax, OP_PARFOR
        je      .c_parfor
        cmp     rax, OP_PAREND
        je      .c_parend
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
        ; 回边：本块的步数不单独结算，而是并进回边
        ; 那条已经发出的 lea r9,[r9+K]：这条 lea 在热循环里每轮都要执行，
        ; 把本块的格数直接算进它的立即数，就不用另发一条。
        ; 步数语义不变：只是把两条 lea 合成一条。
        call    jx_flush_merge
        ; 回边预算闸：JIT 原生码里唯一的逐轮停机点。
        ;
        ; 实测过取舍：不插它，biz 从 6.3ms 降到 3.95ms（快 37%），
        ; 但 -nocomp 下的死循环再也停不下来——热触发会走 .hotrecompile
        ; 编出原生码，之后就绕开了宿主侧的预算检查。性能不能拿
        ; 「不终止」来换，所以闸门保留。
        ;
        ; 闸门自身已用 r9 低位做门控（每 256 轮才付一次 cmp），
        ; 逐轮成本只有 test+jnz 两条。
        call    jx_gate_loop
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
.nextc: inc     r13
        ; 下一格是落点时，不必在这里先结算一次。
        ;
        ; 旧做法在落点边界先发一条 lea 把 pend 结掉，进落点后再发一条
        ; 把本格算进去——每轮循环白付一条 lea。而 pend 是「自上次结算
        ; 以来的格数」，本来就会累加；落点之后的第一次结算会把前面那截
        ; 一起结掉，步数语义不变。
        ;
        ; 落点的 leaw 仍要在 .knc 里清掉：那是「上一条 lea 不可合并」的
        ; 标记，从别处直接跳进落点时那条 lea 根本没执行过。
        jmp     .cell
.celld: jmp     .epi

;---------------------------------------------------------------------
;  .const_emit —— 把 A 槽赋成 rax 里的编译期常量
;
;  供常量折叠共用：整格退化成一条赋值，同时登记常量表，
;  让下一格还能继续用立即数读它。
;  in: rax = 常量值 ; r14 = 当前格
;---------------------------------------------------------------------
.const_emit:
        mov     [g_jit_aval], rax       ; 先存，后面 jx_opnd 会动用 rax/rdx
        mov     rdx, rax
        mov     rcx, [r14+C_A]
        call    v_kset
        mov     rcx, [r14+C_A]
        call    jx_opnd
        test    rax, rax
        jz      .ce_store
        mov     rcx, [r14+C_A]
        call    jx_opnd
        test    rax, rax
        jz      .ce_store
        ; 常量进的是寄存器：mov rX, imm64
        mov     r9, rdx
        mov     rdx, [g_jit_aval]
        call    jx_imm64
        jmp     .plain
.ce_store:
        movsxd  rax, edx
        cmp     rax, rdx
        jne     .ce_wide
        mov     r8d, 0x48               ; mov qword [rdi+disp32], imm32
        call    je_b
        mov     r8d, 0xC7
        call    je_b
        mov     r8d, 0x87
        call    je_b
        mov     ecx, dword [g_jit_aval] ; 已是字节位移，不能再 shl 3
        mov     r8d, ecx
        call    je_d
        mov     r8d, dword [g_jit_aval]
        call    je_d
        jmp     .plain
.ce_wide:
        xor     r9, r9
        mov     rdx, [g_jit_aval]
        call    jx_imm64
        xor     r9, r9
        mov     ecx, dword [g_jit_aval]
        mov     r10b, 0x89
        call    jx_rm
        jmp     .plain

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
        ; 槽不在寄存器池里：直接 mov qword [rdi+slot*8], imm。
        ; 旧写法是「movabs rax,imm / mov ecx,slot / mov [r14+rcx*8],rax」
        ; 三条指令 + 一个额外寄存器，而 x86 的 C7 /0 本来就能把 imm32
        ; 直接写进内存。超出 imm32 时才退回旧路径。
        mov     [g_jit_aval], rdx
        movsxd  rax, edx
        cmp     rax, rdx
        jne     .ldi_wide
        mov     r8d, 0x48               ; mov qword [rdi+disp32], imm32
        call    je_b
        mov     r8d, 0xC7
        call    je_b
        mov     r8d, 0x87
        call    je_b
        mov     ecx, dword [g_jit_aval] ; 已是字节位移，不能再 shl 3
        mov     r8d, ecx
        call    je_d
        mov     r8d, dword [r14+C_B]
        call    je_d
        jmp     .plain
.ldi_wide:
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
        ; A 与 B 落在同一个物理寄存器：mov 是恒等的，整格不发码。
        ; biz 里有 `mov 10,4` 这类搬运，槽 10 是临时槽、槽 4 是 tmp，
        ; 两者若都被分配了寄存器且恰为同一个，这条就是白发的。
        cmp     qword [g_jit_ais], 0
        je      .mov_nofuse
        cmp     qword [g_jit_bis], 0
        je      .mov_nofuse
        lea     rax, [r13+1]
        cmp     rax, [g_jit_end]
        jae     .mov_nofuse
        cmp     [r14+C_NEXT], rax
        jne     .mov_nofuse
        cmp     rax, JIT_MAXLOOP
        jae     .mov_nofuse
        cmp     qword [g_jit_target+rax*8], 0
        jne     .mov_nofuse
        mov     rdx, rax
        shl     rdx, 6
        add     rdx, [g_state+G_CELLS]
        cmp     qword [rdx+C_OP], OP_MULI
        jne     .mov_nofuse
        mov     rcx, [rdx+C_A]
        cmp     rcx, [r14+C_A]
        jne     .mov_nofuse
        mov     rcx, [rdx+C_B]
        movsxd  rax, ecx
        cmp     rax, rcx
        jne     .mov_nofuse
        lea     rax, [r13+2]
        cmp     [rdx+C_NEXT], rax
        jne     .mov_nofuse
        mov     r9, [g_jit_aval]
        mov     r11, [g_jit_bval]
        mov     ecx, dword [rdx+C_B]
        call    jx_imulimm
        lea     rax, [r13+1]
        mov     [g_jit_fuse_next], rax
        jmp     .plain
.mov_nofuse:
        cmp     qword [g_jit_ais], 0
        je      .mov_amem
        cmp     qword [g_jit_bis], 0
        je      .mov_ab
        mov     rax, [g_jit_aval]
        cmp     rax, [g_jit_bval]
        je      .plain                  ; 同寄存器，恒等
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
        ; 两个操作数都是块内常量：乘积在编译期算掉，整格退化成一条赋值。
        ; 若不折，像 `c = a * b`（a、b 都是 ldi 常量）在热循环里
        ; 每轮都要 mov+imul 重算一次同一个常量。
        mov     rcx, [r14+C_A]
        call    v_kget
        test    rax, rax
        jz      .bin
        mov     [g_jit_aval], rdx
        mov     rcx, [r14+C_B]
        call    v_kget
        test    rax, rax
        jz      .bin
        mov     rax, rdx
        imul    rax, [g_jit_aval]
        jmp     .const_emit
.bin:   mov     rcx, [r14+C_A]
        mov     rdx, [r14+C_B]
        call    jx_acc
        jmp     .plain

;----------------- addi A, imm64
; 原来这里硬要求立即数放得进 imm32，否则整段窗口重回
; 解释器。实测 `s = s + 0x2545F4914F6CDD1D` 就会触发。
; imm32 范围内继续走短形式；超出时用一个临时位存器
; 装 64 位立即数再加。当前没有空闲注册器
; （rbx/rbp/r8/r10/r11/r13/r15 是槽池，r12 给地址掩码）
; ，所以走一条直接写到槽居存的
; 路：mov rcx, imm64 / add [slot], rcx。比原生多一次访存，
; 但比「整段退回解释器」快一个数量级。
.c_addi:
        mov     rdx, [r14+C_B]
        movsxd  rax, edx
        cmp     rax, rdx
        jne     .addi_wide
        ; ---- 相邻 addi 合并：addi A,k1 / addi A,k2 -> addi A,k1+k2 ----
        ; 格间合并的最简单形态。判据全在编译期：
        ;   - 下一格严格紧接（C_NEXT == 本格+1）
        ;   - 下一格不是跳转落点（否则从别处进来会少算一次）
        ;   - 下一格是 addi，且 A 槽相同
        ;   - 两常数之和放得进 imm32
        ; 被吞掉的那格仍然记步（jx_bump），可回放粒度不变。
        cmp     qword [g_jit_fuse_next], -1
        jne     .addi_nf
        lea     rax, [r13+1]
        cmp     rax, [g_jit_end]
        jae     .addi_nf
        cmp     [r14+C_NEXT], rax
        jne     .addi_nf
        cmp     rax, JIT_MAXLOOP
        jae     .addi_nf
        cmp     qword [g_jit_target+rax*8], 0
        jne     .addi_nf
        mov     rdx, rax
        shl     rdx, 6
        add     rdx, [g_state+G_CELLS]
        cmp     qword [rdx+C_OP], OP_ADDI
        jne     .addi_nf
        mov     rcx, [rdx+C_A]
        cmp     rcx, [r14+C_A]
        jne     .addi_nf
        lea     rax, [r13+2]
        cmp     [rdx+C_NEXT], rax
        jne     .addi_nf
        mov     rcx, [r14+C_B]
        mov     rax, [rdx+C_B]
        add     rcx, rax
        movsxd  rax, ecx
        cmp     rax, rcx
        jne     .addi_nf                ; 和超出 imm32
        mov     [g_jit_utmp], rcx       ; 合并后的常数
        ; 发一条 addi A,k1+k2
        mov     rcx, [r14+C_A]
        call    jx_opnd
        test    rax, rax
        jz      .addi_mem_fused
        mov     r9, rdx
        mov     ecx, dword [g_jit_utmp]
        call    jx_addimm
        lea     rax, [r13+1]
        mov     [g_jit_fuse_next], rax
        jmp     .plain
.addi_mem_fused:
        ; 槽在内存：两次读改写合成一次，仍然值得
        mov     rcx, [r14+C_A]
        call    jx_opnd
        test    rax, rax
        jnz     .addi_nf                ; 其实在寄存器，走上面的路
        mov     [g_jit_aval], rdx
        xor     r9, r9
        mov     ecx, dword [g_jit_aval]
        mov     r10b, 0x8B
        call    jx_rm
        xor     r9, r9
        mov     ecx, dword [g_jit_utmp]
        call    jx_addimm
        xor     r9, r9
        mov     ecx, dword [g_jit_aval]
        mov     r10b, 0x89
        call    jx_rm
        lea     rax, [r13+1]
        mov     [g_jit_fuse_next], rax
        jmp     .plain
.addi_nf:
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

; addi A, imm64：立即数超出 imm32
; mov rcx, imm64 ; add <slot>, rcx。不走内存
; 磁码路径，因为 add [slot], rcx 要单独的 ModRM
; 与 jx_rm 的编码不同（它的目标在 reg 域）。
.addi_wide:
        ; rdx 是立即数，但 jx_opnd 也用 rdx 回址址罢址，
        ; 所以先落盘。
                mov     [g_jit_res], rdx       ; 64 位立即数
        mov     rax, [r14+C_A]
        call    jx_opnd
        test    rax, rax
        jz      .addi_wide_mem
        mov     [g_jit_aval], rdx      ; 寄存器号
        mov     rdx, [g_jit_res]
        call    jx_imm64_rcx           ; mov rcx, imm64
        ; add r/m64, r64：目标在 rm 域（槽寄存器）
        ; ，立即数在 reg 域（rcx）。
        ; jx_rr 的 r9 = reg 域，r11 = rm 域，所以 r9=1、r11=槽。
        mov     r9, 1                   ; rcx = 立即数
        mov     r11, [g_jit_aval]      ; 槽寄存器 = 目标
        mov     r10b, 0x01             ; add r/m64, r64
        call    jx_rr
        jmp     .plain
.addi_wide_mem:
        ; 槽在内存：add qword [基址+槽*8], rcx
        ; 发 add r/m64, r64（0x01），reg 域 = rcx(1)，rm 域 = [rdi+slot*8]
        call    jx_rexw
        mov     r8d, 1
        call    je_b
        ; ModRM: mod=01 reg=001 rm=111 (基址 rdi) -> 0x4F；再跟 disp8
        mov     r8d, 0x4F
        call    je_b
        mov     r8d, dword [r14+C_A]
        shl     r8d, 3
        call    je_b
        jmp     .plain

;----------------- muli A, imm32
.c_muli:
        mov     rdx, [r14+C_B]
        movsxd  rax, edx
        cmp     rax, rdx
        jne     .muli_wide
        ; 乘法两侧都是块内已知常量时，乘积在编译期算掉：
        ; 整格退化成一条 ldi。这是纯 DCE，不发任何运算指令。
        ; （加法/减法方向早就折了；乘法漏了，于是
        ;   `s = s + a*b` 里 a、b 都是常量时，每轮仍要重算一次 5*7。）
        mov     rcx, [r14+C_A]
        call    v_kget
        test    rax, rax
        jz      .muli_nc
        mov     [g_jit_aval], rdx       ; A 的常量值
        mov     rcx, [r14+C_B]
        call    v_kget
        test    rax, rax
        jz      .muli_nc
        mov     rax, rdx
        imul    rax, [g_jit_aval]       ; 编译期乘法
        jmp     .const_emit
.muli_nc:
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

;----------------- muli A, imm64
; imm64: imul r64,r/m64,imm32 cannot encode it, so load the constant
; into rcx first. Register path avoids a store-back; memory path uses
; imul r64, [rdi+disp] directly (0F AF /r allows a memory source).
.muli_wide:
        mov     [g_jit_res], rdx
        mov     rcx, [r14+C_A]
        call    jx_opnd
        test    rax, rax
        jz      .muli_wide_mem
        mov     [g_jit_aval], rdx
        mov     rdx, [g_jit_res]
        call    jx_imm64_rcx
        ; 0F AF /r: dest is the reg field, source is rm. So the slot
        ; register goes in reg (r9) and rcx in rm (r11) -- the opposite
        ; of the 01 /r used by add, where rm is the destination.
        mov     r9, [g_jit_aval]
        mov     r11, 1
        call    jx_imulbf
        jmp     .plain
.muli_wide_mem:
        mov     [g_jit_aval], rdx
        mov     rdx, [g_jit_res]
        call    jx_imm64_rcx
        mov     r9, 0
        mov     ecx, dword [g_jit_aval]
        mov     r10b, 0x8B              ; mov rax, [rdi+disp]
        call    jx_rm
        mov     r9, 0
        mov     r11, 1
        call    jx_imulrr               ; rax *= rcx
        mov     r9, 0
        mov     ecx, dword [g_jit_aval]
        mov     r10b, 0x89              ; mov [rdi+disp], rax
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
        call    jx_flush                ; 必须在 cmp 之前：插在 cmp 与 jcc 之间会拆散宏融合
        mov     rcx, [r14+C_A]
        mov     [g_jit_sa], rcx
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
        ; ---- A 是块内常量（k op B）：把比较反成 B op' k ----
        ; lt 10, 3 这种写法里 A 是 ldi 出来的常量，旧版会为它发一条
        ; movabs 把常量搬进寄存器，再 cmp 寄存器、寄存器。反过来说
        ; k < B 就是 B > k，cmp B, imm32 一条就够，那条 ldi 随即变死码。
        ; 条件码同步换向：jl(82) <-> jg(8F)；je/jne 是相等，不用换。
        cmp     qword [g_jit_ais], 0
        je      .cc_bk
        mov     rcx, [g_jit_sa]
        call    v_kget
        test    rax, rax
        jz      .cc_bk
        mov     rdx, [g_jit_kval+rcx*8]
        movsxd  rax, edx
        cmp     rax, rdx
        jne     .cc_bk                  ; 放不进 imm32
        mov     rax, [g_jit_cc]
        cmp     rax, 0x82               ; jl -> jg
        jne     .cca_noswap
        mov     qword [g_jit_cc], 0x8F
.cca_noswap:
        mov     [g_jit_kval+0], rdx
        cmp     qword [g_jit_bis], 0
        jne     .cca_breg
        mov     r8d, 0x48               ; cmp qword [rdi+disp32], imm32
        call    je_b
        mov     r8d, 0x81
        call    je_b
        mov     r8d, 0xBF
        call    je_b
        mov     r8d, dword [g_jit_bval]
        call    je_d
        mov     r8d, dword [g_jit_kval+0]
        call    je_d
        jmp     .cc_t
.cca_breg:
        mov     r9, [g_jit_bval]
        mov     rdx, [g_jit_kval+0]
        call    jx_cmpimm
        jmp     .cc_t

.cc_bk:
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
        mov     rdx, [g_jit_kval+rcx*8]
        call    jx_cmpimm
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
        ; A += B*T。三操作数形式统一走「安全路径」：
        ;   B -> rax（装载，不毁任何槽）
        ;   imul rax, [T]   （T 在内存时直接吃内存操作数，省一条装载；
        ;                    T 在寄存器时用 imul rax, Rt）
        ;   add A, rax
        ; 绝不用 imul Rb, [T]：那会把 B 所在的槽寄存器当累加目标，
        ; 乘完 B 的旧值就没了 —— 语义是 A 变，B 不能变。
        mov     rcx, [r14+C_B]
        call    jx_load_rax             ; mov rax, B
        mov     rcx, [r14+C_TTRUE]
        call    jx_opnd
        test    rax, rax
        jz      .md_tmem
        mov     r11, rdx
        mov     r9, 0
        call    jx_imulrr               ; imul rax, Rt
        jmp     .md_add
.md_tmem:
        mov     r9, 0
        mov     ecx, edx
        call    jx_imulrm               ; imul rax, [T]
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
        jne     .maddi_wide
        mov     [g_jit_res], rdx
        ; A += B*imm。旧写法是「mov rax,B / imul rax,rax,imm / add A,rax」
        ; 三条；imul 的三操作数形式本来就能直接吃寄存器或内存操作数，
        ; 所以把源直接写进 imul，省掉那条搬运。
        mov     rcx, [r14+C_B]
        call    jx_opnd
        test    rax, rax
        jz      .mdi_mem
        mov     [g_jit_bval], rdx       ; 源在寄存器
        ; A += B*2/4/8 用 lea 一条搞定（A、B 都必须在池里）
        mov     r15, [g_jit_res]
        cmp     r15, 2
        jb      .mdi_imul
        cmp     r15, 8
        ja      .mdi_imul
        mov     rax, r15
        dec     rax
        test    rax, r15                ; 2/4/8 才是 2 的幂
        jnz     .mdi_imul
        mov     rcx, [r14+C_A]
        call    jx_opnd
        test    rax, rax
        jz      .mdi_imul              ; A 在内存：退回 imul 路径
        mov     r9, rdx
        mov     r11, [g_jit_bval]
        call    jx_lea_add
        jmp     .plain
.mdi_small:
        ; k=3/5/9 的 lea 合成试过，**实测输出错误**（biz 138500000 变成负数）。
        ; 根因：jx_lea_add 的契约是 r9 = r9 + r11*k，而 maddi 要的是
        ; A = A + B*k（A、B 是不同槽），把 A 抄进 rax 再 lea 时，
        ; 载入顺序与 r9/r11 的复用有冲突，三步序列产生了错值。
        ; 收益本来也只有 1/4 的端口 1 压力，不值得为此引入语义风险，
        ; 直接退回 imul。要重做请先写对拍测试（含 k=3/5/9 边界值）。
        jmp     .mdi_imul
.mdi_imul:
        mov     r11, [g_jit_bval]
        xor     r9, r9                  ; 目的地 rax
        mov     r15, 0
        mov     ecx, dword [g_jit_res]
        call    jx_imulimm
        jmp     .mdi_add
.mdi_mem:
        ; B 在内存：imul r64, [rdi+disp32], imm32 一条就够，直接走。
        ; （3/5/9 的 lea 合成同一原因作废，见 .mdi_small 的注释。）
        mov     ecx, edx
        mov     edx, dword [g_jit_res]
        call    jx_imulmemimm
        jmp     .mdi_add
.mdi_add:
        mov     rcx, [r14+C_A]
        xor     r15, r15
        call    jx_add_rax
        jmp     .plain

;----------------- 内存类：r14 = 基址（掩码已编成 imm32）
; 生成代码只拿 rax / rcx / rdx 当临时寄存器，它们都不在寄存器池里，
; 所以内存类操作码不会和钉住的槽打架。

;----------------- maddi A, B, imm64
; A += B * imm64. Constant goes to rcx, B to rax, multiply, add back.
.maddi_wide:
        mov     [g_jit_res], rdx
        mov     rcx, [r14+C_B]
        call    jx_load_rax
        mov     rdx, [g_jit_res]
        call    jx_imm64_rcx
        mov     r9, 0
        mov     r11, 1
        call    jx_imulbf
        mov     rcx, [r14+C_A]
        xor     r15, r15
        call    jx_add_rax
        jmp     .plain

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
        ; 直接读进目标槽：目标不在池里（rax）时退回两段式。
        mov     rcx, [r14+C_A]
        mov     rcx, [r14+C_A]
        call    jx_opnd
        test    rax, rax
        jz      .ldw_two
        mov     r9, rdx
        call    jx_memload_r            ; mov Rdst, [r14+rcx*8]
        jmp     .plain
.ldw_two:
        call    jx_memload              ; mov rax, [r14+rcx*8]
        mov     rcx, [r14+C_A]
        xor     r9, r9
        call    jx_sslot
        jmp     .plain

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
        call    jx_gslot_base           ; mov rcx, Ridx + base（一条 lea）
        call    jx_maskrcx
        ; 直接读进目标槽：省掉「读进 rax + 搬运到目标」的第二条。
        ; 目标在池里才有意义——目标落内存时那条读本来就得借 rax。
        mov     rcx, [r14+C_A]
        call    jx_opnd
        test    rax, rax
        jz      .ldax_two
        mov     r9, rdx
        call    jx_memload_r            ; mov Rdst, [r14+rcx*8]
        jmp     .plain
.ldax_two:
        call    jx_memload              ; mov rax, [r14+rcx*8]
        mov     rcx, [r14+C_A]
        xor     r9, r9
        call    jx_sslot
        jmp     .plain


; stax A, (base<<32|idx) : mem[base + Ridx] = A
.c_stax:
        ; 顺序很关键：先取源值，再算地址。
        ; jx_gslot 装载源值时若源不在寄存器池里，会用 `mov ecx, edx`
        ; （jx_rm 的地址寄存器是 rcx）；反过来先算地址就会被它毁掉，
        ; 结果写进 scratch[槽号] 而不是数组元素。
        mov     rcx, [r14+C_A]
        xor     r9, r9
        call    jx_gslot                ; mov rax, A -> 源值
        ; jx_gslot: rax=1 表示源在寄存器 rdx，rax=0 表示源已在 rax 里。
        ; 记下源寄存器，因为下一步算地址会毁掉 rax 与 rcx。
        mov     r11, 0
        test    rax, rax
        jz      .stax_sv
        mov     r11, rdx
.stax_sv:
        mov     [g_jit_stax_v], r11
        mov     rax, [r14+C_B]
        mov     rcx, rax
        shr     rcx, 32
        and     eax, 0FFFFh
        mov     [g_jit_sb], rcx
        mov     rcx, rax
        mov     r9, 1
        call    jx_gslot                ; mov rcx, Ridx
        ; 基址为 0 时不发 add：数组 A/B 各自从 0 和 N 开始，A 的基址
        ; 恒为 0，那条 `add rcx, 0` 是每元素白交的一条。
        cmp     qword [g_jit_sb], 0
        je      .stax_mask
        mov     r8d, 0x48
        call    je_b
        mov     r8d, 0x81
        call    je_b
        mov     r8d, 0xC1
        call    je_b
        mov     r8d, dword [g_jit_sb]
        call    je_d
.stax_mask:
        call    jx_maskrcx
        ; jx_memstore 的源固定是 rax，源若在别的寄存器就搬回来
        mov     r11, [g_jit_stax_v]
        test    r11, r11
        jz      .stax_go
        ; mov rax, rN —— rm 字段是源寄存器，第 4 位必须进 REX.B。
        ; 只写低 3 位会把 r12 编成 rsp（12 & 7 == 4），数组元素就写错了。
        mov     r8d, r11d
        shr     r8d, 3
        and     r8d, 1
        or      r8d, 0x48
        call    je_b
        mov     r8d, 0x89
        call    je_b
        mov     r8d, 0xC0
        mov     eax, r11d
        and     eax, 7
        or      r8d, eax
        call    je_b
.stax_go:
        call    jx_memstore             ; mov [r14+rcx*8], rax
        jmp     .plain

;----------------- ldb A, (base<<32|idx) : A = byte[base*8 + Ridx]
;
; 地址 = base*8 + Ridx。base 是编译期常量（word 号），先左移 3 位
; 编成字节偏移，再叠加。其余与 ldax 完全同构，只是末尾用
; movzx 取一个字节、掩码换成字节视图。
.c_ldb:
        ; -nob：下标与基址都折进寻址，一条 movzx 完成取字节。
        cmp     qword [g_nobounds], 0
        jne     .ldb_sib
.ldb_masked:
        mov     rax, [r14+C_B]
        mov     rcx, rax
        shr     rcx, 32
        shl     rcx, 3                  ; word 号 -> 字节偏移
        and     eax, 0FFFFh
        mov     [g_jit_sb], rcx
        mov     rcx, rax
        mov     r9, 1
        call    jx_gslot                ; mov rcx, Ridx
        cmp     qword [g_jit_sb], 0
        je      .ldb_mask
        mov     r8d, 0x48               ; add rcx, base*8
        call    je_b
        mov     r8d, 0x81
        call    je_b
        mov     r8d, 0xC1
        call    je_b
        mov     r8d, dword [g_jit_sb]
        call    je_d
        jmp     .ldb_mask
.ldb_sib:
        mov     rax, [r14+C_B]
        mov     r11, rax
        shr     r11, 32
        shl     r11, 3                  ; 基址字节偏移
        and     eax, 0FFFFh             ; 下标槽号
        mov     rcx, rax
        call    jx_opnd
        test    rax, rax
        jz      .ldb_masked             ; 下标不在池里
        mov     [g_jit_sb], rdx         ; 索引寄存器（r11 会被 jx_opnd 破坏）
        mov     rcx, [r14+C_A]
        call    jx_opnd
        test    rax, rax
        jz      .ldb_masked             ; 目标不在池里
        mov     r9, rdx                 ; 目标寄存器
        mov     r11, [g_jit_sb]         ; 恢复索引
        mov     rcx, [r14+C_B]
        shr     rcx, 32
        shl     rcx, 3
        call    jx_bmemload_sib
        jmp     .plain
.ldb_mask:
        call    jx_bmaskrcx
        call    jx_bmemload
        mov     rcx, [r14+C_A]
        xor     r9, r9
        call    jx_sslot
        jmp     .plain

;----------------- stb A, (base<<32|idx) : byte[base*8 + Ridx] = A
.c_stb:
        ; 源是块内已知常量时走立即数形态：mov byte [r14+rcx], imm8。
        ; 旧路径要先 movabs 把常量装进寄存器、再 mov reg,reg 搬一次、
        ; 最后才 mov [..], al —— 每条字节写多发两条纯搬运。nsieve 的
        ; 内层筛环每元素一次，这就是 u8 落地后还慢的主因。
        mov     rcx, [r14+C_A]
        call    v_kget
        test    rax, rax
        jnz     .stb_const
        ; 先取源值再算地址：jx_gslot 算地址时用 rcx，会毁掉源。
        mov     rcx, [r14+C_A]
        xor     r9, r9
        call    jx_gslot
        mov     r11, 0
        test    rax, rax
        jz      .stb_sv
        mov     r11, rdx
.stb_sv:
        mov     [g_jit_stax_v], r11
        mov     rax, [r14+C_B]
        mov     rcx, rax
        shr     rcx, 32
        shl     rcx, 3
        and     eax, 0FFFFh
        mov     [g_jit_sb], rcx
        mov     rcx, rax
        mov     r9, 1
        call    jx_gslot_base           ; 下标 + 基址（一条 lea）
        call    jx_bmaskrcx
        ; 源值搬回 rax（jx_bmemstore 的源固定是 al）
        mov     r11, [g_jit_stax_v]
        test    r11, r11
        jz      .stb_go
        mov     r8d, r11d
        shr     r8d, 3
        and     r8d, 1
        or      r8d, 0x48
        call    je_b
        mov     r8d, 0x89
        call    je_b
        mov     r8d, 0xC0
        mov     eax, r11d
        and     eax, 7
        or      r8d, eax
        call    je_b
.stb_go:
        call    jx_bmemstore
        jmp     .plain
.stb_const:
        ; -nob：不做环形掩码，地址可以整段编进指令，于是「基址进 SIB
        ; 位移 + 存立即数」合成一条，省掉内层那条 lea。下标在寄存器里
        ; 是唯一前提（下标是常量时另有 ldbi/stbi 走常量路径）。
        ;
        ; 这里不能顺带把掩码也省掉：掩码要把地址算进一个寄存器才能
        ; 做 and，与 SIB 折叠互斥。两者只能取一个，所以 SIB 折叠留在
        ; -nob 里，默认路径继续保证回绕语义。
        cmp     qword [g_nobounds], 0
        je      .stb_c_masked
        mov     [g_jit_aval], rdx
        mov     rax, [r14+C_B]
        mov     r11, rax
        shr     r11, 32                 ; 基址字节偏移
        shl     r11, 3
        and     eax, 0FFFFh             ; 下标槽号
        mov     rcx, rax
        call    jx_opnd
        test    rax, rax
        jz      .stb_c_masked           ; 下标不在寄存器池：退回通用路径
        mov     r11, rdx                ; 索引寄存器
        mov     rcx, [r14+C_B]
        shr     rcx, 32
        shl     rcx, 3                  ; 基址字节偏移（ecx）
        call    jx_bmemstore_i_sib
        jmp     .plain
.stb_c_masked:
        mov     [g_jit_aval], rdx
        mov     rax, [r14+C_B]
        mov     rcx, rax
        shr     rcx, 32
        shl     rcx, 3
        and     eax, 0FFFFh
        mov     [g_jit_sb], rcx
        mov     rcx, rax
        mov     r9, 1
        call    jx_gslot_base
        call    jx_bmaskrcx
        mov     ecx, dword [g_jit_aval]
        call    jx_bmemstore_i
        jmp     .plain

;----------------- ldbi A, base, imm : A = byte[base*8 + imm]
; 下标是编译期常量（在 C_TTRUE 位）。地址整段编译期可算，直接发
; movzx eax, byte [r14+disp32] 的等价形状：先 ecx = base*8+imm，
; 再掩码（常量下标也走掩码，保持与解释器逐位一致）。
.c_ldbi:
        mov     rcx, [r14+C_B]
        shl     rcx, 3
        add     rcx, [r14+C_TTRUE]
        and     rcx, SCRATCH_W*8-1
        call    jx_ecx_imm              ; mov ecx, imm32
        call    jx_bmemload
        mov     rcx, [r14+C_A]
        xor     r9, r9
        call    jx_sslot
        jmp     .plain

;----------------- stbi A, base, imm : byte[base*8 + imm] = A

.c_stbi:
        mov     rcx, [r14+C_A]
        call    v_kget
        test    rax, rax
        jnz     .stbi_const
        mov     rcx, [r14+C_A]
        xor     r9, r9
        call    jx_gslot                ; mov rax, A
        mov     r11, 0
        test    rax, rax
        jz      .stbi_sv
        mov     r11, rdx
.stbi_sv:
        mov     rcx, [r14+C_B]
        shl     rcx, 3
        add     rcx, [r14+C_TTRUE]
        and     rcx, SCRATCH_W*8-1
        call    jx_ecx_imm
        test    r11, r11
        jz      .stbi_go
        mov     r8d, r11d
        shr     r8d, 3
        and     r8d, 1
        or      r8d, 0x48
        call    je_b
        mov     r8d, 0x89
        call    je_b
        mov     r8d, 0xC0
        mov     eax, r11d
        and     eax, 7
        or      r8d, eax
        call    je_b
.stbi_go:
        call    jx_bmemstore
        jmp     .plain
.stbi_const:
        mov     [g_jit_aval], rdx
        mov     rcx, [r14+C_B]
        shl     rcx, 3
        add     rcx, [r14+C_TTRUE]
        and     rcx, SCRATCH_W*8-1
        call    jx_ecx_imm
        mov     ecx, dword [g_jit_aval]
        call    jx_bmemstore_i
        jmp     .plain


;----------------- 位图：bt / bts / btr
;
; 地址形状与 u8 相同（base<<32|idx），但字节偏移是 idx>>3、位号是 idx&7。
;
; 两条硬约束：
;  1) 不用 bts/btr 内存形态。实测它们是微码指令，nsieve 里比「读字节-
;     移位-写回」慢 3.6 倍。
;  2) 生成的机器码只能用 rax / rcx / rdx / r12 / xmm*。寄存器池是
;     rbx rbp r8 r10 r11 r13 r15，碰其中任何一个都会毁掉钉住的槽。
;     曾经把掩码放进 r13，正好盖掉内层循环索引 j（j = j + i 变成
;     j = mask + i），nsieve 直接死循环。
;
; 源值暂存在 xmm0，因为 r12 留给掩码；地址与掩码一次算完（jx_bitprep）。

; bt A, (base<<32|idx) : A = bit
.c_bt:
        mov     rax, [r14+C_B]
        mov     rcx, rax
        shr     rcx, 32
        shl     rcx, 3
        and     eax, 0FFFFh
        mov     [g_jit_sb], rcx
        mov     rcx, rax
        mov     r9, 1
        call    jx_gslot                ; rcx = Ridx
        call    jx_bitprep              ; r12b = 掩码, rcx = 字节偏移, rdx = Ridx
        call    jx_bmemload             ; movzx eax, byte [r14+rcx]
        mov     r8d, 0x48               ; mov rcx, rdx
        call    je_b
        mov     r8d, 0x89
        call    je_b
        mov     r8d, 0xD1
        call    je_b
        mov     r8d, 0x83               ; and ecx, 7
        call    je_b
        mov     r8d, 0xE1
        call    je_b
        mov     r8d, 7
        call    je_b
        mov     r8d, 0xD3               ; shr eax, cl
        call    je_b
        mov     r8d, 0xE8
        call    je_b
        mov     r8d, 0x83               ; and eax, 1
        call    je_b
        mov     r8d, 0xE0
        call    je_b
        mov     r8d, 1
        call    je_b
        mov     rcx, [r14+C_A]
        xor     r9, r9
        call    jx_sslot
        jmp     .plain

; bts A, (base<<32|idx) : bit = A&1
.c_bts:
        mov     rcx, [r14+C_A]
        xor     r9, r9
        call    jx_gslot                ; rax = 源值
        call    jx_xmm_save             ; movq xmm0, rax
        mov     rax, [r14+C_B]
        mov     rcx, rax
        shr     rcx, 32
        shl     rcx, 3
        and     eax, 0FFFFh
        mov     [g_jit_sb], rcx
        mov     rcx, rax
        mov     r9, 1
        call    jx_gslot                ; rcx = Ridx
        call    jx_bitprep              ; r12b = 掩码, rcx = 字节偏移
        call    jx_xmm_load             ; movq rax, xmm0（源值）
        mov     r8d, 0xA8               ; test al, 1
        call    je_b
        mov     r8d, 1
        call    je_b
        mov     r8b, 0x84               ; jz -> 清位
        call    jx_jcc_over
        mov     r8d, 0x45               ; or byte [r14+rcx], r12b
        call    je_b
        mov     r8d, 0x08
        call    je_b
        mov     r8d, 0x24
        call    je_b
        mov     r8d, 0x0E
        call    je_b
        call    jx_jmpf
        call    jx_jcc_fix
        mov     r8d, 0x41               ; not r12b
        call    je_b
        mov     r8d, 0xF6
        call    je_b
        mov     r8d, 0xD4
        call    je_b
        mov     r8d, 0x45               ; and byte [r14+rcx], r12b
        call    je_b
        mov     r8d, 0x20
        call    je_b
        mov     r8d, 0x24
        call    je_b
        mov     r8d, 0x0E
        call    je_b
        call    jx_jmpf_fix
        jmp     .plain

; btr A, (base<<32|idx) : 无条件清位（不读 A）
.c_btr:
        mov     rax, [r14+C_B]
        mov     rcx, rax
        shr     rcx, 32
        shl     rcx, 3
        and     eax, 0FFFFh
        mov     [g_jit_sb], rcx
        mov     rcx, rax
        mov     r9, 1
        call    jx_gslot
        call    jx_bitprep
        mov     r8d, 0x41               ; not r12b
        call    je_b
        mov     r8d, 0xF6
        call    je_b
        mov     r8d, 0xD4
        call    je_b
        mov     r8d, 0x45               ; and byte [r14+rcx], r12b
        call    je_b
        mov     r8d, 0x20
        call    je_b
        mov     r8d, 0x24
        call    je_b
        mov     r8d, 0x0E
        call    je_b
        jmp     .plain

; bti A, base, imm : A = bit（下标是编译期常量）
.c_bti:
        mov     rcx, [r14+C_B]
        shl     rcx, 3
        mov     rax, [r14+C_TTRUE]
        mov     r11, rax
        shr     r11, 3
        add     rcx, r11
        and     rcx, SCRATCH_W*8-1
        call    jx_ecx_imm
        call    jx_bmemload             ; movzx eax, byte [r14+rcx]
        mov     r11, [r14+C_TTRUE]
        and     r11d, 7
        mov     r8d, 0xC1               ; shr eax, imm8（位号是常量）
        call    je_b
        mov     r8d, 0xE8
        call    je_b
        mov     r8d, r11d
        call    je_b
        mov     r8d, 0x83               ; and eax, 1
        call    je_b
        mov     r8d, 0xE0
        call    je_b
        mov     r8d, 1
        call    je_b
        mov     rcx, [r14+C_A]
        xor     r9, r9
        call    jx_sslot
        jmp     .plain

; btsi A, base, imm : bit = A&1（常量位号 -> 掩码编译期算完）
.c_btsi:
        mov     rcx, [r14+C_A]
        xor     r9, r9
        call    jx_gslot
        call    jx_xmm_save
        mov     r11, [r14+C_TTRUE]
        and     r11d, 7
        mov     ecx, 1
        mov     r8, r11
        shl     rcx, cl
        mov     r8d, 0x41               ; mov r12d, imm32
        call    je_b
        mov     r8d, 0xBC
        call    je_b
        mov     r8d, ecx
        call    je_d
        mov     rcx, [r14+C_B]
        shl     rcx, 3
        mov     r11, [r14+C_TTRUE]
        mov     rax, r11
        shr     rax, 3
        add     rcx, rax
        and     rcx, SCRATCH_W*8-1
        call    jx_ecx_imm
        call    jx_xmm_load
        mov     r8d, 0xA8               ; test al, 1
        call    je_b
        mov     r8d, 1
        call    je_b
        mov     r8b, 0x84
        call    jx_jcc_over
        mov     r8d, 0x45               ; or byte [r14+rcx], r12b
        call    je_b
        mov     r8d, 0x08
        call    je_b
        mov     r8d, 0x24
        call    je_b
        mov     r8d, 0x0E
        call    je_b
        call    jx_jmpf
        call    jx_jcc_fix
        mov     r8d, 0x41               ; not r12b
        call    je_b
        mov     r8d, 0xF6
        call    je_b
        mov     r8d, 0xD4
        call    je_b
        mov     r8d, 0x45               ; and byte [r14+rcx], r12b
        call    je_b
        mov     r8d, 0x20
        call    je_b
        mov     r8d, 0x24
        call    je_b
        mov     r8d, 0x0E
        call    je_b
        call    jx_jmpf_fix
        jmp     .plain

; btri A, base, imm : 无条件清位
.c_btri:
        mov     r11, [r14+C_TTRUE]
        and     r11d, 7
        mov     ecx, 1
        mov     r8, r11
        shl     rcx, cl
        not     ecx                     ; 掩码取反也是编译期常量
        mov     r8d, 0x41               ; mov r12d, imm32
        call    je_b
        mov     r8d, 0xBC
        call    je_b
        mov     r8d, ecx
        call    je_d
        mov     rcx, [r14+C_B]
        shl     rcx, 3
        mov     r11, [r14+C_TTRUE]
        mov     rax, r11
        shr     rax, 3
        add     rcx, rax
        and     rcx, SCRATCH_W*8-1
        call    jx_ecx_imm
        mov     r8d, 0x45               ; and byte [r14+rcx], r12b
        call    je_b
        mov     r8d, 0x20
        call    je_b
        mov     r8d, 0x24
        call    je_b
        mov     r8d, 0x0E
        call    je_b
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
        ; 解释器 h_div/h_mod 用的是 `xor edx,edx; div`（无符号）。JIT
        ; 这里原来写 `cqo; idiv`，于是一个程序在解释器里跑出无符号商、
        ; 一旦热到 tier-up 就变成有符号商——同一个表达式在同一个循环的
        ; 第 1000 轮前后给出两个值（实测 s/8192：2155043438118388 变成
        ; -96756375566859）。这不是「两种模式各有权衡」，是同一个操作码
        ; 的两条路径语义不一致，必须对齐到无符号。
        ;   xor edx, edx   (31 D2)
        ;   div rcx        (48 F7 F1)
        mov     r8d, 0x31
        call    je_b
        mov     r8d, 0xD2
        call    je_b
        mov     r8d, 0x48               ; div rcx
        call    je_b
        mov     r8d, 0xF7
        call    je_b
        mov     r8d, 0xF1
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
;---------------- shr A, imm : A = A >> imm  (unsigned)
; The compiler folds A/2^k into this cell; JIT used to .why2 on it,
; which sent every program containing a division back to the interpreter.
.c_shri:
        mov     rcx, [r14+C_A]
        xor     r9, r9
        call    jx_gslot                ; mov rax, A
        mov     r8d, 0x48               ; shr rax, imm8
        call    je_b
        mov     r8d, 0xC1
        call    je_b
        mov     r8d, 0xE8
        call    je_b
        mov     r8d, dword [r14+C_B]
        and     r8d, 63
        call    je_b
        mov     rcx, [r14+C_A]
        xor     r9, r9
        call    jx_sslot                ; mov A, rax
        jmp     .plain

;---------------- shr A, B : A = A >> B
.c_shr:
        mov     rcx, [r14+C_A]
        xor     r9, r9
        call    jx_gslot                ; mov rax, A
        mov     rcx, [r14+C_B]
        xor     r9, r9
        call    jx_gslot                ; mov rcx, B
        mov     r8d, 0x48               ; shr rax, cl
        call    je_b
        mov     r8d, 0xD3
        call    je_b
        mov     r8d, 0xE8
        call    je_b
        mov     rcx, [r14+C_A]
        xor     r9, r9
        call    jx_sslot
        jmp     .plain

;---------------- andi A, imm : A = A & imm
.c_andi:
        mov     rcx, [r14+C_A]
        xor     r9, r9
        call    jx_gslot                ; mov rax, A
        mov     r11, [r14+C_B]
        mov     rdx, r11
        shr     rdx, 32
        jnz     .c_andi_w
        mov     r8d, 0x48               ; and rax, imm32
        call    je_b
        mov     r8d, 0x25
        call    je_b
        mov     r8d, r11d
        call    je_d
        jmp     .c_andi_s
.c_andi_w:
        mov     r8d, 0x48               ; mov rcx, imm64
        call    je_b
        mov     r8d, 0xB9
        call    je_b
        mov     rdx, r11
        call    je_q
        mov     r8d, 0x48               ; and rax, rcx
        call    je_b
        mov     r8d, 0x21
        call    je_b
        mov     r8d, 0xC8
        call    je_b
.c_andi_s:
        mov     rcx, [r14+C_A]
        xor     r9, r9
        call    jx_sslot
        jmp     .plain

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
        ; A = A % d，无符号语义（与解释器 h_modi 的 `xor edx,edx; div` 一致）。
        ;
        ; 分两步：
        ;   1) 先把除数里的 2 因子提出来。d = dd << t，于是
        ;      floor(A/d) = floor((A>>t)/dd)，一个 shr 就够。
        ;      这一步免费，却把魔法数从 65 位拉回 64 位：d=100 -> dd=25，
        ;      原形式要 mulhi + 修正链共 10 条，现在只要 7 条。
        ;      GCC 对 u64%100 生成的正是这个形状。
        ;   2) 对 dd 用乘逆元：q = floor(A'*m / 2^(64+s))，m = ceil(2^(64+s)/dd)。
        ;      e = m*dd - 2^(64+s) 必然 < dd，只要 e*2^(64-t) <= 2^(64+s)
        ;      商就对一切 A < 2^64 精确。2..200000 内的除数全部有解，
        ;      解不出就退回 div，绝不猜。
        ;
        ; 旧版按 A < 2^31 推判据 —— (i*104729)%997 在 i=23860、A=2.5e9 就
        ; 越界给错值；编译期还用 `shl rax,cl` 求 2^(64+s)，cl>63 时被掩成
        ; mod 64，算出的 m 本身就是错的。现在两步都是精确整数运算。
        mov     rcx, [r14+C_B]
        mov     rax, rcx
        shr     rax, 32
        jnz     .modi_idiv
        cmp     rcx, 2
        jb      .modi_idiv
        mov     [g_jit_t5], rcx         ; d
        xor     r10, r10
.mm_tz: test    rcx, 1
        jnz     .mm_tzd
        shr     rcx, 1
        inc     r10
        jmp     .mm_tz
.mm_tzd:
        mov     [g_jit_mt], r10         ; t
        mov     [g_jit_md], rcx         ; dd
        mov     qword [g_jit_t6], 0     ; s
.mm_s:
        ; ---- q = floor(2^(64+s)/dd)，r = 余数；拆成 2^s 与 2^64 两段算 ----
        mov     rcx, [g_jit_t6]
        mov     rax, 1
        shl     rax, cl                 ; 2^s
        xor     edx, edx
        div     qword [g_jit_md]        ; q0 = 2^s/dd, r0 = 2^s%dd
        mov     r10, rax                ; q0：>0 表示 m >= 2^64
        mov     r11, rdx                ; r0 < dd <= 2^32
        mov     rax, r11
        shl     rax, 32
        xor     edx, edx
        div     qword [g_jit_md]
        mov     r8, rax
        mov     rax, rdx
        shl     rax, 32
        xor     edx, edx
        div     qword [g_jit_md]
        shl     r8, 32
        or      r8, rax                 ; floor(r0*2^64/dd) 的低 64 位
        mov     rax, rdx                ; 余数
        mov     [g_jit_sa], r8          ; m 的低 64 位
        mov     [g_jit_t7], r10         ; m 的高位（0 或 1）
        ; e = (r == 0) ? 0 : dd - r
        xor     r9, r9
        test    rax, rax
        jz      .mm_e
        mov     r9, [g_jit_md]
        sub     r9, rax
        add     qword [g_jit_sa], 1     ; 有余数 -> 向上取整
        adc     qword [g_jit_t7], 0
.mm_e:
        cmp     qword [g_jit_t7], 1
        ja      .mm_next                ; m >= 2^65：放弃这一档
        test    r9, r9
        jz      .mm_ok
        mov     r10, [g_jit_t6]
        add     r10, [g_jit_mt]         ; s + t
        cmp     r10, 62
        jae     .mm_ok
        mov     rcx, r10
        mov     rax, 1
        shl     rax, cl
        cmp     r9, rax
        jbe     .mm_ok
.mm_next:
        inc     qword [g_jit_t6]
        cmp     qword [g_jit_t6], 63
        jb      .mm_s
        jmp     .modi_idiv

.mm_ok:
        mov     rcx, [r14+C_A]
        call    jx_opnd
        test    rax, rax
        jz      .mm_mem
        mov     [g_jit_aval], rdx
        mov     r9, 0                   ; mov rax, R
        mov     r11, [g_jit_aval]
        mov     r10b, 0x8B
        call    jx_rr
        mov     r11, [g_jit_mt]
        test    r11, r11
        jz      .mm_mov_m
        mov     r8d, 0x48               ; shr rax, t   -> A' = A >> t
        call    je_b
        mov     r8d, 0xC1
        call    je_b
        mov     r8d, 0xE8
        call    je_b
        mov     r8d, r11d
        call    je_b
.mm_mov_m:
        ; ---- mov rcx, m（高位为零时用 5 字节的 mov ecx,imm32）----
        mov     r8, [g_jit_sa]
        shr     r8, 32
        jnz     .mm_wide
        mov     r8d, 0xB9
        call    je_b
        mov     r8d, dword [g_jit_sa]
        call    je_d
        jmp     .mm_have_m
.mm_wide:
        mov     r9, 1
        mov     rdx, [g_jit_sa]
        call    jx_imm64

.mm_have_m:
        mov     r8d, 0x48               ; mul rcx -> rdx = mulhi(A',m), rax = low
        call    je_b
        mov     r8d, 0xF7
        call    je_b
        mov     r8d, 0xE1
        call    je_b
        cmp     qword [g_jit_t7], 0
        jne     .mm_add_r

        mov     r8d, 0x48               ; shr rdx, s     （无 add：q 已在 rdx）
        call    je_b
        mov     r8d, 0xC1
        call    je_b
        mov     r8d, 0xEA
        call    je_b
        mov     r8d, dword [g_jit_t6]
        call    je_b
        jmp     .mm_rem_r

.mm_add_r:
        ; m 是 65 位（m = 2^64 + m_low），进到这里的 rdx 是 mulhi(A'*m_low)。
        ; A'*m = A'*m_low + A'*2^64，所以 mulhi(A'*m) = rdx + A'。用 LLVM 的
        ; 等价形式补上那一个 A'：
        ;   t = rdx + ((A' - rdx) >> 1)      （因为 (A'-hi)/2 + hi = (A'+hi)/2）
        ;   q = t >> (s-1)
        ; rdx <= A' 恒成立，右移对正数逻辑/算术等价。
        mov     r9, 0                   ; mov rax, R   (A)
        mov     r11, [g_jit_aval]
        mov     r10b, 0x8B
        call    jx_rr
        mov     r11, [g_jit_mt]
        test    r11, r11
        jz      .mm_add_go
        mov     r8d, 0x48               ; shr rax, t   -> A'
        call    je_b
        mov     r8d, 0xC1
        call    je_b
        mov     r8d, 0xE8
        call    je_b
        mov     r8d, r11d
        call    je_b
.mm_add_go:
        mov     r8d, 0x48               ; sub rax, rdx
        call    je_b
        mov     r8d, 0x29
        call    je_b
        mov     r8d, 0xD0
        call    je_b
        mov     r8d, 0x48               ; shr rax, 1
        call    je_b
        mov     r8d, 0xD1
        call    je_b
        mov     r8d, 0xE8
        call    je_b
        mov     r8d, 0x48               ; add rdx, rax  ->  48 01 C2
        call    je_b
        mov     r8d, 0x01
        call    je_b
        mov     r8d, 0xC2
        call    je_b
        mov     r8d, 0x48               ; shr rdx, s-1
        call    je_b
        mov     r8d, 0xC1
        call    je_b
        mov     r8d, 0xEA
        call    je_b
        mov     r8d, dword [g_jit_t6]
        dec     r8d
        call    je_b

.mm_rem_r:
        ; r = A - q*d（q 在 rdx）。三操作数 imul 把「先装 d 再乘」并成一条。
        ; d 可能是 2^32-1，imm32 会被当有符号数解释，所以超范围时走寄存器。
        mov     r11, [g_jit_t5]
        cmp     r11, 127
        ja      .mm_rem_w32
        mov     r8d, 0x48               ; imul rdx, rdx, imm8
        call    je_b
        mov     r8d, 0x6B
        call    je_b
        mov     r8d, 0xD2
        call    je_b
        mov     r8d, r11d               ; imm8 只占 1 字节，必须 je_b
        call    je_b
        jmp     .mm_rem_sub
.mm_rem_w32:
        cmp     r11, 0x7FFFFFFF
        ja      .mm_rem_reg
        mov     r8d, 0x48               ; imul rdx, rdx, imm32
        call    je_b
        mov     r8d, 0x69
        call    je_b
        mov     r8d, 0xD2
        call    je_b
        mov     r8d, r11d
        call    je_d
        jmp     .mm_rem_sub
.mm_rem_reg:
        mov     r8d, 0xB9               ; mov ecx, d
        call    je_b
        mov     r8d, dword [g_jit_t5]
        call    je_d
        mov     r8d, 0x48               ; imul rdx, rcx
        call    je_b
        mov     r8d, 0x0F
        call    je_b
        mov     r8d, 0xAF
        call    je_b
        mov     r8d, 0xD1
        call    je_b
.mm_rem_sub:
        mov     r9, 2                   ; reg = rdx
        mov     r11, [g_jit_aval]       ; rm  = R (= A)
        mov     r10b, 0x29
        call    jx_rr                   ; sub R, rdx
        jmp     .plain

;----------------- 内存路径：A 不在池里
;
; 生成码只能用 rax / rcx / rdx / r12 / xmm*，没有第三个通用寄存器，
; 所以被除数暂存在 xmm0（mul 不碰它）。
.mm_mem:
        mov     rcx, [r14+C_A]
        xor     r9, r9
        call    jx_gslot                ; mov rax, A
        mov     r8d, 0x66               ; movq xmm0, rax
        call    je_b
        mov     r8d, 0x48
        call    je_b
        mov     r8d, 0x0F
        call    je_b
        mov     r8d, 0x6E
        call    je_b
        mov     r8d, 0xC0
        call    je_b
        mov     r11, [g_jit_mt]
        test    r11, r11
        jz      .mm_mem_m
        mov     r8d, 0x48               ; shr rax, t
        call    je_b
        mov     r8d, 0xC1
        call    je_b
        mov     r8d, 0xE8
        call    je_b
        mov     r8d, r11d
        call    je_b
.mm_mem_m:
        mov     r8, [g_jit_sa]          ; mov rcx, m
        shr     r8, 32
        jnz     .mm_mem_wide
        mov     r8d, 0xB9
        call    je_b
        mov     r8d, dword [g_jit_sa]
        call    je_d
        jmp     .mm_mem_have_m
.mm_mem_wide:
        mov     r9, 1
        mov     rdx, [g_jit_sa]
        call    jx_imm64
.mm_mem_have_m:
        mov     r8d, 0x48               ; mul rcx -> rdx = mulhi
        call    je_b
        mov     r8d, 0xF7
        call    je_b
        mov     r8d, 0xE1
        call    je_b
        cmp     qword [g_jit_t7], 0
        jne     .mm_mem_add
        mov     r8d, 0x48               ; shr rdx, s
        call    je_b
        mov     r8d, 0xC1
        call    je_b
        mov     r8d, 0xEA
        call    je_b
        mov     r8d, dword [g_jit_t6]
        call    je_b
        jmp     .mm_mem_rem
.mm_mem_add:
        mov     r8d, 0x66               ; movq rax, xmm0   (A)
        call    je_b
        mov     r8d, 0x48
        call    je_b
        mov     r8d, 0x0F
        call    je_b
        mov     r8d, 0x7E
        call    je_b
        mov     r8d, 0xC0
        call    je_b
        mov     r11, [g_jit_mt]
        test    r11, r11
        jz      .mm_mem_add_go
        mov     r8d, 0x48               ; shr rax, t
        call    je_b
        mov     r8d, 0xC1
        call    je_b
        mov     r8d, 0xE8
        call    je_b
        mov     r8d, r11d
        call    je_b
.mm_mem_add_go:
        mov     r8d, 0x48               ; sub rax, rdx
        call    je_b
        mov     r8d, 0x29
        call    je_b
        mov     r8d, 0xD0
        call    je_b
        mov     r8d, 0x48               ; shr rax, 1
        call    je_b
        mov     r8d, 0xD1               ; shr %s, 1（D1 /5，不带立即数）
        call    je_b
        mov     r8d, 0xE8
        call    je_b
        mov     r8d, 0x48               ; add rdx, rax
        call    je_b
        mov     r8d, 0x01
        call    je_b
        mov     r8d, 0xC2
        call    je_b
        mov     r8d, 0x48               ; shr rdx, s-1
        call    je_b
        mov     r8d, 0xC1
        call    je_b
        mov     r8d, 0xEA
        call    je_b
        mov     r8d, dword [g_jit_t6]
        dec     r8d
        call    je_b
.mm_mem_rem:
        mov     r11, [g_jit_t5]
        cmp     r11, 127
        ja      .mm_mem_w32
        mov     r8d, 0x48               ; imul rdx, rdx, imm8
        call    je_b
        mov     r8d, 0x6B
        call    je_b
        mov     r8d, 0xD2
        call    je_b
        mov     r8d, r11d
        call    je_b
        jmp     .mm_mem_sub
.mm_mem_w32:
        cmp     r11, 0x7FFFFFFF
        ja      .mm_mem_reg
        mov     r8d, 0x48               ; imul rdx, rdx, imm32
        call    je_b
        mov     r8d, 0x69
        call    je_b
        mov     r8d, 0xD2
        call    je_b
        mov     r8d, r11d
        call    je_d
        jmp     .mm_mem_sub
.mm_mem_reg:
        mov     r8d, 0xB9               ; mov ecx, d
        call    je_b
        mov     r8d, dword [g_jit_t5]
        call    je_d
        mov     r8d, 0x48               ; imul rdx, rcx
        call    je_b
        mov     r8d, 0x0F
        call    je_b
        mov     r8d, 0xAF
        call    je_b
        mov     r8d, 0xD1
        call    je_b
.mm_mem_sub:
        mov     r8d, 0x66               ; movq rax, xmm0   (原始 A)
        call    je_b
        mov     r8d, 0x48
        call    je_b
        mov     r8d, 0x0F
        call    je_b
        mov     r8d, 0x7E
        call    je_b
        mov     r8d, 0xC0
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
        ; 解释器 h_div/h_mod 用的是 `xor edx,edx; div`（无符号）。JIT
        ; 这里原来写 `cqo; idiv`，于是一个程序在解释器里跑出无符号商、
        ; 一旦热到 tier-up 就变成有符号商——同一个表达式在同一个循环的
        ; 第 1000 轮前后给出两个值（实测 s/8192：2155043438118388 变成
        ; -96756375566859）。这不是「两种模式各有权衡」，是同一个操作码
        ; 的两条路径语义不一致，必须对齐到无符号。
        ;   xor edx, edx   (31 D2)
        ;   div rcx        (48 F7 F1)
        mov     r8d, 0x31
        call    je_b
        mov     r8d, 0xD2
        call    je_b
        mov     r8d, 0x48               ; div rcx
        call    je_b
        mov     r8d, 0xF7
        call    je_b
        mov     r8d, 0xF1
        call    je_b
        mov     rcx, [r14+C_A]
        mov     r9, 2                   ; rdx（余数）
        call    jx_sslot
        jmp     .plain

;----------------- jmpi A：跳到 A 槽里放着的格号（按表跳，不是按地址）
;
; 目标格在编译期未知，但它落在已编译区间内时，原生代码完全可以自己跳过去：
; g_jit_off[格号] 记着该格在代码页里的偏移，加上代码页基址就是地址。于是
; jmpi 变成「查表 → 加基址 → jmp」，和传统语言的间接跳转是同一形状。
;
; 目标在区间外（或越界）时才退场，把格号写进 S_JTGT 交回解释器。
; 注意不能像旧版那样无条件退场：diff2 每轮都从这里出去再进来，
; 比纯解释器还慢。
.c_jmpi:
        mov     rcx, [r14+C_A]
        xor     r9, r9
        call    jx_gslot                ; rax = 目标格号
        mov     [g_jit_t4], rax

        ; if (目标 < start) -> slow
        mov     rdx, g_jit_start
        call    jx_cmprax_rip
        mov     r8d, 0x0F
        call    je_b
        mov     r8d, 0x82               ; jb rel32
        call    je_b
        mov     rax, [g_jit_cur]
        mov     [g_jit_t1], rax
        xor     r8d, r8d
        call    je_d

        ; if (目标 >= end) -> slow
        mov     rax, [g_jit_t4]
        mov     rdx, g_jit_end
        call    jx_cmprax_rip
        mov     r8d, 0x0F
        call    je_b
        mov     r8d, 0x83               ; jae rel32
        call    je_b
        mov     rax, [g_jit_cur]
        mov     [g_jit_t2], rax
        xor     r8d, r8d
        call    je_d

        ; ---- 快路：mov rcx, [g_jit_off + 目标*8] / add rcx, 基址 / jmp rcx ----
        ;
        ; 只能用 rax / rcx / rdx / r12：其余 rbx rbp r8 r10 r11 r13 r15
        ; 全是槽池（g_jit_pool），由程序变量住着，动它们等于把变量写烂；
        ; r9 是步数累加器，r14 是 scratch 基址，rdi/rsi 是槽数组和输出游标。
        ;
        ; 旧版这里写成 mov r10 / mov r11，一是踩了槽池（r10=r8 与 r11 各住
        ; 一个变量），二是 ModRM 0x04 的 reg 字段是 000（rax）而不是注释里
        ; 写的 rcx，于是「add rcx, r11」加的是上一次留下的垃圾值，
        ; jmp rcx 直接飞出进程——表现就是「有回边 + jump 变量 = 段错误」。
        call    jx_flush
        mov     r8d, 0x49               ; mov r12, imm64（g_jit_off 表地址）
        call    je_b
        mov     r8d, 0xBC
        call    je_b
        mov     r8, g_jit_off
        call    je_q
        mov     r8d, 0x49               ; mov rcx, [r12+rax*8]
        call    je_b
        mov     r8d, 0x8B
        call    je_b
        mov     r8d, 0x0C               ; mod=00 reg=001(rcx) rm=100(SIB)
        call    je_b
        mov     r8d, 0xC4               ; scale=8 index=rax base=r12
        call    je_b
        mov     r8d, 0x48               ; mov rdx, 代码页基址
        call    je_b
        mov     r8d, 0xBA
        call    je_b
        mov     r8, [g_jit_base]
        call    je_q
        mov     r8d, 0x48               ; add rcx, rdx
        call    je_b
        mov     r8d, 0x01
        call    je_b
        mov     r8d, 0xD1
        call    je_b
        mov     r8d, 0x48               ; jmp rcx
        call    je_b
        mov     r8d, 0xFF
        call    je_b
        mov     r8d, 0xE1
        call    je_b

        ; ---- 慢路：两个条件跳到这里 ----
        mov     rax, [g_jit_cur]
        mov     rcx, [g_jit_t1]
        lea     rdx, [rcx+4]
        sub     rax, rdx
        mov     [rcx], eax
        mov     rax, [g_jit_cur]
        mov     rcx, [g_jit_t2]
        lea     rdx, [rcx+4]
        sub     rax, rdx
        mov     [rcx], eax

        mov     rax, [g_jit_t4]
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

;----------------- batch
;
;  A     = 收结果的槽
;  B     = 内核号（编译期常量）
;  TTRUE = 描述符在 scratch 里的字下标（编译期常量）
;
;  这一格有三处不能照抄普通格子：
;
;  1) batch_tab 在 .data，而代码页是另一次 VirtualAlloc。实测两者相距
\;     超过 2GB，lea rcx,[rip+disp] 只能给 ±2GB，位移会被截断成负数，
;     调用直接飞出去。所以表地址必须走 mov rcx, imm64（48 B9）。
;
;  2) 内核契约允许破坏 r9 r10 r11，而 r10/r11 正是程序变量的常驻槽
;     （g_jit_pool = rbx rbp r8 r10 r11 r13 r15）。不保存就把循环变量
;     写烂。r12 是环形掩码、r14 是 scratch 基址、rdi/rsi 是槽数组与
;     输出游标，都在内核保留集里，不用管。
;
;  3) Win64 要求 call 前 rsp ≡ 0 (mod 16)。生成代码入口处 rsp ≡ 8
;     （call 压了返回地址），所以 push 个数必须是奇数，或补一条
;     sub rsp,8。这里用 5 个 push：r8 r10 r11 r9 + 一个填充。
;
;  这一格本身仍算 1 步：内核内部循环不记账，与解释器口径一致。
;---------------------------------------------------------------------
.c_batch:
        mov     rdx, [r14+C_TTRUE]
        shl     rdx, 3
        mov     r8d, 0x48               ; mov rdx, imm64（描述符字节偏移）
        call    je_b
        mov     r8d, 0xBA
        call    je_b
        mov     r8, rdx
        call    je_q
        mov     r8d, 0x4C               ; add rdx, r14 -> 描述符指针
        call    je_b
        mov     r8d, 0x01
        call    je_b
        mov     r8d, 0xF2
        call    je_b

        ; ---- 借出内核要用的寄存器 ----
        mov     r8d, 0x41               ; push r8
        call    je_b
        mov     r8d, 0x50
        call    je_b
        mov     r8d, 0x41               ; push r10
        call    je_b
        mov     r8d, 0x52
        call    je_b
        mov     r8d, 0x41               ; push r11
        call    je_b
        mov     r8d, 0x53
        call    je_b
        mov     r8d, 0x49               ; mov r11, rdx（描述符挪到 r11）
        call    je_b
                      ; 49 89 D3；写成 4D 会变成 mov r11,r10
        mov     r8d, 0x89
        call    je_b
        mov     r8d, 0xD3
        call    je_b
        mov     r8d, 0x4D               ; mov r8, r14（内核约定：r8 = scratch 基址）
        call    je_b
        mov     r8d, 0x89
        call    je_b
        mov     r8d, 0xF0
        call    je_b
        mov     r8d, 0x48               ; mov rcx, imm64 batch_tab（绝对地址）
        call    je_b
        mov     r8d, 0xB9
        call    je_b
        mov     r8, batch_tab
        call    je_q
        mov     r8d, 0x4C               ; mov rdx, r11（描述符回到 rdx）
        call    je_b
                      ; 4C 89 DA；写成 48 会变成 mov rdx,rbx
        mov     r8d, 0x89
        call    je_b
        mov     r8d, 0xDA
        call    je_b
        call    jx_flush                ; lea r9,[r9+pend]
        mov     r8d, 0x41               ; push r9（步数累加器）
        call    je_b
        mov     r8d, 0x51
        call    je_b
        mov     r8d, 0x48               ; sub rsp, 8（对齐到 16）
        call    je_b
        mov     r8d, 0x83
        call    je_b
        mov     r8d, 0xEC
        call    je_b
        mov     r8d, 8
        call    je_b

        ; mov eax, B：B8+rd 不带 REX.W 时是 imm32 并零扩展到 rax。
        ; 用 48 B8（mov rax, imm64）就必须跟 8 字节立即数，只发 4 字节
        ; 会把后面的指令整段吃掉。
        mov     r8d, 0xB8
        call    je_b
        mov     r11, [r14+C_B]
        mov     r8d, r11d
        call    je_d
        mov     r8d, 0xFF               ; call qword [rcx+rax*8]
        call    je_b
        mov     r8d, 0x14
        call    je_b
        mov     r8d, 0xC1
        call    je_b

        mov     r8d, 0x48               ; add rsp, 8
        call    je_b
        mov     r8d, 0x83
        call    je_b
        mov     r8d, 0xC4
        call    je_b
        mov     r8d, 8
        call    je_b
        mov     r8d, 0x41               ; pop r9
        call    je_b
        mov     r8d, 0x59
        call    je_b
        mov     r8d, 0x41               ; pop r11
        call    je_b
        mov     r8d, 0x5B
        call    je_b
        mov     r8d, 0x41               ; pop r10
        call    je_b
        mov     r8d, 0x5A
        call    je_b
        mov     r8d, 0x41               ; pop r8
        call    je_b
        mov     r8d, 0x58
        call    je_b
        mov     rcx, [r14+C_A]
        xor     r9, r9
        call    jx_sslot                ; mov [rdi+A*8], rax
        jmp     .plain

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
        ; halt 之后没有「下一格」，必须显式回尾声。靠落到下一行是脆的：
        ; 这里后来插进了 parfor/parend，halt 直接落进 .c_parfor 被判死。
        jmp     .epi

;----------------- parfor A, n -> body, exit
;
;  这一格**不能**编进内核。它是调度点：真正的工作是「切块 + 开 worker」，
;  而那件事在 h_parfor 里，要碰线程池、要写 ctx,机器码里做不到。
;
;  第一版把它编成一条 jmp body，结果主路径的整表内核直接把单线程当成
;  一个 worker 跑进循环体，PAREND 去 dec S_PFN（主线程槽里是 0）→ 变成
;  -1 → 永远非零 → 死循环。整表编不了，就退回解释器，让 h_parfor 干活；
;  它自己会另编一段只含 [体首, PAREND] 的内核给 worker 用。
.c_parfor:
        jmp     .why2

;----------------- parend A, step ; NEXT=body, TTRUE=exit
;  i += step ; 剩余轮数-- ; 非零回体首，为零落循环之后。
;
;  轮数存在槽区的 S_PFN 里，不走 ctx：内核契约只给了 rcx(槽)/rdx(出)/r8(内存)，
;  ctx 指针根本进不来。放在槽区是唯一能让 worker 一次调用跑完整块的办法。
.c_parend:
        mov     r9, [r14+C_A]
        mov     [g_jit_sa], r9          ; 槽
        mov     rdx, [r14+C_B]
        mov     [g_jit_sb], rdx         ; 步长
        ; 步长先装进 rcx（mov rcx, imm64），再 add 到槽上。
        ; 不直接发 add Rt, imm32 是因为步长可能超出 imm32。
        mov     rdx, [g_jit_sb]
        call    jx_imm64_rcx
        mov     rcx, [g_jit_sa]
        call    jx_opnd
        test    rax, rax
        jz      .pe_mem
        mov     r11, rdx                ; rm = 槽寄存器
        mov     r9, 1                   ; reg = rcx（步长）
        mov     r10b, 0x01              ; add Rt, rcx
        call    jx_rr
        jmp     .pe_cnt
.pe_mem:
        mov     ecx, edx
        mov     r9, 1
        mov     r10b, 0x01              ; add [rdi+disp], rcx
        call    jx_rm

.pe_cnt:
        ; dec qword [rdi+S_PFN*8]：REX.W + FF /1 + modrm + disp32
        ; modrm = 10 001 111 = 0x8F：mod=10(disp32) reg=001(/1 dec) rm=111(rdi)
        ;
        ; 这条指令有个前提：S_PFN 必须是正的。主线程的整表内核里它也
        ; 会被编进来（见 .c_parfor 的注释），所以 h_parfor 在调内核之前
        ; 一定先把轮数写进去；为零时这里会减成 -1 变成无限循环。
        mov     r8d, 0x48
        call    je_b
        mov     r8d, 0xFF
        call    je_b
        mov     r8d, 0x8F
        call    je_b
        mov     r8d, S_PFN*8
        call    je_d

        ; 回边是这段代码唯一的循环，步数必须先结掉
        call    jx_flush
        mov     rcx, [r14+C_NEXT]
        call    jx_inrange
        test    rax, rax
        jz      .pe_out
        ; jnz rel32 -> 体首
        mov     r8d, 0x0F
        call    je_b
        mov     r8d, 0x85
        call    je_b
        mov     rcx, [r14+C_NEXT]
        push    rcx
        mov     rax, [g_jit_cur]
        sub     rax, [g_jit_base]
        mov     rcx, rax
        pop     rdx
        call    je_fixadd
        xor     r8d, r8d
        call    je_d
.pe_out:
        mov     rcx, [r14+C_TTRUE]
        call    jx_uncond_to
        inc     r13
        jmp     .cell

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

        ; 交给 VirtualProtect 的长度必须是「代码字节数」。
        ; 原来传的是上面算出的 ncells（格数），于是代码一旦跨过一页
        ; （4096 字节）就会执行到没有 PAGEEXECUTE 的页上。
        mov     rcx, rbp
        mov     rdx, [g_jit_used]
        add     rdx, 64
        mov     r8d, 0x20
        lea     r9, [g_jit_t0]
        call    [k_VirtualProtect]

        mov     qword [g_jit_ok], 1
        ; -dumpcode：把这次生成的原生码落盘，供反汇编核对
        cmp     qword [g_dumpcode], 0
        je      .nodump
        call    v_jit_dumpfile
.nodump:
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
;  块内死存储消除：把「装临时常量」的 ldi 消掉
;
;  编译器写出来的格子表长这样：
;
;      ldi 10, 20      ; 常量装进临时槽
;      lt  3, 10       ; 拿它当比较右操作数
;      ...
;      ldi 10, 50      ; 同一个临时槽换个常量
;      lt  3, 10
;
;  槽 10 被读很多次，所以「只读一次」判定会全部落空。真正的规则是块内
;  前向传播：一条 ldi 写进去的值，如果在被下一次重写之前从来没被真正
;  读走，这条 ldi 就是死代码。
;
;  ---- 为什么「可折的读」不算读 ----
;
;  代码生成侧对条件跳转的 B 操作数会折成立即数（v_kget），生成的机器码
;  根本不碰那个槽。所以只要常量表里还留着这个值，读就不消耗寄存器/内存
;  里的内容，ldi 就可以安全消失。
;
;  ---- 四条作废条件 ----
;
;  ① 不可折的读：A 位永远不可折（代码生成只在 B 位折），TTRUE 位也不可
;     折。这类读真的会去读槽，候选立刻作废。
;
;  ② 跨过落点之后再出现的可折读：每到一个跳转落点，代码生成会 v_kclear
;     清空整张常量表，此后本格的 B 读不再折成立即数、而是真去读槽。
;     所以候选越过落点后，可折读要按不可折读处理（xarr 标记）。
;     注意：越过落点本身不判死——落点之后只要没人读这个槽，候选仍然
;     是死代码。biz 的 ldi 10,20 后面紧跟的 maddi 就是落点，但它不读 10。
;
;  ③ 跳转逃逸：候选从 p 出生，q 是 p 之后最近一次写同一个槽的格号
;     （q = 结算点）。若 (p, q) 内有任何格的控制转移能跳到 q 之后，
;     那条路径永远不会执行 q,槽里的旧值会活到 q 后面被读走。
;     所以 maxsucc(c) > q 就作废。
;
;  ④ 没有结算点：q = 0（此后没人再写这个槽），或者 q 出了编译区间。
;     这两种情况都不能证明候选死掉，不结算。
;
;  单遍线性扫描 + 一遍倒扫求 q：n 格只走两遍。旧实现是「每条 ldi 往后
;  重扫到块尾」，O(n^2)，dot 的 16021 格要重扫出 2.5 亿次比较，编译成本
;  远超收益。
;
;    pend2[s] = 该槽在飞的 ldi 格号（-1 = 无）
;    badin[s] = 该候选已被证明有用（不可折读 / 跨落点读 / 跳转逃逸）
;    xarr[s]  = 该候选已经越过至少一个落点（常量表已被清空）
;---------------------------------------------------------------------
v_jit_dce:
        push    rbx
        push    rbp
        push    rsi
        push    rdi
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x28

        mov     r12, [g_hl_n]
        cmp     r12, JIT_MAXLOOP
        jbe     .nn
        mov     r12, JIT_MAXLOOP
.nn:
        mov     rbx, [g_state+G_CELLS]

        ; ---- 清表 ----
        xor     rcx, rcx
.czd:   cmp     rcx, JIT_MAXLOOP
        jae     .czdd
        mov     qword [g_jit_dead+rcx*8], 0
        mov     qword [g_jit_qnext+rcx*8], 0
        inc     rcx
        jmp     .czd
.czdd:  xor     rcx, rcx
.cz2:   cmp     rcx, JIT_NSLOT
        jae     .cz2d
        mov     qword [g_jit_pend2+rcx*8], -1
        mov     qword [g_jit_badin+rcx*8], 0
        mov     qword [g_jit_xarr+rcx*8], 0
        mov     qword [g_jit_nw+rcx*8], 0
        inc     rcx
        jmp     .cz2
.cz2d:

        ;-----------------------------------------------------------------
        ;  倒扫：qnext[c] = c 之后最近一次「写 A 位」的格号（0 = 没有）
        ;-----------------------------------------------------------------
        mov     r13, r12
.bk:    test    r13, r13
        jz      .bkd
        dec     r13
        mov     r14, r13
        shl     r14, 6
        add     r14, rbx
        mov     rax, [r14+C_OP]
        mov     [g_jit_ccop], rax
        cmp     rax, OP_LDI
        je      .bkq
        cmp     rax, OP_MOV
        jne     .bkupd
.bkq:   mov     rcx, [r14+C_A]
        cmp     rcx, JIT_NSLOT
        jae     .bkupd
        mov     rdx, [g_jit_nw+rcx*8]
        mov     [g_jit_qnext+r13*8], rdx
.bkupd: mov     rax, [g_jit_ccop]
        call    .is_writer
        test    rax, rax
        jz      .bkn
        mov     rcx, [r14+C_A]
        cmp     rcx, JIT_NSLOT
        jae     .bkn
        mov     [g_jit_nw+rcx*8], r13
.bkn:   jmp     .bk
.bkd:

        ;-----------------------------------------------------------------
        ;  正扫
        ;-----------------------------------------------------------------
        mov     r13, [g_jit_start]
.fs:    cmp     r13, r12
        jae     .fsd
        cmp     r13, [g_jit_end]
        jae     .fsd
        mov     r14, r13
        shl     r14, 6
        add     r14, rbx
        mov     rax, [r14+C_OP]
        mov     [g_jit_ccop], rax

        ; ---- maxsucc -> rbp
        mov     rbp, [r14+C_NEXT]
        cmp     rax, OP_JZ
        je      .br
        cmp     rax, OP_JNZ
        je      .br
        cmp     rax, OP_LT
        je      .br
        cmp     rax, OP_HALT
        jne     .ms1
        xor     ebp, ebp
        jmp     .ms1
.br:    mov     rdx, [r14+C_TTRUE]
        cmp     rdx, rbp
        jbe     .br2
        mov     rbp, rdx
.br2:   mov     rdx, [r14+C_TFALSE]
        cmp     rdx, rbp
        jbe     .ms1
        mov     rbp, rdx
.ms1:
        ; ---- 动态/上下文切换类：目标不可预测，候选全灭
        cmp     qword [g_jit_ccop], OP_JMPI
        je      .kill
        cmp     qword [g_jit_ccop], OP_HALT
        je      .kill
        cmp     qword [g_jit_ccop], OP_SAVE
        je      .kill
        cmp     qword [g_jit_ccop], OP_EMIT
        je      .kill
        cmp     qword [g_jit_ccop], OP_PATCH
        je      .kill
        ; par for：PARFOR 的 B 是上界槽而不是立即数，PAREND 的 B 是步长；
        ; 两者的控制流都不走普通 next 链，一律当成边界，候选全灭。
        cmp     qword [g_jit_ccop], OP_PARFOR
        je      .kill
        cmp     qword [g_jit_ccop], OP_PAREND
        jne     .ntg
.kill:  call    .kill_all
        jmp     .dnext

.ntg:   ; ---- 落点：常量表被清空，在飞候选标记「跨过落点」
        cmp     r13, JIT_MAXLOOP
        jae     .esc
        cmp     qword [g_jit_target+r13*8], 0
        je      .esc
        xor     rcx, rcx
.tg:    cmp     rcx, JIT_NSLOT
        jae     .esc
        cmp     qword [g_jit_pend2+rcx*8], -1
        je      .tgn
        mov     qword [g_jit_xarr+rcx*8], 1
.tgn:   inc     rcx
        jmp     .tg

.esc:   ; ---- 跳转逃逸：能跳到结算点之后的路，让候选活到 q 后面
        test    rbp, rbp
        jz      .knott
        xor     rcx, rcx
.es:    cmp     rcx, JIT_NSLOT
        jae     .knott
        mov     rdx, [g_jit_pend2+rcx*8]
        cmp     rdx, -1
        je      .esn
        mov     rax, [g_jit_qnext+rdx*8]
        test    rax, rax
        jz      .esbad
        cmp     rax, r13
        je      .esn                    ; 本格就是结算点：它自己会覆盖旧值
        cmp     rbp, rax
        jbe     .esn
.esbad: mov     qword [g_jit_badin+rcx*8], 1
.esn:   inc     rcx
        jmp     .es

.knott:
        ; ---- A 位：先读后写或纯写
        mov     rax, [g_jit_ccop]
        call    .is_writer
        test    rax, rax
        jz      .rd_a
        mov     rcx, [r14+C_A]
        cmp     rcx, JIT_NSLOT
        jae     .rd_a
        mov     r15, rcx
        mov     rax, [g_jit_ccop]
        call    .a_also_src
        test    rax, rax
        jz      .wr_settle
        cmp     qword [g_jit_pend2+r15*8], -1
        je      .wr_settle
        mov     qword [g_jit_badin+r15*8], 1
.wr_settle:
        mov     rdx, [g_jit_pend2+r15*8]
        cmp     rdx, -1
        je      .wr_new
        cmp     qword [g_jit_badin+r15*8], 0
        jne     .wr_new
        cmp     qword [g_jit_qnext+rdx*8], r13
        jne     .wr_new
        mov     qword [g_jit_dead+rdx*8], 1
        inc     qword [g_jit_ndead]
.wr_new:
        mov     qword [g_jit_pend2+r15*8], -1
        mov     qword [g_jit_badin+r15*8], 0
        mov     qword [g_jit_xarr+r15*8], 0
        cmp     qword [g_jit_ccop], OP_LDI
        je      .wr_ldi
        ; mov A, B 的 A 位也是「纯写」，同样可以是死存储：
        ;   mov 10, 4        <- 槽 10 是临时槽
        ;   ldi 10, 20       <- 下一格就覆盖，中间没人读
        ; 和 ldi 的区别在于 mov 的值在编译期未知，读侧折不了——
        ; 所以把 xarr 直接置 1：任何「可折读」对它都按真读处理
        ; （见 .rd_a / .rd_b 里的 xarr 判据），绝不会误删。
        cmp     qword [g_jit_ccop], OP_MOV
        jne     .rd_a
        mov     [g_jit_pend2+r15*8], r13
        mov     qword [g_jit_xarr+r15*8], 1
        inc     qword [g_jit_cand]
        jmp     .rd_a
.wr_ldi:
        mov     rdx, [r14+C_B]
        movsxd  rax, edx
        cmp     rax, rdx
        jne     .rd_a                  ; 放不进 imm32，读侧折不了
        mov     [g_jit_pend2+r15*8], r13
        inc     qword [g_jit_cand]

.rd_a:  ; ---- A 位读
        ; 比较类的 A 位也能折（k < b 编成 b > k），所以这里按 B 位那套
        ; 判据放行，ldi 才能被认定成死码删掉。
        mov     rax, [g_jit_ccop]
        call    .reads_a
        test    rax, rax
        jz      .rd_b
        mov     rcx, [r14+C_A]
        mov     rax, [g_jit_ccop]
        call    .foldable_a
        test    rax, rax
        jz      .rd_a_bad
        cmp     rcx, JIT_NSLOT
        jae     .rd_b
        cmp     qword [g_jit_pend2+rcx*8], -1
        je      .rd_b
        cmp     qword [g_jit_xarr+rcx*8], 0
        jne     .rd_a_bad              ; 跨过落点，常量表已清
        jmp     .rd_b
.rd_a_bad:
        call    .mark_bad

.rd_b:  ; ---- B 位读（比较类可折）
        mov     rax, [g_jit_ccop]
        call    .reads_b
        test    rax, rax
        jz      .rd_t
        mov     rcx, [r14+C_B]
        mov     rax, [g_jit_ccop]
        call    .foldable_b
        test    rax, rax
        jz      .rd_b_arr
        cmp     rcx, JIT_NSLOT
        jae     .rd_t
        cmp     qword [g_jit_pend2+rcx*8], -1
        je      .rd_t
        cmp     qword [g_jit_xarr+rcx*8], 0
        jne     .rd_b_bad              ; 跨过落点后不再折，退化成真读
        jmp     .rd_t
.rd_b_bad:
        call    .mark_bad
        jmp     .rd_t

.rd_b_arr:
        ; 数组类（ldax/stax/ldb/stb/bt/bts/btr）的 B 位是打包值
        ; (base<<32 | 下标槽)，下标槽藏在低 16 位。直接拿打包值去比
        ; JIT_NSLOT 永远越界，于是「装下标的 ldi」被当成死代码删掉，
        ; 地址就沿用了上一个残留值——base=0 时打包值恰好等于槽号，
        ; 所以只有带真实基址的数组（age[1] 这种）才会暴露。
        and     ecx, 0FFFFh
        call    .mark_bad

.rd_t:  ; ---- TTRUE 位读（只有 madd；maddi 的 TTRUE 是立即数）
        cmp     qword [g_jit_ccop], OP_MADD
        jne     .dnext
        mov     rcx, [r14+C_TTRUE]
        call    .mark_bad

.dnext: inc     r13
        jmp     .fs
.fsd:
        add     rsp, 0x28
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rdi
        pop     rsi
        pop     rbp
        pop     rbx
        ret

; 在飞候选全部作废
.kill_all:
        xor     rcx, rcx
.ka:    cmp     rcx, JIT_NSLOT
        jae     .kad
        mov     qword [g_jit_pend2+rcx*8], -1
        mov     qword [g_jit_badin+rcx*8], 0
        mov     qword [g_jit_xarr+rcx*8], 0
        inc     rcx
        jmp     .ka
.kad:   ret

; rcx = 槽号：该槽出现了真正读走槽值的格
.mark_bad:
        cmp     rcx, JIT_NSLOT
        jae     .mb_ret
        cmp     qword [g_jit_pend2+rcx*8], -1
        je      .mb_ret
        mov     qword [g_jit_badin+rcx*8], 1
.mb_ret: ret

; rax = 操作码 -> rax = 1 若 A 位是目的地
.is_writer:
        cmp     rax, OP_LDI
        je      .iw_y
        cmp     rax, OP_MOV
        je      .iw_y
        cmp     rax, OP_ADD
        je      .iw_y
        cmp     rax, OP_SUB
        je      .iw_y
        cmp     rax, OP_MUL
        je      .iw_y
        cmp     rax, OP_ADDI
        je      .iw_y
        cmp     rax, OP_MULI
        je      .iw_y
        cmp     rax, OP_INC
        je      .iw_y
        cmp     rax, OP_DEC
        je      .iw_y
        cmp     rax, OP_DIV
        je      .iw_y
        cmp     rax, OP_MOD
        je      .iw_y
        cmp     rax, OP_MODI
        je      .iw_y
        cmp     rax, OP_LDW
        je      .iw_y
        cmp     rax, OP_LDA
        je      .iw_y
        cmp     rax, OP_LDAX
        je      .iw_y
        cmp     rax, OP_MADD
        je      .iw_y
        cmp     rax, OP_MADDI
        je      .iw_y
        ; 字节数组：ldb / ldbi 写 A 位；stb / stbi 不写 A（A 是被存的值）。
        ; 漏掉 ldb 会把它的结果当成「无写入者」，进而消掉前一条 ldi——
        ; 表现为 print a[i] 恒输出循环上界，而 print a[0] 正确。
        cmp     rax, OP_LDB
        je      .iw_y
        cmp     rax, OP_LDBI
        je      .iw_y
        ; 位图：bt / bti 写 A 位（A 收结果），bts / btsi / btr / btri 不写 A。
        cmp     rax, OP_BT
        je      .iw_y
        cmp     rax, OP_BTI
        je      .iw_y
        xor     eax, eax
        ret
.iw_y:  mov     eax, 1
        ret

; rax = 操作码 -> rax = 1 若 A 位同时是源（先读后写）
;
; 漏掉任何一个都会把 A 的初始值当成死代码消掉。adDi/muli/modi 曾经
; 就漏在这里：core.vy 的 ldi 5,4 后面紧跟 muli 5，于是初始值被消，
; 整个 LCG 链算错。
.a_also_src:
        cmp     rax, OP_ADD
        je      .as_y
        cmp     rax, OP_SUB
        je      .as_y
        cmp     rax, OP_MUL
        je      .as_y
        cmp     rax, OP_DIV
        je      .as_y
        cmp     rax, OP_MOD
        je      .as_y
        cmp     rax, OP_ADDI
        je      .as_y
        cmp     rax, OP_MULI
        je      .as_y
        cmp     rax, OP_MODI
        je      .as_y
        cmp     rax, OP_MADD
        je      .as_y
        cmp     rax, OP_MADDI
        je      .as_y
        cmp     rax, OP_INC
        je      .as_y
        cmp     rax, OP_DEC
        je      .as_y
        xor     eax, eax
        ret
.as_y:  mov     eax, 1
        ret

; rax = 操作码 -> rax = 1 若读 A 位。
; stw/ldiw 的 A 位是地址槽（jx_gslot 真的会读它），算读。
.reads_a:
        cmp     rax, OP_LT
        je      .ra_y
        cmp     rax, OP_JZ
        je      .ra_y
        cmp     rax, OP_JNZ
        je      .ra_y
        cmp     rax, OP_ADD
        je      .ra_y
        cmp     rax, OP_SUB
        je      .ra_y
        cmp     rax, OP_MUL
        je      .ra_y
        cmp     rax, OP_DIV
        je      .ra_y
        cmp     rax, OP_MOD
        je      .ra_y
        cmp     rax, OP_MADD
        je      .ra_y
        cmp     rax, OP_INC
        je      .ra_y
        cmp     rax, OP_DEC
        je      .ra_y
        cmp     rax, OP_STA
        je      .ra_y
        cmp     rax, OP_STAX
        je      .ra_y
        cmp     rax, OP_STW
        je      .ra_y
        ; 字节数组的写：A 位是被存的值，算读。漏掉会让前一条 ldi 被
        ; DCE 删掉，表现为 `a[i] = 7` 之后读回 0。
        cmp     rax, OP_STB
        je      .ra_y
        cmp     rax, OP_STBI
        je      .ra_y
        ; 位图的写：bts / btsi 的 A 是被写进去的值，算读。
        cmp     rax, OP_BTS
        je      .ra_y
        cmp     rax, OP_BTSI
        je      .ra_y
        cmp     rax, OP_LDIW
        je      .ra_y
        cmp     rax, OP_OUT
        je      .ra_y
        xor     eax, eax
        ret
.ra_y:  mov     eax, 1
        ret

; rax = 操作码 -> rax = 1 若读 B 位。
; lda/sta 的 B 是编译期地址常数、ldax/stax 的 B 是 base<<32|idx、
; ldiw 的 B 是立即数，都不是槽号，不在此列。
.reads_b:
        cmp     rax, OP_LT
        je      .rb_y
        cmp     rax, OP_JZ
        je      .rb_y
        cmp     rax, OP_JNZ
        je      .rb_y
        cmp     rax, OP_ADD
        je      .rb_y
        cmp     rax, OP_SUB
        je      .rb_y
        cmp     rax, OP_MUL
        je      .rb_y
        cmp     rax, OP_DIV
        je      .rb_y
        cmp     rax, OP_MOD
        je      .rb_y
        cmp     rax, OP_MOV
        je      .rb_y
        cmp     rax, OP_MADD
        je      .rb_y
        cmp     rax, OP_LDW
        je      .rb_y
        cmp     rax, OP_STW
        je      .rb_y
        ; 数组类的 B 位是 (base<<32 | 下标槽)，下标槽真的被读。
        ; 漏掉这一组会把「装下标的 ldi」当死代码删掉，于是地址算成
        ; 上一个残留值：b[5]=0 写到了 b[1] 上（base=0 时打包值和槽号
        ; 长得一模一样，掩码不掉）。u8 / 位图都吃这一条。
        cmp     rax, OP_LDAX
        je      .rb_y
        cmp     rax, OP_STAX
        je      .rb_y
        cmp     rax, OP_LDB
        je      .rb_y
        cmp     rax, OP_STB
        je      .rb_y
        cmp     rax, OP_BT
        je      .rb_y
        cmp     rax, OP_BTS
        je      .rb_y
        cmp     rax, OP_BTR
        je      .rb_y
        xor     eax, eax
        ret
.rb_y:  mov     eax, 1
        ret

; rax = 操作码 -> rax = 1 若 B 位的读能吃立即数（只有融合比较类）
.foldable_a:
        cmp     rax, OP_LT
        je      .fa_y
        cmp     rax, OP_JZ
        je      .fa_y
        cmp     rax, OP_JNZ
        je      .fa_y
        ; u8 写入：A 位是被存的值，而发码器有立即数形态
        ; （stb -> mov byte [mem],imm8）。把它算作可折，前面那条
        ; `ldi 槽,0` 才能被 DCE 删掉。漏在这里的代价是 nsieve
        ; 内层每元素多发一条 `movabs $0,rbp`（实测 18%）。
        ;
        ; 位图的 bts/btsi 不能列进来：它生成的码是
        ; test al,1 / jz / or byte[..],r12b 这类分支形态，源值必须
        ; 先在寄存器里备好，没有立即数版本。曾经误列过，结果 ldi 被
        ; 删、bts 读到垃圾，nsieve_bit 输出全错。
        cmp     rax, OP_STB
        je      .fa_y
        cmp     rax, OP_STBI
        je      .fa_y
        xor     eax, eax
        ret
.fa_y:  mov     eax, 1
        ret


.foldable_b:
        cmp     rax, OP_LT
        je      .fb_y
        cmp     rax, OP_JZ
        je      .fb_y
        cmp     rax, OP_JNZ
        je      .fb_y
        xor     eax, eax
        ret
.fb_y:  mov     eax, 1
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
        xor     r13, r13
.mzc:   cmp     r13, JIT_MAXLOOP
        jae     .mzcd
        mov     qword [g_jit_backedge+r13*8], 0
        inc     r13
        jmp     .mzc
.mzcd:  mov     rbx, [g_state+G_CELLS]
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
        je      .mj2
        ; par for：体首和循环之后都是落点；PAREND 的回边目标和退出目标同理。
        cmp     rax, OP_PARFOR
        je      .mj2
        cmp     rax, OP_PAREND
        jne     .msn
        mov     rcx, [r14+C_NEXT]
        call    .set
        mov     rcx, [r14+C_TTRUE]
        call    .set
        jmp     .msn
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
        ; 回边判据：目标格严格小于当前格。只有回边目标才需要在格首插
        ; 预算闸——直线代码一辈子只走一遍，插了就是纯开销。
        cmp     rcx, r13
        jae     .sr
        mov     qword [g_jit_backedge+rcx*8], 1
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
        ; rdx = 输出游标，由调用方传。
        ; 必须在第一条指令就存起来：下面的 v_tsc 会把
        ; rcx/rdx 写烂，而 rdx 是单一不可恢复的通道。
        mov     [g_jit_outcur], rdx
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
        ; -bench=N：同一份机器码在进程内重复跑 N 次，只把最后一次的结果
        ; 留下。进程启动、页错误、频率爬升这些一次性成本只摊在第一次上，
        ; 于是 2 ms 级的循环可以从「每次都重启进程」的 ±20% 抖动里救出来。
        ; 计数器必须放内存：内核把 rbp/rbx/r13/r15 全当寄存器池槽用，
        ; 调用返回后寄存器里的计数已经不可信（第一版就是用 rbp 计数的，
        ; 结果循环永远不结束）。
        mov     rax, [g_bench_n]
        mov     [g_bench_i], rax
        test    rax, rax
        jz      .b1
.bN:    ; 内核出口会把 S_HALT 置 1、把 S_OUT 推进，第二趟一开始
        ; 就会看见「已停机」。每次重跑前把系统槽和程序槽恢复成
        ; 首次运行的初态（halt 标志与非 -1 的槽位），否则会空转。
        mov     rdi, [g_state+G_SLOTBASE]
        mov     qword [rdi+S_HALT*8], 0
        mov     qword [rdi+S_JTGT*8], -1
        mov     rdx, [g_state+G_OUTBUF]
        mov     [rdi+S_OUT*8], rdx
        mov     rcx, [g_state+G_SLOTBASE]
        mov     rdx, [g_state+G_OUTBUF]
        mov     r8, [g_scratch]
        call    qword [g_jit_code]
        mov     [g_jit_res], rax
        dec     qword [g_bench_i]
        jnz     .bN
        jmp     .bdone
.b1:    mov     rdx, [g_jit_outcur]
        mov     rcx, [g_state+G_SLOTBASE]
        ; 输出游标由调用方给：热区重入时必须接着
        ; 上一段继续写，从头写会覆掉已打印的值。
        ; rdx 已由调用方按当前游标设好。
        mov     r8, [g_scratch]
        call    qword [g_jit_code]
        mov     [g_jit_res], rax
.bdone:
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
;---------------------------------------------------------------------
;  -dumpcode: 把生成的机器码写到文件，供 objdump 核对
;---------------------------------------------------------------------
v_jit_dumpfile:
        push    rbx
        sub     rsp, 0x60
        lea     rcx, [s_dumppath]
        mov     edx, 40000000h
        mov     r8d, 2
        xor     r9d, r9d
        mov     qword [rsp+0x20], 2
        mov     qword [rsp+0x28], 80h
        mov     qword [rsp+0x30], 2
        call    [k_CreateFileA]
        cmp     rax, -1
        je      .dd
        mov     rbx, rax
        mov     rcx, rbx
        mov     rdx, [g_jit_code]
        mov     r8, [g_jit_used]
        lea     r9, [rsp+0x40]
        mov     qword [rsp+0x20], 0
        call    [k_WriteFile]
        mov     rcx, rbx
        call    [k_CloseHandle]
.dd:    add     rsp, 0x60
        pop     rbx
        ret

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
        mov     rdx, [g_jit_cand]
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
        ; 内核自身的时间与编译/初始化时间分开报，否则「每格多少
        ; 纳秒」会被一次性编译成本带偏（大表尤其明显）。
        lea     rcx, [s_k_jitr]
        mov     rdx, [g_jit_runs]
        call    v_kv
        lea     rcx, [s_k_jitcyc]
        mov     rdx, [g_jit_cyc]
        call    v_kv
        mov     rax, [g_jit_cyc]
        test    rax, rax
        jz      .nout
        mov     rcx, 1000000000
        mul     rcx                     ; 纳秒 = cycles * 1e9 / tsc_hz
        mov     rcx, [g_state+G_TSC_HZ]
        test    rcx, rcx
        jz      .nout
        div     rcx
        lea     rcx, [s_k_jitns]
        mov     rdx, rax
        call    v_kv
.nout: jmp     .out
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
