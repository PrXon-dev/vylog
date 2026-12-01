;=====================================================================
;  Vylog 64  —  集象语言运行时与编译器
;  FASM / Windows x64 (Win64 ABI)
;
;  ------------------------------------------------------------------
;  这份文件就是语言规范。
;
;  1. 程序 = 一张格子表。每格 64 字节，正好一条 cache line。
;     没有对象，没有指针图，运行时不做符号查找。
;     程序只能在这张表上走。
;
;  2. 位置是格号，不是内存地址。跳转 = 改写格号。越界 = 非法。
;
;  3. 顺序执行：C_NEXT 指向下一格。
;     静态跳转：编译器把目标格号直接写进 C_NEXT。
;     动态条件跳转：从 C_TTRUE / C_TFALSE 两个格号里选一个。
;     ——"根据动态条件跳转到表格上的顺序点，一格格的跳"。
;
;  4. 主循环是一张可写的处理器表 op_table（.data 段）。
;     换掉某操作码的处理器 = 就地改写这门语言的语义。
;     编译期的查表结果被摊平进格子：标签已变成格号，不留符号。
;
;  5. 倍数兜底：每次 save 只做 C_VER+1，历史顺序追加，永不覆写。
;
;  格布局 (64 B)
;     +0  C_OP    操作码
;     +8  C_A     操作数 A（寄存器号）
;     +16 C_B     操作数 B（寄存器号或立即数）
;     +24 C_NEXT  下一格格号
;     +32 C_VER   版本号（只 +1）
;     +40 C_TTRUE 条件为真的目标格号
;     +48 C_TFALSE条件为假的目标格号
;     +56 C_AUX   预留
;=====================================================================

format PE64 CONSOLE
entry start

CELL_SIZE   = 64
C_OP        = 0
C_A        = 8
C_B        = 16
C_NEXT      = 24
C_VER      = 32
C_TTRUE    = 40
C_TFALSE   = 48
C_AUX       = 56

NSLOT       = 16            ; r0..r15, all visible to the program
NSYS        = 7             ; runtime-private slots, carved off past the user's own
                            ; 6 个是老系统槽，第 7 个（S_PFN）给 par for 的
                            ; JIT 内核记「本块还剩几轮」——内核契约只传了
                            ; rcx/rdx/r8，拿不到 ctx 指针，只能借槽区传。
MAX_CELLS   = 1 SHL 14
MAX_LABELS  = 512
MAX_OUTS    = 1 SHL 18
MAX_INPUT   = 1 SHL 20      ; 1048576 rows = 8 MB; divides by 8 cores into 131072 each
MAX_WORKERS = 8
MAX_SRC     = 1 SHL 20
MAX_STEPS   = 1 SHL 24
MAX_HIST    = 1 SHL 20      ; per-thread; 16 MB each, 8 threads = 128 MB
MAX_CHUNK   = 1 SHL 20
SCRATCH_W   = 1 SHL 22      ; 4M words (32 MB) of program-visible memory per core.
                            ; 沿革：64K 字（512 KB）→ 1M 字（8 MB）→ 4M 字（32 MB）。
                            ; 1M 字时整块 scratch 只能装一个 1M 元素的数组，
                            ; GPU 归约连第二个变量都放不下。
                            ; 地址空间按 8 核整块 reserve（8x32MB，仅保留不提交），
                            ; 物理页仍按核提交——单核程序只为自己的 32 MB 付钱。
JX_CSIZE    = 208           ; .jxstate: 80-byte header + 16 slots

OP_NOP      = 0
OP_LDI      = 1
OP_MOV      = 2
OP_ADD      = 3
OP_ADDI     = 4
OP_SUB      = 5
OP_MUL      = 6
OP_JMP      = 7
OP_JZ       = 8
OP_JNZ      = 9
OP_OUT      = 10
OP_SAVE     = 11
OP_HALT     = 12
OP_INC      = 13
OP_DEC      = 14
OP_LDIN     = 15
OP_CMP      = 16
OP_LT       = 17
OP_LDIW     = 18
OP_STW      = 19
OP_LDW      = 20
OP_LDA      = 21
OP_STA      = 22
OP_LDAX     = 23
OP_STAX     = 24
OP_DIV      = 25
OP_MADD     = 26
OP_MADDI    = 27
OP_MULI     = 28
OP_MOD      = 29
OP_MODI     = 30
; ---- 程序即数据：运行期往格子里写字、往表尾追加格子、跳到算出来的格号 ----
OP_EMIT     = 31            ; 追加一格：A=槽(操作码) B=槽(A值) TTRUE=槽(B值) TFALSE=槽(收新格号)
OP_PATCH    = 32            ; 改一格的一个字段：A=槽(格号) B=槽(字段0..7) TTRUE=槽(新值)
OP_JMPI     = 33            ; 跳到 A 槽里放着的格号（不是内存地址）
; ---- 字节数组（u8）：每元素 1 字节，内存流量是 64 位数组的 1/8 ----
; 基址仍是 scratch 的 word 号，元素地址 = base*8 + 字节下标。
; 与 64 位数组共用同一块 scratch 和同一个分配游标，不额外占内存。
OP_LDB      = 34            ; A=目标寄存器 B=(基址<<32)|下标寄存器 -> A = byte[base*8+idx]
OP_STB      = 35            ; A=值寄存器   B=(基址<<32)|下标寄存器 -> byte[base*8+idx] = A
OP_LDBI     = 36            ; A=目标寄存器 B=基址  TTRUE=下标 -> A = byte[base*8+imm]
OP_STBI     = 37            ; A=值寄存器   B=基址  TTRUE=下标 -> byte[base*8+imm] = A
; ---- 位图（bit）：每元素 1 bit，内存流量是 u8 的 1/8 ----
; 地址 = base*8 + (下标 >> 3)，位号 = 下标 & 7。
; 用 bt / bts / btr 一条指令完成「取位/置位/清位」，不破坏其它位。
OP_BT       = 38            ; A=目标寄存器 B=(基址<<32)|下标寄存器 -> A = bit
OP_BTS      = 39            ; A=值寄存器   B=(基址<<32)|下标寄存器 -> bit = A&1
OP_BTR      = 40            ; 同上，bit = 0（清位）
OP_BTI      = 41            ; A=目标寄存器 B=基址  TTRUE=下标 -> A = bit
OP_BTSI     = 42            ; A=值寄存器   B=基址  TTRUE=下标 -> bit = A&1
OP_BTRI     = 43            ; A=值寄存器   B=基址  TTRUE=下标 -> bit = 0
; ---- sys: the one cell that reaches the OS ----
; A = slot holding the result, B = syscall index (immediate),
; TTRUE / TFALSE / AUX = argument slots (-1 when absent).
; This is the only opcode that talks to the operating system. The
; JIT leaves it to the interpreter: it touches the Win64 calling
; convention and stack alignment, so it is not inlinable arithmetic.
OP_SYS      = 44
; ---- batch: the AVX2 extended core ----
; A = slot receiving the result, B = kernel id (immediate),
; TTRUE = word index of a 5-qword descriptor in scratch.
; One cell = one hand-written AVX2 kernel over whole arrays. The grid
; decides *whether* to crunch; the vector unit does the crunching.
OP_BATCH    = 45
; ---- 浮点（f64）：槽里放的是双精度位模式，运算走 SSE2 ----
; 槽仍是 64 位，一个 qword 装一个 f64。加法用 addpd 而不是 addsd，
; 因为 addpd 的延迟与吞吐都不比 addsd 差（同一条执行口），却让
; 「两个槽各带一份无用高位」这件事变成无害；同时给将来双精度配对
; 留了路。所有初等运算都是单指令，一格一次。
OP_FADD     = 46            ; A = A + B      (addpd)
OP_FSUB     = 47            ; A = A - B      (subpd)
OP_FMUL     = 48            ; A = A * B      (mulpd)
OP_FDIV     = 49            ; A = A / B      (divpd, 14-20 周期)
OP_FADDI    = 50            ; A = A + imm      (imm = f64 位模式，写 C_B)
OP_FMULI    = 51            ; A = A * imm
OP_FSUBI    = 52            ; A = A - imm
OP_FDIVI    = 53            ; A = A / imm
OP_FTOI     = 54            ; A = (int)A      向零截断
OP_ITOF     = 55            ; A = (double)A
OP_FOUT     = 56            ; 按浮点格式输出槽 A
OP_FOUTI    = 57            ; 输出立即数（C_B = 位模式）
OP_FNEG     = 58            ; A = -A
OP_FSQRT    = 59            ; A = sqrt(A)
; ---- 浮点比较：与 LT 同构，真/假两个目标格号 ----
; 必须走 ucomisd：NaN 参与任何比较都为「假」，而整数比较给不出这个语义。
; 判定用 setb（CF=1 即 A < B 或无序），NaN 时 CF=1 会误判成「小于」，
; 所以先 setnp 把无序排除掉。
OP_FLT      = 60            ; A < B  (f64)
OP_FLTI     = 61            ; A < imm (f64)
; ---- 并行（par for）：把一段迭代区间切给所有物理核 ----
; A = 循环变量槽, B = 上界槽（读出来的值就是迭代次数）
; TTRUE = 体起始格, TFALSE = 循环之后, AUX = 迭代步长
OP_PARFOR   = 62
; 体的最后一格。它做三件事：i += step、迭代计数 -1、按计数决定回体还是退出。
; A = 循环变量槽, B = 步长, C_NEXT = 体起始格, TTRUE = 循环之后
OP_PAREND   = 63
; ---- 强度削减用的两条：A / 2^k -> shr，A % 2^k -> and ----
OP_SHR      = 64            ; A = A >> B（无符号，B 是移位量寄存器槽）
OP_SHRI     = 65            ; A = A >> imm
OP_ANDI     = 66            ; A = A & imm
OP_COUNT    = 67

GEN_MAX     = 4096          ; 运行期最多能长出多少格（防止把表撑爆）
JIT_HOT     = 1000          ; 同一 jmpi 目标跳进来多少次后尝试特化那段生成区

F_NONE      = 0
F_LABEL     = 1
F_RI        = 2
F_RR        = 3
F_R         = 4

;------------------------- 全局 -------------------------
G_CELLS     = 0
G_NCELLS    = 8
G_SRC       = 16
G_LABELS    = 24
G_LBLN      = 32
G_OUTBUF    = 40
G_STDOUT    = 48                    ; 注意：与 G_T0 相邻，需 8 字节对齐
G_IOB       = 56
G_NUMBUF    = 64
G_TSC_HZ    = 96
G_FLAG      = 104
G_ERR       = 112
G_INPUT     = 120
G_INLEN     = 128
G_PATHBUF   = 136
G_SLOTBASE  = 400
G_STDERR    = 408   ; 诊断输出句柄（原 G_CTX，无人使用）
G_CTX       = 416   ; unused shadow（本来就和 G_QPCF 重叠）
G_QPCF      = 416
G_ENTRY     = 424
G_SRCNAME   = 432
G_WORKERS   = 440
G_CELLCOPY  = 448
G_NTHREADS  = 456
G_CYC       = 464
G_SNS       = 472
G_MNS       = 480
G_STEPS1    = 488
G_STEPS2    = 496
G_SUM1      = 504
G_CNT1      = 512
G_SUM2      = 520
G_CNT2      = 528
G_CKSTEPS   = 536
G_CKSUM     = 544
G_CKOK      = 552
G_MATCH     = 560
G_T0        = 568
G_T1        = 576
G_LOOPCELL  = 584
G_DONECELL  = 592
G_LDINCELL  = 600
G_SAVECELL  = 608
G_NVER      = 616
G_ROUNDS    = 624
G_SPACES    = 640
G_ILEN      = 632

; 上下文（每线程私有）
TC_IN       = 0
TC_INPOS    = 8
TC_OUT      = 16
TC_OUTN     = 24
TC_CUR      = 32
TC_FLAG     = 40
TC_STEPS    = 48
TC_SLOTS    = 56
TC_CELLS    = 64
TC_TSC0     = 72
TC_TSC1     = 80
TC_CPU      = 88
TC_HALT     = 96
TC_SEQ      = 104
TC_ACK      = 112
TC_QUIT     = 120
TC_MASK     = 128
TC_EVT      = 136
TC_HISTN    = 144
TC_HISTP    = 152
TC_NCELLS   = 160
TC_MEM      = 168
TC_MEMM     = 176
TC_GENB     = 184   ; 生成区的第一格（= 编译结束时的格数）
TC_GENN     = 192   ; 已经生成了几格
TC_JHOT    = 200   ; 生成区热循环计数
TC_JTGT    = 208   ; 待编译区间的末尾（不含）
TC_JEND    = 216   ; 待编译区间的起点（循环头）
TC_RESUME  = 224   ; 恢复解释时的起始格
TC_RESST   = 232   ; 恢复解释时已走过的步数
TC_BMEMM   = 240   ; 字节视图掩码 = SCRATCH_W*8-1（u8 数组用）
TC_PFN      = 248   ; par for：本 worker 还剩几轮
TC_OUTH     = 256   ; stdout 句柄（sys 13 用）
TC_SIZE     = 264

; 标签记录
L_NAME      = 0
L_HASH      = 24
L_CELL      = 32
L_SIZE      = 40

STD_OUTPUT_HANDLE = -11
STD_ERROR_HANDLE  = -12
GENERIC_WRITE_    = 40000000h
GENERIC_READ_     = 80000000h
CREATE_ALWAYS_    = 2
OPEN_EXISTING_    = 3
OPEN_ALWAYS_      = 4
FILE_ATTR_NORMAL  = 80h
FILE_END_         = 2       ; SetFilePointer 的位移基准：文件尾

section '.text' code readable executable

;=====================================================================
;  入口
;=====================================================================
start:
        and     rsp, -16
        sub     rsp, 0x40

        mov     ecx, 65001
        call    [k_SetConsoleOutputCP]
        mov     ecx, STD_OUTPUT_HANDLE
        call    [k_GetStdHandle]
        mov     [g_state+G_STDOUT], rax
        mov     ecx, STD_ERROR_HANDLE
        call    [k_GetStdHandle]
        mov     [g_state+G_STDERR], rax

        lea     rcx, [g_qpcf]
        call    [k_QueryPerformanceFrequency]
        mov     rax, [g_qpcf]
        mov     [g_state+G_QPCF], rax
        ; 进程内起点：用于把「进来之后到内核开始」这段启动成本
        ; 单独量出来。进程创建本身那一截在内核里，程序自己看不到。
        call    v_qpc
        mov     [g_boot_q0], rax

        ; 分配之前必须知道 -lowmem 开没开：v_cmdline 会重新扫一遍，
        ; 但那已经排在所有 VirtualAlloc 之后了。这里只做标志位预扫。
        call    v_prescan
        call    v_aot_parse
        call    v_fast_parse
        call    v_img_parse

        mov     rcx, MAX_CELLS*CELL_SIZE
        call    v_reserve
        test    rax, rax
        jz      .oom
        mov     [g_state+G_CELLS], rax
        ; 格子表是编译的基石：编译器会按 MAX_CELLS 清零，
        ; 所以 -lowmem 也得全量提交。
        mov     rcx, rax
        mov     rdx, MAX_CELLS*CELL_SIZE
        call    v_commit

        mov     rcx, MAX_LABELS*L_SIZE
        call    v_alloc
        test    rax, rax
        jz      .oom
        mov     [g_state+G_LABELS], rax

        mov     rcx, MAX_SRC
        call    v_reserve
        test    rax, rax
        jz      .oom
        mov     [g_state+G_SRC], rax
        mov     rdx, MAX_SRC
        cmp     qword [g_lowmem], 0
        je      .sbc
        mov     rdx, 262144
.sbc:   mov     rcx, rax
        call    v_commit

        mov     rcx, MAX_WORKERS*MAX_OUTS*8   ; one private segment per core
        call    v_reserve
        test    rax, rax
        jz      .oom
        mov     [g_state+G_OUTBUF], rax
        mov     rcx, rax                ; 只提交核 0 的 2 MB
        mov     rdx, MAX_OUTS*8
        cmp     qword [g_lowmem], 0     ; -lowmem：先给 64K，写满了才扩
        je      .obc
        mov     rdx, 65536
.obc:   call    v_commit

        ; 输入表 8 MB。普通模式整块提交（每次运行都会填满）；
        ; -lowmem 下只保留地址空间，真用到才提交。
        mov     rcx, MAX_INPUT*8
        call    v_reserve
        test    rax, rax
        jz      .oom
        mov     [g_state+G_INPUT], rax
        cmp     qword [g_lowmem], 0
        jne     .inres
        mov     rcx, rax
        mov     rdx, MAX_INPUT*8
        call    v_commit
.inres:

        mov     rcx, (NSLOT+NSYS)*8*MAX_WORKERS
        call    v_alloc
        test    rax, rax
        jz      .oom
        mov     [g_state+G_SLOTBASE], rax

        mov     rcx, MAX_WORKERS*TC_SIZE
        call    v_alloc
        test    rax, rax
        jz      .oom
        mov     [g_state+G_WORKERS], rax

        ; 版本历史区：地址空间照旧 8 x 1M x 16B = 128 MB，但只「保留」
        ; 不「提交」。没跑过 save 的进程提交量是 0，跑过多少提交多少。
        ; 这样每核的线性下标不用改，也不用加锁去共享一块缓冲。
        mov     rcx, MAX_WORKERS*MAX_HIST*16
        call    v_reserve
        test    rax, rax
        jz      .oom
        mov     [g_hist], rax
        ; 先只提交核 0 的那一份。多核分片真起来了再由
        ; spawn 逐个提交，单核程序的提交量就不会被
        ; 「可能会用 8 核」这件事提前收税。
        ; -lowmem 起点给 512 KB（3.2 万条历史），满了再往上扩。
        mov     rcx, rax
        mov     rdx, MAX_HIST*16
        cmp     qword [g_lowmem], 0
        je      .hbc
        mov     rdx, 524288
.hbc:   call    v_commit

        mov     rcx, MAX_WORKERS*SCRATCH_W*8
        call    v_reserve
        test    rax, rax
        jz      .oom
        mov     [g_scratch], rax
        mov     rcx, rax                ; 只提交核 0 的 512 KB
        mov     rdx, SCRATCH_W*8
        call    v_commit

        mov     rcx, MAX_CHUNK
        call    v_alloc
        test    rax, rax
        jz      .oom
        mov     [g_chunk], rax

        mov     rcx, TC_SIZE
        call    v_alloc
        test    rax, rax
        jz      .oom
        mov     [g_ctx], rax

        ; 每线程一份私有格子表：多核时不存在任何共享写。
        ; 单核跑不动第 2..8 份，所以先只提交第 1 份。
        mov     rcx, MAX_WORKERS*MAX_CELLS*CELL_SIZE
        call    v_reserve
        test    rax, rax
        jz      .oom
        mov     [g_state+G_CELLCOPY], rax
        mov     rcx, rax
        mov     rdx, MAX_CELLS*CELL_SIZE
        call    v_commit

        ; 如果本镜像本身就是全量编译的产物（带 vaot 节），
        ; 直接装表跑原生码，不读源码、不编译。
        call    v_aot_boot
        test    rax, rax
        jz      .notprod
        xor     ecx, ecx
        call    [k_ExitProcess]
.notprod:

        call    v_banner
        call    v_calib

        call    v_cmdline
        ; 多用户共用：分配、banner、命令行都就位之后才进来。
        ; 早于分配进来会拿到全空的缓冲指针。
        cmp     qword [g_shared_users], 0
        je      .noshrun
        call    v_shared_run
        mov     ecx, eax
        call    [k_ExitProcess]
.noshrun:
        mov     rcx, [g_state+G_SRC]
        mov     rdx, [g_state+G_INLEN]
        test    rdx, rdx
        jnz     .have_src
        lea     rcx, [prog_builtin]
        call    v_strlen
        mov     rdx, rax
        lea     rcx, [prog_builtin]
.have_src:
        ; 源码是高层语法还是旧汇编语法？看一眼首个关键字就知道。
        push    rcx
        push    rdx
        call    v_is_hl
        pop     rdx
        pop     rcx
        test    eax, eax
        jnz     .hlpath

        call    v_compile
        mov     rcx, [g_state+G_ERR]
        test    rcx, rcx
        jnz     .cerr

        call    v_show_program

        cmp     qword [g_state+G_FLAG], 0
        je      .no_patch
        lea     rax, [h_add_counted]
        lea     rcx, [op_table]
        mov     [rcx+OP_ADD*8], rax
        lea     rcx, [s_patched]
        call    v_puts
.no_patch:
        call    v_make_input

        call    v_phase_single
        call    v_phase_snap
        call    v_phase_ckpt
        call    v_phase_ckfile
        call    v_phase_shards
        call    v_phase_jump
        call    v_phase_report

        xor     ecx, ecx
        call    [k_ExitProcess]

;------------------- 高层语法路径 -------------------
.hlpath:
        call    v_make_input
        mov     rcx, [g_state+G_SRC]
        mov     rdx, [g_state+G_INLEN]
        call    v_compile_hl
        cmp     qword [g_hl_ok], 0
        je      .hlerr
        ; 全量编译模式：产出独立 exe，不在本进程里跑。
        cmp     qword [g_aot_on], 0
        je      .hlrun
        call    v_aot_emit
        mov     ecx, 3                  ; 编译期拒绝 -> 退出码 3
        test    rax, rax
        jz      .aotbad
        xor     ecx, ecx
.aotbad:call    [k_ExitProcess]
.hlrun: call    v_phase_hl
        xor     ecx, ecx
        call    [k_ExitProcess]
.hlerr: call    v_hl_error
        mov     ecx, 2
        call    [k_ExitProcess]

.oom:
        lea     rcx, [s_oom]
        call    v_fatal
.cerr:
        lea     rcx, [s_cerr]
        call    v_puts
        mov     rcx, [g_state+G_ERR]
        call    v_fatal

;=====================================================================
;  基础设施
;=====================================================================
v_alloc:
        sub     rsp, 0x28
        mov     rdx, rcx
        xor     ecx, ecx
        mov     r8d, 3000h          ; MEM_COMMIT | MEM_RESERVE
        mov     r9d, 4
        call    [k_VirtualAlloc]
        add     rsp, 0x28
        ret

; 只要地址空间，不要物理页：页在你第一次写它的时候才提交。
; 版本历史这种「上限大、实际用量看负载」的缓冲用这个。
v_reserve:
        sub     rsp, 0x28
        mov     rdx, rcx
        xor     ecx, ecx
        mov     r8d, 2000h          ; MEM_RESERVE
        mov     r9d, 4
        call    [k_VirtualAlloc]
        add     rsp, 0x28
        ret

; 提交已保留的区间。  in: rcx = 地址, rdx = 字节数
v_commit:
        sub     rsp, 0x28
        test    rdx, rdx
        jz      .co
        mov     r8d, 1000h          ; MEM_COMMIT
        mov     r9d, 4
        call    [k_VirtualAlloc]
.co:    add     rsp, 0x28
        ret

v_tsc:
        lfence
        rdtsc
        shl     rdx, 32
        or      rax, rdx
        ret

v_calib:
        push    rbx
        push    rbp
        sub     rsp, 0x38
        call    v_tsc
        mov     rbx, rax
        lea     rcx, [rsp+0x20]
        call    [k_QueryPerformanceCounter]
.spin:  lea     rcx, [rsp+0x28]
        call    [k_QueryPerformanceCounter]
        mov     rax, [rsp+0x28]
        sub     rax, [rsp+0x20]
        cmp     rax, 20000              ; 2 ms 窗口：TSC 频率的量化误差仍在
                                        ; 0.02% 量级，够报纳秒；窗口再大就是
                                        ; 白等——10 MHz 下 160000 tick 是 16 ms，
                                        ; 会把每次启动都钉在 26 ms 以上。
        jb      .spin
        call    v_tsc
        sub     rax, rbx
        mov     rbp, rax
        mov     rax, rbp
        mov     rcx, 10000000
        mul     rcx
        mov     rcx, [rsp+0x28]
        sub     rcx, [rsp+0x20]
        xor     edx, edx
        div     rcx
        mov     [g_state+G_TSC_HZ], rax
        add     rsp, 0x38
        pop     rbp
        pop     rbx
        ret

v_qpc:
        sub     rsp, 0x28
        lea     rcx, [rsp+0x20]
        call    [k_QueryPerformanceCounter]
        mov     rax, [rsp+0x20]
        add     rsp, 0x28
        ret

; rcx = t0, rdx = t1 -> rax = ns
v_ns:
        mov     rax, rdx
        sub     rax, rcx
        jns     .pos
        xor     eax, eax
.pos:   mov     rcx, 1000000000
        mul     rcx
        mov     rcx, [g_state+G_QPCF]
        test    rcx, rcx
        jz      .z
        xor     edx, edx
        div     rcx
        ret
.z:     xor     eax, eax
        ret

v_write:
        sub     rsp, 0x28
        mov     r8, rdx
        mov     rdx, rcx
        mov     rcx, [g_state+G_STDOUT]
        lea     r9, [g_state+G_IOB]
        mov     qword [rsp+0x20], 0
        call    [k_WriteFile]
        add     rsp, 0x28
        ret

v_puts:
        push    rbx
        push    rbp
        sub     rsp, 0x28
        mov     rbx, rcx
        mov     rbp, rcx
.scan:  cmp     byte [rbp], 0
        je      .found
        inc     rbp
        jmp     .scan
.found: mov     rdx, rbp
        sub     rdx, rbx
        jz      .out
        mov     rcx, rbx
        call    v_write
.out:   add     rsp, 0x28
        pop     rbp
        pop     rbx
        ret

v_strlen:
        xor     rax, rax
.l:     cmp     byte [rcx+rax], 0
        je      .d
        inc     rax
        jmp     .l
.d:     ret

v_u64:
        push    rbx
        sub     rsp, 0x20
        lea     rbx, [g_state+G_NUMBUF+31]
        mov     rax, rcx
        mov     r9d, 10
.dig:   xor     edx, edx
        div     r9
        add     dl, '0'
        dec     rbx
        mov     [rbx], dl
        test    rax, rax
        jnz     .dig
        lea     rdx, [g_state+G_NUMBUF+31]
        sub     rdx, rbx
        mov     rcx, rbx
        call    v_write
        add     rsp, 0x20
        pop     rbx
        ret

; signed decimal: the language has one 64-bit integer type, so a
; negative value must print with a leading '-' instead of wrapping to
; ~1.8e19. Diagnostic counters only ever pass small positives, so they
; can use this too.
v_i64:
        sub     rsp, 0x28
        test    rcx, rcx
        jns     .pos
        push    rcx
        lea     rcx, [s_minus]
        call    v_puts
        pop     rcx
        neg     rcx
.pos:   call    v_u64
        add     rsp, 0x28
        ret
s_minus db '-',0

v_hex:
        push    rbx
        sub     rsp, 0x20
        lea     rbx, [g_state+G_NUMBUF+16]
        mov     rax, rcx
        mov     ecx, 16
.hd:    mov     rdx, rax
        and     edx, 15
        cmp     dl, 10
        jb      .d0
        add     dl, 'a'-10
        jmp     .d1
.d0:    add     dl, '0'
.d1:    dec     rbx
        mov     [rbx], dl
        shr     rax, 4
        dec     ecx
        jnz     .hd
        lea     rcx, [s_0x]
        call    v_puts
        lea     rdx, [g_state+G_NUMBUF+16]
        sub     rdx, rbx
        mov     rcx, rbx
        call    v_write
        add     rsp, 0x20
        pop     rbx
        ret

v_kv:
        push    rbx
        push    rbp
        sub     rsp, 0x28
        mov     rbx, rdx
        mov     rbp, rcx
        call    v_puts
        lea     rcx, [s_colon]
        call    v_puts
        mov     rcx, rbx
        call    v_u64
        lea     rcx, [s_nl]
        call    v_puts
        add     rsp, 0x28
        pop     rbp
        pop     rbx
        ret

v_kvhex:
        push    rbx
        push    rbp
        sub     rsp, 0x28
        mov     rbx, rdx
        mov     rbp, rcx
        call    v_puts
        lea     rcx, [s_colon]
        call    v_puts
        mov     rcx, rbx
        call    v_hex
        lea     rcx, [s_nl]
        call    v_puts
        add     rsp, 0x28
        pop     rbp
        pop     rbx
        ret

; rcx = label, rdx = 1/0
v_pass:
        push    rbx
        push    rbp
        sub     rsp, 0x28
        mov     rbx, rcx
        mov     rbp, rdx
        call    v_puts
        lea     rcx, [s_colon]
        call    v_puts
        test    rbp, rbp
        jz      .no
        lea     rcx, [s_yes]
        call    v_puts
        jmp     .o
.no:    lea     rcx, [s_no]
        call    v_puts
.o:     lea     rcx, [s_nl]
        call    v_puts
        add     rsp, 0x28
        pop     rbp
        pop     rbx
        ret

v_fatal:
        push    rbx
        sub     rsp, 0x20
        mov     rbx, rcx
        mov     rcx, rbx
        call    v_puts
        lea     rcx, [s_nl]
        call    v_puts
        mov     ecx, 2
        call    [k_ExitProcess]
        add     rsp, 0x20
        pop     rbx
        ret

v_banner:
        sub     rsp, 0x28
        lea     rcx, [s_banner]
        call    v_puts
        add     rsp, 0x28
        ret

;=====================================================================
;  命令行标志预扫：只看 -lowmem / -nocomp / -shared，不读文件名
;=====================================================================
v_prescan:
        push    rsi
        push    rbx
        sub     rsp, 0x28
        call    [k_GetCommandLineA]
        mov     rsi, rax
        xor     ebx, ebx                ; 0 = 当前不在标志串里
.ps:    movzx   eax, byte [rsi]
        test    al, al
        jz      .psd
        cmp     al, '-'                 ; 新标志开始
        jne     .psn
        movzx   eax, byte [rsi+1]
        or      al, 20h
        cmp     al, 'l'
        jne     .psh1
        cmp     dword [rsi+2], 'owme'   ; "owme"
        je      .pslow
        jmp     .psn
.psh1:  cmp     al, 's'
        jne     .psn
        cmp     dword [rsi+2], 'hare'   ; "hare"
        jne     .psn
        lea     rcx, [rsi+7]
        call    v_shared_parse
        jmp     .psn
.pslow: mov     qword [g_lowmem], 1
        jmp     .psn
.psn:   inc     rsi
        jmp     .ps
.psd:   add     rsp, 0x28
        pop     rbx
        pop     rsi
        ret

;=====================================================================
;  命令行
;=====================================================================
v_cmdline:
        push    rbx
        push    rsi
        push    r12
        sub     rsp, 0x20
        call    [k_GetCommandLineA]
        mov     rsi, rax
        xor     r12, r12
.arg:   movzx   eax, byte [rsi]
        test    al, al
        jz      .done
        cmp     al, ' '
        je      .sp
        cmp     al, 9
        je      .sp
        inc     r12
        cmp     r12, 1
        je      .skiparg
        cmp     al, '-'
        jne     .bare
        movzx   eax, byte [rsi+1]
        or      al, 20h
        cmp     al, 'f'
        jne     .nf0
        ; "-fast" 与 "-f 文件名" 都以 -f 开头。先把整词比一遍，
        ; 否则 fast 会被当成文件名参数。比较不区分大小写。
        mov     eax, dword [rsi]
        or      eax, 20202020h
        cmp     eax, '-fas'
        jne     .file
        mov     al, byte [rsi+4]
        or      al, 20h
        cmp     al, 't'
        jne     .file
        mov     al, byte [rsi+5]
        cmp     al, 0
        je      .fastarg
        cmp     al, ' '
        je      .fastarg
        jmp     .file
.nf0:
        ; -p 与 -n 都有多个同首字母的参数，必须看第二个字符，
        ; 否则 -ponly 被 -patch 抢走、-nobind 被 -nocomp 抢走（都静默失效）。
        ; rsi 指向 '-'，所以第 2 个字母在 rsi+2
        cmp     al, 'p'
        jne     .ntest
        ; -prof 与 -patch 都以 p 开头：第 4 个字符才是分界点
        ; （-prof 后面是 'f'，-patch 后面是 'a'）。
        cmp     byte [rsi+4], 'f'
        jne     .npf
        mov     qword [g_prof_on], 1
        jmp     .skiparg
.npf:  mov     al, byte [rsi+2]
        ; -pfw=N：par for 的 worker 数（-p f w），用于核数梯度
        cmp     al, 'f'
        jne     .npfo
        cmp     byte [rsi+3], 'w'
        je      .pfwarg
        cmp     byte [rsi+3], 's'
        je      .npfself
        cmp     byte [rsi+3], 'd'
        je      .pfdbg
        cmp     byte [rsi+3], 'c'
        je      .pfchunk
        jmp     .patch
.npfo:  cmp     al, 'o'                ; -ponly：只用 P 核
        je      .ponly
        jmp     .patch
.ntest:
        cmp     al, 'n'
        jne     .l1
        mov     al, byte [rsi+2]
        cmp     al, 'o'
        jne     .nocomp
        mov     al, byte [rsi+3]
        cmp     al, 'b'                ; -nob* : need 4th char
        jne     .nx3
        ; -nob  and -nobind share the first three letters after the dash.
        ; Without looking at the 4th, "-nob" is eaten by the -nobind arm
        ; and g_nobounds is never set (silent no-op).
        mov     al, byte [rsi+4]
        cmp     al, 'i'
        je      .nobind                ; -nobind
        cmp     al, 0
        je      .nobounds              ; -nob
        cmp     al, ' '
        je      .nobounds              ; -nob <file>
        jmp     .nocomp
.nx3:
        ; -noinl：关掉分派点的两条内联，只留线性跳转。
        ; 专用于 A/B：回答「内联到底值不值」。
        cmp     al, 'i'
        je      .noinl
        ; -nocount 与 -nocomp 都以 "-noc" 开头，第 6 个字符才是区分点
        ; （'u' = -nocount，'m' = -nocomp）；只看第 4 个字符会让 -nocomp 永远失效。
        cmp     al, 'c'
        jne     .nocomp
        mov     al, byte [rsi+5]
        cmp     al, 'u'
        je      .nocnt                 ; -nocount
        jmp     .nocomp                ; -nocomp: fast-compile only
.l1:
        cmp     al, 'l'                ; -lowmem：输入/输出/历史按需提交
        je      .lowmem
        cmp     al, 'a'                ; -aot=产物名：全量编译
        je      .aotarg
        cmp     al, 'f'                ; -fast：显式快速编译（默认）
        je      .fastarg
        cmp     al, 'g'                ; -gpubench: pure-device throughput probe
        jne     .ngpu
        cmp     byte [rsi+2], 'p'
        jne     .not_s
        mov     qword [g_gpu_bench], 1
        jmp     .skiparg
.ngpu:
        cmp     al, 's'                ; -shared=N / -seg
        jne     .not_s
        ; -seg å -shared é½ä»¥ s å¼å¤´ï¼ç¬¬ 4 ä¸ªå­ç¬¦ææ¯åçç¹
        ; ï¼-seg åé¢æ¯ç©ºç½ææä»¶åï¼-shared åé¢æ¯ '='ï¼ã
        cmp     byte [rsi+4], 0
        je      .segreport
        cmp     byte [rsi+4], ' '
        je      .segreport
        cmp     byte [rsi+4], 9
        je      .segreport
        jmp     .shared
.not_s:
        cmp     al, '-'                ; --ser：强制串行（A/B 对照）
        je      .serarg
        cmp     al, 'h'                ; -hotoff：关掉生成区热特化
        je      .hotoff
        cmp     al, 'd'                ; -dumpcode：把生成的原生码写 .jxcode
        je      .dumpcode
        cmp     al, 'u'                ; -unroll：循环展开 x2（实验性，默认关）
        je      .unrollarg
        cmp     al, 'b'                ; -bench=N：内核在进程内重复跑 N 次
        je      .bencharg
        cmp     al, 'o'                ; -ofs=N：JIT 代码基址固定偏移（布局 A/B）
        je      .padarg
        cmp     al, 'e'                ; -seg：打印段表
        je      .segreport
.unrollarg: mov qword [g_unroll_on], 1
        jmp     .skiparg
.noinl: mov    qword [g_inl_op1], -1
        mov     qword [g_inl_op2], -1
        jmp     .skiparg
.nobounds: mov qword [g_nobounds], 1
        
        jmp     .skiparg
.lowmem: mov    qword [g_lowmem], 1
        jmp     .skiparg
.nocomp: mov    qword [g_nocomp], 1
        jmp     .skiparg
.hotoff: mov   qword [g_hot_off], 1
        jmp     .skiparg
.segreport: mov qword [g_segreport], 1
        jmp     .skiparg
.dumpcode: mov qword [g_dumpcode], 1
        jmp     .skiparg
.nocnt: mov     qword [g_nocount], 1
        jmp     .skiparg
.bencharg:
        ; "-bench=" 后面跟十进制轮数
        lea     rcx, [rsi+7]
        xor     eax, eax
.bd:    movzx   edx, byte [rcx]
        sub     edx, '0'
        cmp     edx, 9
        ja      .bde
        imul    rax, rax, 10
        add     rax, rdx
        inc     rcx
        jmp     .bd
.bde:   mov     [g_bench_n], rax
        jmp     .skiparg
.padarg:
        lea     rcx, [rsi+5]
        xor     eax, eax
.pd:    movzx   edx, byte [rcx]
        sub     edx, '0'
        cmp     edx, 9
        ja      .pde
        imul    rax, rax, 10
        add     rax, rdx
        inc     rcx
        jmp     .pd
.pde:   mov     [g_jit_pad], rax
        jmp     .skiparg
.aotarg:; 已由 v_aot_parse 处理。标志不占参数位，所以 r12 回退一格
        dec     r12
        jmp     .skiparg
.fastarg:
        dec     r12
        jmp     .skiparg
.shared: lea    rcx, [rsi+9]           ; 跳过 "-shared="
        call    v_shared_parse
        jmp     .skiparg
.pfwarg:
        ; "-pfw=" 后面跟十进制 worker 数
        lea     rcx, [rsi+5]
        xor     eax, eax
.pwd:   movzx   edx, byte [rcx]
        sub     edx, '0'
        cmp     edx, 9
        ja      .pwdone
        imul    rax, rax, 10
        add     rax, rdx
        inc     rcx
        jmp     .pwd
.pwdone: mov    [g_pf_force_n], rax
        jmp     .skiparg
.pfdbg:  mov    qword [g_pfdbg], 1
        jmp     .skiparg
.pfchunk: ; -pfchunk=K
        lea     rcx, [rsi+9]
        xor     eax, eax
.pckd:  movzx   edx, byte [rcx]
        sub     edx, '0'
        cmp     edx, 9
        ja      .pckdone
        imul    rax, rax, 10
        add     rax, rdx
        inc     rcx
        jmp     .pckd
.pckdone: mov    [g_pf_chunkmul], rax
        jmp     .skiparg
.npfself: ; -pfself=0：主线程只等不抢块（4 个 P 核各一条流，A/B 用）
        movzx   eax, byte [rsi+7]
        cmp     al, '='
        jne     .skiparg
        movzx   eax, byte [rsi+8]
        sub     eax, '0'
        mov     [g_pf_noself], rax
        jmp     .skiparg
.serarg: mov    qword [g_sh_force_ser], 1
        jmp     .skiparg
.nobind: mov    qword [g_sh_nobind], 1
        jmp     .skiparg
.ponly: mov     qword [g_sh_ponly], 1
        jmp     .skiparg
.patch: mov     qword [g_state+G_FLAG], 1
        add     rsi, 2
        jmp     .arg
.file:  add     rsi, 2
        call    v_ws
        mov     rbx, rsi
.toend: movzx   eax, byte [rsi]
        test    al, al
        jz      .rd
        cmp     al, ' '
        je      .rd
        inc     rsi
        jmp     .toend
.rd:    mov     rcx, rbx
        call    v_read_file
        jmp     .arg
.bare:  mov     rbx, rsi
.b2:    movzx   eax, byte [rsi]
        test    al, al
        jz      .b3
        cmp     al, ' '
        je      .b3
        inc     rsi
        jmp     .b2
.b3:    mov     rcx, rbx
        call    v_read_file
        jmp     .arg
.skiparg:
.s:     movzx   eax, byte [rsi]
        test    al, al
        jz      .done
        cmp     al, ' '
        je      .sp
        inc     rsi
        jmp     .s
.sp:    inc     rsi
        jmp     .arg
.done:  add     rsp, 0x20
        pop     r12
        pop     rsi
        pop     rbx
        ret


v_read_file:
        push    rbx
        push    rsi
        push    rdi
        push    r12
        push    r13
        sub     rsp, 0x30
        mov     rbx, rcx
        lea     rdi, [g_state+G_PATHBUF]
        mov     rsi, rbx
.cp:    movzx   eax, byte [rsi]
        test    al, al
        jz      .cpe
        cmp     al, ' '
        je      .cpe
        mov     [rdi], al
        inc     rdi
        inc     rsi
        jmp     .cp
.cpe:   mov     byte [rdi], 0

        lea     rcx, [g_state+G_PATHBUF]
        mov     edx, GENERIC_READ_
        xor     r8d, r8d
        xor     r9d, r9d
        mov     qword [rsp+0x20], OPEN_EXISTING_
        mov     qword [rsp+0x28], FILE_ATTR_NORMAL
        call    [k_CreateFileA]
        cmp     rax, -1
        je      .nofile
        mov     r12, rax
        mov     rcx, r12
        xor     edx, edx
        call    [k_GetFileSize]
        mov     r13, rax
        cmp     r13, MAX_SRC-1
        jb      .ok
        mov     r13, MAX_SRC-1
.ok:    mov     rcx, r12
        mov     rdx, [g_state+G_SRC]
        mov     r8d, r13d
        lea     r9, [g_state+G_IOB]
        mov     qword [rsp+0x20], 0
        call    [k_ReadFile]
        mov     rax, [g_state+G_SRC]
        mov     byte [rax+r13], 0
        mov     [g_state+G_INLEN], r13
        mov     rcx, r12
        call    [k_CloseHandle]
        lea     rcx, [s_srcfile]
        call    v_puts
        lea     rcx, [g_state+G_PATHBUF]
        call    v_puts
        lea     rcx, [s_nl]
        call    v_puts
        jmp     .out
.nofile:
        lea     rcx, [s_nofile]
        call    v_fatal
.out:   add     rsp, 0x30
        pop     r13
        pop     r12
        pop     rdi
        pop     rsi
        pop     rbx
        ret
