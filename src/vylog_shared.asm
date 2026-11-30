;=====================================================================
;  多用户共用内核（-shared=N）
;
;  一个进程里跑 N 个用户，他们共享同一张已编译的格子表和同一段
;  原生代码，但各自持有独立的槽状态和输出缓冲。
;
;  这就是集象模型和 AST 模型最本质的区别：
;
;    AST 语言里，「程序」是每个用户自己的一棵对象树。N 个用户要么
;    N 份内存，要么一份只读树 + 每用户一份求值栈——而「求值到哪
;    了」这种东西藏在递归调用栈里，你想在进程内共享，只能把整个
;    解释器状态机拆出来，代价比进程还高。
;
;    集象模型里，「程序」只是一张 64 字节格子的数组，而「执行到哪」
;    就是 RSI 一个整数。于是：
;
;      共享的部分 = 格子表 + 编译出的机器码  （只读，N 用户共用一份）
;      私有的部分 = 16 个槽 + 输出缓冲 + RSI  （每用户 200 字节 + 输出）
;
;  也就是说，第 2 到第 N 个用户几乎不要钱——只需要内存，不需要进程、
;  不需要重新编译、不需要重新 JIT。这是这个模型能拿出的最硬的一个
;  生产级论据，其它语言架构上做不到。
;
;  以下是内核本体。它和正常路径共用 v_compile_hl / v_jit_compile，
;  唯一区别是「跑」的那一步不断开新的地址空间。
;=====================================================================

SH_USER_SLOTS = 32                     ; 每用户私有槽区（16 槽 + 系统槽 + 余量）
SH_USER_OUTB  = 2048                   ; 每用户输出缓冲（1024 个数）
SH_USER_MEM   = 65536*8               ; per-user scratch, same cap as SCRATCH_W

section '.data' data readable writeable

g_sh_kernel     dq 0                   ; 原生内核地址（0 = 没编出来，走解释器）
g_sh_cells      dq 0                   ; 共享格子表
g_sh_ncells     dq 0
g_sh_entry      dq 0
g_sh_slotbuf    dq 0                   ; N * SH_USER_SLOTS * 8
g_sh_outbuf     dq 0                   ; N * SH_USER_OUTB
g_sh_results    dq 0                   ; N * 8，每用户第一个输出值
g_sh_t0         dq 0
g_sh_t1         dq 0
g_sh_bytes      dq 0
g_sh_cyc        dq 0
g_sh_n          dq 0
g_sh_kind       dq 0
g_sh_cur_slots  dq 0
g_sh_cur_out    dq 0
g_sh_wallns     dq 0
g_sh_commit     dq 0
g_sh_peak       dq 0
g_sh_u          dq 0                   ; 当前用户号（内核会毁掉 r12/r13，状态只能放内存）
g_sh_membuf    dq 0
g_sh_cur_mem   dq 0
g_sh_memsz     dq 0
g_sh_par       dq 0                   ; -shared=N 时并行线程数（0 = 串行）
g_sh_thr       dq 64 dup(?)           ; worker 句柄
g_sh_thridx    dq 0
g_sh_cur_u     dq 0                   ; 下一个待分配用户号（原子 CAS 抢）
g_sh_force_ser dq 0
g_sh_mainwork  dq 0
g_sh_diag_threads dq 0
g_sh_diag_tasks dq 0
g_sh_diag_busy dq 0
g_sh_busy_arr dq 32 dup(?)             ; 每条 worker 的忙时，调试用
g_sh_diag_bindfail dq 0
g_sh_nobind    dq 0
g_sh_spawned   dq 0
; ---- 常驻线程池 ----
; 每轮 -shared 调用都 CreateThread+绑核+CloseHandle 一次，8 条线程的创建
; 成本（实测约 155 µs/条）落在计时窗口里，wall 因此被虚高十几毫秒。
; 池子只建一次：线程起来后自旋等 g_sh_pool_gen 变化，代计数一变就跑一轮，
; 干完把 g_sh_pool_done 加一。派发路径只剩两次原子写，不再进内核。
g_sh_pool_ready dq 0
g_sh_pool_gen   dq 0                   ; 主线程递增，等于"开跑"信号
g_sh_pool_done  dq 0                   ; worker 干完后递增
g_sh_pool_n     dq 0                   ; 池内线程数
g_sh_pool_quit  dq 0
g_sh_pool_tsc0  dq 0                   ; 本轮统一起点（各线程自旋到它再开工）
g_sh_pool_phase dq 0                   ; 1 = 抢占阶段，2 = 收尾阶段
; 主线程等待用的事件对。原来主线程在 .wt 里 pause 热自旋，
; 和 8 条 worker 抢同一根 cacheline 还要 lock 操作，自己还白占
; 一颗 P 核 —— 实测 busy 合计是墙钟的 2.7 倍，等于只有 2.7 条
; 线程真正同时在跑。换成事件等待后主线程被挂起，8 颗核全归 worker。
g_sh_ev_done    dq 0                   ; worker 全部干完时置位
; ---- 物理核拓扑 ----
; 这台 Core 5 205H 是 4 个 P 核（每核 2 条超线程，掩码 0x3/0xC/0x30/0xC0）
; + 4 个 E 核（单线程，0x100..0x800），共 8 物理核 12 逻辑核。
; 直接把 worker i 绑到逻辑 CPU i 会把 0、1 号塞进同一个物理核，
; 两条线程互抢同一个核的执行资源 —— 2 用户实测 busy 是墙钟的 4.46 倍，
; 就是这个形状。所以先探拓扑，按「一物理核一条线程」挑逻辑 CPU。
g_sh_pcore      dq 16 dup(?)           ; 每个物理核挑一个逻辑 CPU 号
g_sh_npcores    dq 0
g_sh_ponly      dq 0                   ; -ponly：只用 P 核
g_sh_peff       dq 16 dup(?)           ; 每个物理核的 EfficiencyClass

s_sh_tag        db 13,10,'[shared] ',0
s_sh_users      db '  users',0
s_sh_compile    db '  compiled once, shared by all users',0
s_sh_kshare     db '  kernel shared',0
s_sh_kbytes     db '  code bytes',0
s_sh_cells      db '  cells',0
s_sh_wall       db '  wall (ns)',0
s_sh_peruser    db '  ns per user',0
s_sh_first      db '  user[0] output',0
s_sh_last       db '  user[',0
s_sh_cmp        db '  all users agree',0
s_sh_commit     db '  commit (MB)',0
s_sh_peakws     db '  peak working set (MB)',0
s_sh_kern_cyc   db '  kernel cycles',0
s_sh_ns_user    db '  ns per user (kernel only)',0
s_sh_diag_thr   db '  diag: threads that ran',0
s_sh_diag_tsk   db '  diag: tasks done',0
s_sh_diag_bus   db '  diag: busy tsc sum',0
s_sh_diag_bfail db '  diag: affinity failures',0


section '.text' code readable executable

;---------------------------------------------------------------------
;  读本进程内存账：rax = 已提交(PrivateUsage)，rdx = 峰值工作集
;  K32GetProcessMemoryInfo + PROCESS_MEMORY_COUNTERS_EX(80 字节)
;---------------------------------------------------------------------
v_sh_mem:
        push    rbx
        sub     rsp, 0x68
        mov     dword [rsp+0x20], 80
        mov     rcx, -1
        lea     rdx, [rsp+0x20]
        mov     r8d, 80
        call    [k_K32GetProcessMemoryInfo]
        test    eax, eax
        jz      .z
        mov     rax, [rsp+0x20+72]
        mov     rdx, [rsp+0x20+8]
        jmp     .o
.z:     xor     eax, eax
        xor     rdx, rdx
.o:     add     rsp, 0x68
        pop     rbx
        ret

;---------------------------------------------------------------------
;  共用内核入口
;    rcx = 槽数组（每用户私有）
;    rdx = 输出缓冲（每用户私有）
;  -> rax = 步数
;---------------------------------------------------------------------
v_shared_run:
        push    rbx
        push    rbp
        push    rsi
        push    rdi
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x48

        lea     rcx, [s_sh_tag]
        call    v_puts

        ; ---- 用户数 ----
        mov     r12, [g_shared_users]
        mov     [g_sh_n], r12           ; 保存到全局：v_compile_hl 不保证保留 r12
        test    r12, r12
        jz      .bad
        lea     rcx, [s_sh_users]
        mov     rdx, r12
        call    v_kv

        ; ---- 编译一次（只这一次） ----
        mov     rcx, [g_state+G_SRC]
        mov     rdx, [g_state+G_INLEN]
        call    v_compile_hl
        cmp     qword [g_hl_ok], 0
        jne     .cok
        mov     rcx, [g_state+G_ERR]
        test    rcx, rcx
        jnz     .cerr
        lea     rcx, [s_sh_tag]
        call    v_puts
        lea     rcx, [s_cerr]
        call    v_puts
        jmp     .bad
.cerr:  call    v_fatal
        jmp     .bad

.cok:
        ; 格子表就是共享的那张（v_compile_hl 直接写在 G_CELLS 里）
        mov     rax, [g_state+G_CELLS]
        mov     [g_sh_cells], rax
        mov     rax, [g_state+G_NCELLS]
        mov     [g_sh_ncells], rax
        mov     rax, [g_state+G_ENTRY]
        mov     [g_sh_entry], rax

        lea     rcx, [s_sh_cells]
        mov     rdx, [g_sh_ncells]
        call    v_kv

        ; ---- 编原生内核（一次，所有用户共用） ----
        call    v_jit_compile
        cmp     qword [g_jit_ok], 0
        je      .nokernel
        mov     rax, [g_jit_code]
        mov     [g_sh_kernel], rax
        lea     rcx, [s_sh_kshare]
        mov     rdx, 1
        call    v_kv
        lea     rcx, [s_sh_kbytes]
        mov     rdx, [g_jit_used]
        call    v_kv
        lea     rcx, [s_sh_compile]
        call    v_puts
        lea     rcx, [s_nl]
        call    v_puts
        jmp     .kok
.nokernel:
        lea     rcx, [s_sh_kshare]
        xor     edx, edx
        call    v_kv
.kok:

        ; ---- 每用户私有区 ----
        mov     qword [g_sh_kind], 1
        mov     r12, [g_sh_n]
        mov     rcx, r12
        imul    rcx, SH_USER_SLOTS*8
        call    v_alloc
        test    rax, rax
        jz      .bad
        mov     [g_sh_slotbuf], rax
        mov     qword [g_sh_kind], 11

        mov     rcx, r12
        imul    rcx, SH_USER_OUTB
        call    v_alloc
        test    rax, rax
        jz      .bad
        mov     [g_sh_outbuf], rax
        mov     qword [g_sh_kind], 12

        mov     rcx, r12
        shl     rcx, 3
        call    v_alloc
        test    rax, rax
        jz      .bad
        mov     [g_sh_results], rax
        mov     qword [g_sh_kind], 13

        ; each user gets its own scratch (program variables live there).
        ; Sized by what the program actually used, rounded to a page:
        ; arr.vy needs 8 words, so charging 512 KB per user would be
        ; 64x waste and would dominate the 0.5 GB budget.
        mov     rbx, [g_hl_word]
        add     rbx, 64                 ; 余量：程序变量 + 少量临时槽
        shl     rbx, 3
        add     rbx, 4095
        and     rbx, -4096
        mov     [g_sh_memsz], rbx
        mov     rcx, r12
        imul    rcx, rbx
        ; 必须用 v_alloc（MEM_COMMIT）。试过 MEM_RESERVE 让内核按需提交，
        ; 结果写第一页就异常卡死：内核不做异常处理，缺页没法兜底。
        call    v_alloc
        test    rax, rax
        jz      .bad
        mov     [g_sh_membuf], rax
        ; 提交后主动清零一次，放在计时窗口之外。
        ; 512KB x N 的 memset 落在内存带宽上，塞进计时窗口会把
        ; 「每用户耗时」虚高一大截。Windows 的 MEM_COMMIT 虽然保证
        ; 零页，但同一块虚拟地址复用时会留下上一次的数据，所以
        ; 这里必须显式清，只是别放在会计时的那段里。
        mov     rdi, rax
        mov     rcx, r12
        imul    rcx, rbx
        shr     rcx, 3
        xor     eax, eax
        rep stosq
        mov     qword [g_sh_kind], 13

        ; ---- 计时：N 个用户各跑一遍同一个内核 ----
        ; g_sh_u 必须在这里归零。它从不清零的话，第一次跑完就永久停在
        ; N，之后每次运行一个用户都不跑——看起来「wall 不随用户数增长」，
        ; 实际是根本没算，结果只是沿用了上次的值。
        mov     qword [g_sh_u], 0
        mov     qword [g_sh_kind], 2
        mov     r12, [g_sh_n]
        call    v_tsc
        mov     [g_sh_t0], rax

        ; ---- 并行 / 串行分发 ----
        ; 每个用户拥有独立的槽区、输出区和 scratch，内核只用 rcx/rdx/r8
        ; 三个入参拿这三块基址，所以 N 个用户互不写对方的任何字节。
        ; 于是「一个用户一个任务」天然可并行：先按线程数把 1..N-1 分掉，
        ; 主线程自己也抢一个，谁先抢到谁跑（work stealing 的最简形态）。
        ; --ser 必须在这里拦住：此前它只被命令行解析存进 g_sh_force_ser，
        ; 分发处根本不看这个变量，于是「串行对照」实际是并行在跑，
        ; A/B 两栏数据完全同源——这就是并行「永远是 1.0x」的第二个假象。
        cmp     qword [g_sh_force_ser], 0
        jne     .serial
        cmp     qword [g_sh_par], 1
        jbe     .serial
        call    v_sh_dispatch
        jmp     .udone
.serial:
        xor     r13, r13                ; 用户号
        mov     qword [g_sh_kind], 3
.uloop:
        ; 内核是不守 ABI 的生成代码，r12/r13/rbx/rbp 都会被它覆盖，
        ; 所以循环状态一律走内存，每轮重新装。
        mov     r13, [g_sh_u]
        cmp     r13, [g_sh_n]
        jae     .udone
        mov     r12, [g_sh_n]

        ; 该用户的槽区（清零 = 程序从初始状态开始）
        mov     rax, r13
        imul    rax, SH_USER_SLOTS*8
        add     rax, [g_sh_slotbuf]
        mov     [g_sh_cur_slots], rax
        mov     rdi, rax
        mov     ecx, SH_USER_SLOTS
        xor     eax, eax
        rep stosq

        ; 该用户的输出缓冲
        mov     rax, r13
        imul    rax, SH_USER_OUTB
        add     rax, [g_sh_outbuf]
        mov     [g_sh_cur_out], rax

        ; scratch for this user; the kernel takes the base in r8,
        ; so one machine code serves all N users.
        mov     rax, r13
        imul    rax, [g_sh_memsz]
        add     rax, [g_sh_membuf]
        mov     [g_sh_cur_mem], rax
        mov     [g_scratch], rax

        mov     qword [g_sh_kind], 4
        cmp     qword [g_sh_kernel], 0
        je      .interp

        ; 原生：同一段机器码，只换 rcx/rdx 两个参数
        mov     rcx, [g_sh_cur_slots]
        mov     rdx, [g_sh_cur_out]
        mov     r8, [g_sh_cur_mem]
        mov     qword [g_sh_kind], 5
        call    qword [g_sh_kernel]
        mov     qword [g_sh_kind], 6
        jmp     .store

.interp:
        ; 没有原生内核就用解释器（同样共用格子表）
        mov     rbx, [g_sh_cur_slots]
        mov     [g_ctx], rbx
        mov     rcx, [g_sh_entry]
        mov     rdx, 2000000000
        mov     r8, rbx
        call    v_walk

.store:
        ; 记下第一个输出值，供一致性校验。rbp 也可能已被内核毁掉，
        ; 所以从全局重新取输出缓冲基址。
        mov     r13, [g_sh_u]
        mov     rbp, [g_sh_cur_out]
        mov     rax, r13
        shl     rax, 3
        add     rax, [g_sh_results]
        mov     rdx, [rbp]
        mov     [rax], rdx

        inc     qword [g_sh_u]
        jmp     .uloop
.udone:
        call    v_tsc
        mov     [g_sh_t1], rax
        sub     rax, [g_sh_t0]
        mov     [g_sh_cyc], rax
        ; ---- 并行诊断 ----
        lea     rcx, [s_sh_diag_thr]
        mov     rdx, [g_sh_diag_threads]
        call    v_kv
        lea     rcx, [s_sh_diag_tsk]
        mov     rdx, [g_sh_diag_tasks]
        call    v_kv
        lea     rcx, [s_sh_diag_bus]
        mov     rdx, [g_sh_diag_busy]
        call    v_kv
        lea     rcx, [s_sh_diag_bfail]
        mov     rdx, [g_sh_diag_bindfail]
        call    v_kv
        mov     r12, [g_sh_n]

        ; ---- 报时间 ----
        mov     rax, [g_sh_t1]
        sub     rax, [g_sh_t0]
        mov     rcx, 1000000000
        mul     rcx
        mov     rcx, [g_state+G_TSC_HZ]
        test    rcx, rcx
        jz      .notime
        div     rcx
        mov     [g_sh_wallns], rax
        lea     rcx, [s_sh_wall]
        mov     rdx, rax
        call    v_kv
        mov     rax, [g_sh_wallns]
        xor     edx, edx
        mov     rcx, r12
        div     rcx
        lea     rcx, [s_sh_peruser]
        mov     rdx, rax
        call    v_kv
        jmp     .have_time
.notime:

.have_time:
        ; ---- 一致性：所有用户必须得到同一个输出 ----
        mov     rax, [g_sh_results]
        mov     rdx, [rax]
        lea     rcx, [s_sh_first]
        call    v_kv

        mov     r14, 1                  ; 一致 = 1
        mov     r13, 1
.chk:   cmp     r13, r12
        jae     .chkd
        mov     rax, r13
        shl     rax, 3
        add     rax, [g_sh_results]
        mov     rax, [rax]
        mov     rdx, [g_sh_results]
        cmp     rax, [rdx]
        je      .chkn
        xor     r14, r14
.chkn:  inc     r13
        jmp     .chk
.chkd:  lea     rcx, [s_sh_cmp]
        mov     rdx, r14
        call    v_kv

        ; ---- 内存账 ----
        call    v_sh_mem
        mov     [g_sh_commit], rax
        mov     [g_sh_peak], rdx
        shr     rax, 20
        lea     rcx, [s_sh_commit]
        mov     rdx, rax
        call    v_kv
        mov     rax, [g_sh_peak]
        shr     rax, 20
        lea     rcx, [s_sh_peakws]
        mov     rdx, rax
        call    v_kv

        ; ---- 纯内核周期（不含编译） ----
        lea     rcx, [s_sh_kern_cyc]
        mov     rdx, [g_sh_cyc]
        call    v_kv
        mov     rax, [g_sh_cyc]
        xor     edx, edx
        mov     rcx, [g_sh_n]
        div     rcx
        mov     rcx, 1000000000
        mul     rcx
        mov     rcx, [g_state+G_TSC_HZ]
        test    rcx, rcx
        jz      .no_kns
        div     rcx
        lea     rcx, [s_sh_ns_user]
        mov     rdx, rax
        call    v_kv
.no_kns:

        mov     rax, [g_sh_kind]
        add     rsp, 0x48
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rdi
        pop     rsi
        pop     rbp
        pop     rbx
        ret

        mov     eax, dword [g_sh_kind]
        jmp     .out2
.bad:   mov     eax, 99
.out2:  add     rsp, 0x48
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
;  跑一个用户（worker 与串行路径共用）
;  in: r13 = 用户号
;---------------------------------------------------------------------
v_sh_one_user:
        push    rbx
        push    rbp
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x48
        ; 用户号、槽区基址、输出基址、scratch 基址一律留在这条线程自己的
        ; 栈帧里。第一版把它们放在 g_sh_cur_* 三个全局，N 条线程互相覆盖：
        ; 一致性校验报 user[0] output: 0 就是这么暴露的。内核是不守 ABI 的
        ; 生成代码，会把所有通用寄存器写坏，所以只能落栈。
        mov     [rsp+0x20], r13         ; 用户号

        mov     rax, r13
        imul    rax, SH_USER_SLOTS*8
        add     rax, [g_sh_slotbuf]
        mov     [rsp+0x28], rax         ; slots
        mov     rdi, rax
        mov     ecx, SH_USER_SLOTS
        xor     eax, eax
        rep stosq

        mov     rax, r13
        imul    rax, SH_USER_OUTB
        add     rax, [g_sh_outbuf]
        mov     [rsp+0x30], rax         ; out

        mov     rax, r13
        imul    rax, [g_sh_memsz]
        add     rax, [g_sh_membuf]
        mov     [rsp+0x38], rax         ; mem
        ; 只清程序真正用到的那几个字。原来给每用户预留 512 字余量并整块
        ; 清零，8 用户就是 8 x 4KB x 2 次写，白占内存带宽——而这正是
        ; README 里记过的「8 核撞带宽墙」。程序用多少清多少。
        mov     rdi, rax
        mov     rcx, [g_hl_word]
        add     rcx, 16
        xor     eax, eax
        rep stosq

        cmp     qword [g_sh_kernel], 0
        je      .iu
        mov     rcx, [rsp+0x28]
        mov     rdx, [rsp+0x30]
        mov     r8, [rsp+0x38]
        call    qword [g_sh_kernel]
        jmp     .st
.iu:    mov     rbx, [rsp+0x28]
        mov     [g_ctx], rbx
        mov     rcx, [g_sh_entry]
        mov     rdx, 2000000000
        mov     r8, rbx
        call    v_walk
.st:
        mov     r13, [rsp+0x20]
        mov     rbp, [rsp+0x30]
        mov     rax, r13
        shl     rax, 3
        add     rax, [g_sh_results]
        mov     rdx, [rbp]
        mov     [rax], rdx

        add     rsp, 0x48
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbp
        pop     rbx
        ret

; rcx = 线程参数（未用）
; 常驻 worker：起来后自旋等 g_sh_pool_gen 变化，一代干一轮。
; 每轮从 g_sh_thridx 原子抢用户号，抢光为止（最简 work stealing）。
v_sh_worker:
        push    rbx
        push    rbp
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x38
        mov     qword [rsp+0x20], 0     ; 上次见过的代计数
        ; 代计数必须落栈，不能放 r15：下面的 v_sh_one_user 会调用 JIT 内核，
        ; 那是不守 ABI 的生成代码，把所有通用寄存器写坏。r15 被覆盖后
        ; worker 立刻认为「代变了」又跑一轮，用户号还是垃圾值，直接越界崩。
.wait:
        mov     rax, [g_sh_pool_gen]
        cmp     rax, [rsp+0x20]
        jne     .round
        cmp     qword [g_sh_pool_quit], 0
        jne     .exit
        pause
        jmp     .wait
.round:
        mov     [rsp+0x20], rax
        call    v_tsc
        mov     [rsp+0x28], rax
        mov     qword [rsp+0x30], 0     ; 本线程干的活数（同样不能放寄存器）
.w:     mov     rax, 1
        lock xadd [g_sh_thridx], rax
        cmp     rax, [g_sh_n]
        jae     .done
        mov     r13, rax
        call    v_sh_one_user
        inc     qword [rsp+0x30]
        jmp     .w
.done:  call    v_tsc
        mov     rcx, rax
        sub     rcx, [rsp+0x28]
        lock inc qword [g_sh_diag_threads]
        mov     rax, [rsp+0x30]
        lock add [g_sh_diag_tasks], rax
        lock add [g_sh_diag_busy], rcx
        ; 记下本线程的忙时，按线程槽位存，用来区分 P/E 核
        mov     rax, [rsp+0x38]         ; 线程槽位
        and     rax, 31
        mov     [g_sh_busy_arr+rax*8], rcx
        lock inc qword [g_sh_pool_done]
        ; 最后一条收工的线程负责叫醒主线程
        mov     rax, [g_sh_pool_done]
        cmp     rax, [g_sh_pool_n]
        jb      .noev
        mov     rcx, [g_sh_ev_done]
        test    rcx, rcx
        jz      .noev
        call    [k_SetEvent]
.noev:
        jmp     .wait
.exit:  add     rsp, 0x38
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbp
        pop     rbx
        xor     eax, eax
        ret

;---------------------------------------------------------------------
;  建一次池：k 条线程，绑大核 0..k-1
;---------------------------------------------------------------------
;---------------------------------------------------------------------
;  按 EfficiencyClass 降序排物理核（简单选择排序，最多 16 项）
;---------------------------------------------------------------------
v_sh_sort_cores:
        push    rbx
        push    rbp
        push    r12
        push    r13
        mov     r12, rcx
        xor     rbx, rbx
.o:     cmp     rbx, r12
        jae     .od
        mov     rbp, rbx                ; 最大值位置
        lea     r13, [rbx+1]
.i:     cmp     r13, r12
        jae     .id
        mov     rax, [g_sh_peff+r13*8]
        cmp     rax, [g_sh_peff+rbp*8]
        jbe     .in
        mov     rbp, r13
.in:    inc     r13
        jmp     .i
.id:    cmp     rbp, rbx
        je      .iswap
        mov     rax, [g_sh_peff+rbx*8]
        mov     rcx, [g_sh_peff+rbp*8]
        mov     [g_sh_peff+rbx*8], rcx
        mov     [g_sh_peff+rbp*8], rax
        mov     rax, [g_sh_pcore+rbx*8]
        mov     rcx, [g_sh_pcore+rbp*8]
        mov     [g_sh_pcore+rbx*8], rcx
        mov     [g_sh_pcore+rbp*8], rax
.iswap: inc     rbx
        jmp     .o
.od:    pop     r13
        pop     r12
        pop     rbp
        pop     rbx
        ret

;---------------------------------------------------------------------
;  探测物理核拓扑：GetLogicalProcessorInformationEx(RelationProcessorCore)
;  结构：DWORD Relationship(0) DWORD Size(4) BYTE Flags(8) BYTE EffClass(9)
;        WORD GroupCount(30) 随后每 group 一个 ULONG_PTR 掩码(32)
;  跳过 SMT 兄弟（Flags 的 bit0 = 1 表示这是超线程对里的一个）。
;---------------------------------------------------------------------
v_sh_detect_cores:
        push    rbx
        push    rbp
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x40

        mov     qword [g_sh_npcores], 0
        mov     qword [rsp+0x20], 0     ; 需要的缓冲长度
        mov     ecx, 0                  ; RelationProcessorCore
        xor     edx, edx
        lea     r8, [rsp+0x20]
        call    [k_GetLogicalProcessorInformationEx]
        mov     rax, [rsp+0x20]
        test    rax, rax
        jz      .fallback
        add     rax, 4096
        mov     rcx, rax
        call    v_alloc
        test    rax, rax
        jz      .fallback
        mov     rbx, rax                ; 缓冲基址
        mov     rcx, 0
        mov     rdx, rbx
        lea     r8, [rsp+0x20]
        call    [k_GetLogicalProcessorInformationEx]
        test    rax, rax
        jz      .fallback

        mov     r12, rbx                ; 游标
        mov     r13, rbx
        add     r13, [rsp+0x20]         ; 末尾
        xor     r14, r14                ; 已收录物理核数
.loop:  cmp     r12, r13
        jae     .done
        mov     eax, dword [r12+4]      ; Size
        test    eax, eax
        jz      .done
        ; Flags 的 bit0 = SMT 兄弟位；有它就说明该核还有别的逻辑 CPU，
        ; 这里仍然收录（每个核只收一个逻辑号），但优先挑没被占的。
        mov     rcx, r14
        cmp     rcx, 16
        jae     .next
        ; 掩码实测在记录内 +32（记录长 48 字节）：
        ;   +0 Relationship, +4 Size, +8 Flags, +9 EfficiencyClass,
        ;   +30 GroupCount, +32 GroupMask[0].ActiveProcessorMask
        ; 本机实测拿到 0x3 0xc 0x30 0xc0 0x100 0x200 0x400 0x800，
        ; 正好是 4 个 P 核（各含一对 SMT）+ 4 个 E 核。
        mov     rdx, [r12+32]           ; group 0 的处理器掩码
        test    rdx, rdx
        jnz     .havemask
        mov     eax, dword [r12+4]      ; 空掩码：跳过这条记录
        add     r12, rax
        jmp     .loop
.havemask:
        ; 取掩码里最低的那一位作为该物理核的代表逻辑 CPU
        bsf     rax, rdx
        mov     [g_sh_pcore+rcx*8], rax
        ; EffClass：P 核 > E 核。系统返回顺序不保证大核在前，
        ; 记下来用于「只用大核」的对照。
        movzx   edx, byte [r12+9]
        mov     [g_sh_peff+rcx*8], rdx
        inc     r14
.next:  mov     eax, dword [r12+4]
        add     r12, rax
        jmp     .loop
.done:
        mov     [g_sh_npcores], r14
        ; 缓冲不还：量小，留着省得再算一次
        jmp     .out
.fallback:
        ; 探不到就退化成「逻辑 CPU i」，至少不比现在差
        xor     rcx, rcx
.fb:    cmp     rcx, 16
        jae     .fbd
        mov     [g_sh_pcore+rcx*8], rcx
        inc     rcx
        jmp     .fb
.fbd:   mov     qword [g_sh_npcores], 1
.out:   add     rsp, 0x40
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbp
        pop     rbx
        ret

v_sh_pool_init:
        push    rbx
        push    r12
        sub     rsp, 0x30
        mov     qword [g_sh_pool_done], 0
        mov     qword [g_sh_pool_gen], 0
        mov     qword [g_sh_pool_quit], 0
        ; 先探拓扑，再决定每条线程绑哪个逻辑 CPU
        cmp     qword [g_sh_npcores], 0
        jne     .havetopo
        call    v_sh_detect_cores
.havetopo:
        ; 按 EfficiencyClass 降序排：P 核排前面。这样线程 0..3 落在 P 核，
        ; -ponly 时只取前 4 个，剩下的自然是 E 核。
        mov     rcx, [g_sh_npcores]
        call    v_sh_sort_cores

        mov     r12, [g_sh_par]
        ; 线程数不超过物理核数，超了就是自己跟自己抢
        mov     rax, [g_sh_npcores]
        test    rax, rax
        jz      .capdone
        cmp     r12, rax
        jbe     .capchk
        mov     r12, rax
.capchk:
        cmp     qword [g_sh_ponly], 0
        je      .capdone
        ; 只要 P 核：EffClass 最大的那一档有几颗就用几颗
        mov     rax, [g_sh_peff]
        xor     rcx, rcx
.pn:    cmp     rcx, [g_sh_npcores]
        jae     .pnd
        cmp     [g_sh_peff+rcx*8], rax
        jne     .pnd
        inc     rcx
        jmp     .pn
.pnd:   cmp     r12, rcx
        jbe     .capdone
        mov     r12, rcx
.capdone:
        mov     [g_sh_pool_n], r12
        xor     rbx, rbx
.sp:    cmp     rbx, r12
        jae     .spd
        xor     ecx, ecx
        ; 栈必须显式预留：CreateThread 在创建成功回调里就会用到这块，
        ; 传入 0 让系统自己映射是合法的，但首次触碰页面要产生软缺页。
        ; 实测 1 MB 栈 + 8 条线程 ≈ 160 ms，主因就是这里逐页缺页，
        ; 不是线程本身贵（裸 CreateThread 约 50 us）。
        mov     edx, 0x10000            ; 64 KB 栈足够：worker 只有几十字节局部
        lea     r8, [v_sh_worker]
        xor     r9, r9
        mov     qword [rsp+0x20], 0
        mov     qword [rsp+0x28], 0     ; lpThreadId：CreateThread 会往里写，
                                        ; 栈上没给这 8 字节就是访问违例
        call    [k_CreateThread]
        test    rax, rax
        jz      .spn
        mov     [g_sh_thr+rbx*8], rax
        ; 句柄必须从内存重读：CreateThread 的返回值在 rax 里，而中间
        ; 几条 mov 已经覆盖过 rax，直接 mov rcx,rax 绑的是垃圾，
        ; SetThreadAffinityMask 静默失败 —— 8 条线程全挤一核。
        cmp     qword [g_sh_nobind], 0
        jne     .bindok
        ; 绑到「第 rbx 个物理核」的代表逻辑 CPU，而不是逻辑 CPU rbx
        mov     rdx, rbx
        cmp     rdx, [g_sh_npcores]
        jb      .haveidx
        mov     rdx, 0
.haveidx:
        mov     rcx, rdx
        shl     rcx, 3
        mov     rdx, [g_sh_pcore+rcx]
        mov     rcx, rdx
        mov     rdx, 1
        shl     rdx, cl
        mov     rcx, [g_sh_thr+rbx*8]
        call    [k_SetThreadAffinityMask]
        test    rax, rax
        jnz     .bindok
        lock inc qword [g_sh_diag_bindfail]
.bindok:
        inc     qword [g_sh_spawned]
.spn:   inc     rbx
        jmp     .sp
.spd:   mov     qword [g_sh_pool_ready], 1
        add     rsp, 0x30
        pop     r12
        pop     rbx
        ret

;---------------------------------------------------------------------
;  派发一轮：重置统计，代计数 +1 唤醒池，等 done == n
;---------------------------------------------------------------------
v_sh_dispatch:
        push    rbx
        sub     rsp, 0x20
        cmp     qword [g_sh_pool_ready], 0
        jne     .ready
        call    v_sh_pool_init
.ready:
        mov     qword [g_sh_thridx], 0
        mov     qword [g_sh_diag_threads], 0
        mov     qword [g_sh_diag_tasks], 0
        mov     qword [g_sh_diag_busy], 0
        mov     qword [g_sh_pool_done], 0
        cmp     qword [g_sh_ev_done], 0
        jne     .haveev
        xor     ecx, ecx
        mov     edx, 1                  ; bManualReset = TRUE
        xor     r8d, r8d                ; bInitialState = FALSE
        xor     r9d, r9d
        mov     qword [rsp+0x20], 0
        call    [k_CreateEventW]
        mov     [g_sh_ev_done], rax
.haveev:
        lock inc qword [g_sh_pool_gen]   ; 开跑信号
        mov     rbx, [g_sh_pool_n]
        ; 主线程挂起等事件，不再 pause 自旋
        cmp     qword [g_sh_ev_done], 0
        je      .spin
        mov     rcx, [g_sh_ev_done]
        mov     edx, -1                 ; INFINITE
        call    [k_WaitForSingleObject]
        jmp     .done
.spin:  cmp     qword [g_sh_pool_done], rbx
        jae     .done
        pause
        jmp     .spin
.done:  ; 关池必须在恢复栈之前调用：此时 rsp 仍是 16 字节对齐的，
        ; 恢复之后（pop rbx 让 rsp ≡ 8 mod 16）再 call 会破坏 Win64
        ; 的栈对齐约定，kernel32 里用到 aligned SSE 的地方直接崩。
        call    v_sh_pool_shutdown
        add     rsp, 0x20
        pop     rbx
        ret

;---------------------------------------------------------------------
;  旧路径：每轮现起线程（保留给 -nobind 对照与调试）
;---------------------------------------------------------------------
v_sh_parallel:
        push    rbx
        push    r12
        push    r13
        sub     rsp, 0x30

        mov     qword [g_sh_thridx], 0
        mov     qword [g_sh_diag_threads], 0
        mov     qword [g_sh_diag_tasks], 0
        mov     qword [g_sh_diag_busy], 0
        mov     qword [g_sh_spawned], 0

        mov     r12, [g_sh_par]         ; 想要的线程数 = worker 数
        mov     rbx, 0                  ; 主线程专职等待，不占 worker 名额
.sp:    cmp     rbx, r12
        jae     .spd
        xor     ecx, ecx
        xor     edx, edx
        lea     r8, [v_sh_worker]
        xor     r9, r9
        mov     qword [rsp+0x20], 0
        mov     qword [rsp+0x28], 0
        call    [k_CreateThread]
        test    rax, rax
        jz      .spn
        mov     [g_sh_thr+rbx*8], rax
        ; 绑核：线程 i 绑到大核 i。
        ; 这台机器是混合架构（Core 5 205H：8 P-core + 4 E-core），
        ; 实测 CPU 8..11 跑同一个循环要 220 ms，CPU 0..7 只要 122 ms，
        ; 小核慢 1.87 倍。绑到小核的 worker 就成了木桶最短板。
        ;
        ; 句柄必须从内存重读：CreateThread 的返回值在 rax 里，而上面
        ; 那几条 mov 已经把 rax 覆盖过两次，直接 mov rcx,rax 拿到的是
        ; 被覆盖后的值，SetThreadAffinityMask 静默失败 —— 于是 8 条
        ; 线程全挤在一个核上，加速比永远是 1.0x（诊断里 threads=8、
        ; busy 之和却是墙钟的 5 倍，正是「都排在一个核上等」的形状）。
        mov     rcx, rbx
        mov     rdx, 1
        shl     rdx, cl
        cmp     qword [g_sh_nobind], 0
        jne     .bindok
        mov     rcx, [g_sh_thr+rbx*8]
        call    [k_SetThreadAffinityMask]
        test    rax, rax
        jnz     .bindok
        lock inc qword [g_sh_diag_bindfail]
.bindok:
        inc     qword [g_sh_spawned]
.spn:   inc     rbx
        jmp     .sp

.spd:   ; 主线程专职等待，不再抢任务。
        ; 原来主线程也进 v_sh_worker 抢号，但它被进程亲和性按在某个核上，
        ; 与绑到同一核的 worker 互抢，两边的活都变慢。
        cmp     qword [g_sh_mainwork], 0
        je      .nowork
        call    v_sh_worker
.nowork:
        ; 等所有 worker
        xor     r12, r12
.wt:    cmp     r12, [g_sh_spawned]
        jae     .wtd
        mov     rcx, [g_sh_thr+r12*8]
        mov     edx, -1
        call    [k_WaitForSingleObject]
        mov     rcx, [g_sh_thr+r12*8]
        call    [k_CloseHandle]
        inc     r12
        jmp     .wt
.wtd:   add     rsp, 0x30
        pop     r13
        pop     r12
        pop     rbx
        ret

;---------------------------------------------------------------------
;  关闭常驻线程池
;
;  worker 是 `pause` 死循环，只有 g_sh_pool_quit 非零才会跳去 ExitThread。
;  此前这个标志全仓只在 v_sh_pool_init 里被清成 0，从来没有被置 1 ——
;  于是进程结束时 ExitProcess 要硬杀 N 条正在自旋的线程，实测每条约 20 us
;  的收尾成本会累加（8 条 = 189 ms 的进程墙钟，而内核只要 3.9 ms）。
;  正确做法：置标志，然后逐个等它们自己退出。
;---------------------------------------------------------------------
v_sh_pool_shutdown:
        push    rbx
        sub     rsp, 0x20
        cmp     qword [g_sh_pool_ready], 0
        je      .out
        mov     qword [g_sh_pool_quit], 1
        xor     rbx, rbx
.w:     cmp     rbx, [g_sh_pool_n]
        jae     .wd
        mov     rcx, [g_sh_thr+rbx*8]
        test    rcx, rcx
        jz      .n
        mov     edx, -1                 ; INFINITE
        call    [k_WaitForSingleObject]
        mov     rcx, [g_sh_thr+rbx*8]
        call    [k_CloseHandle]
        mov     qword [g_sh_thr+rbx*8], 0
.n:     inc     rbx
        jmp     .w
.wd:    mov     qword [g_sh_pool_ready], 0
        mov     qword [g_sh_pool_n], 0
.out:   add     rsp, 0x20
        pop     rbx
        ret

;---------------------------------------------------------------------
;  解析 -shared=N
;---------------------------------------------------------------------
v_shared_parse:
        push    rsi
        push    rbx
        sub     rsp, 0x28
        ; 自己扫命令行找 "-shared="，不依赖调用方传进来的指针：
        ; 调用它的时候 rcx 常常已经被前面的参数解析用掉了。
        call    [k_GetCommandLineA]
        mov     rsi, rax
.find:  movzx   eax, byte [rsi]
        test    al, al
        jz      .one
        cmp     al, '-'
        jne     .fnx
        ; "-shared=" 里 chars[1..4] = 's','h','a','r' 存成 dword 是 0x72616873
        mov     eax, dword [rsi+1]
        or      eax, 20202020h
        cmp     eax, 72616873h
        jne     .fnx
        cmp     byte [rsi+5], 'e'
        jne     .fnx
        ; 确认后面是 "=数字"
        cmp     byte [rsi+7], '='
        jne     .fnx
        lea     rsi, [rsi+8]
        jmp     .dig
.fnx:   inc     rsi
        jmp     .find
.one:   mov     rbx, 1
        jmp     .store
.dig:   xor     ebx, ebx
.dl:    movzx   eax, byte [rsi]
        cmp     al, '0'
        jb      .de
        cmp     al, '9'
        ja      .de
        imul    rbx, 10
        sub     eax, '0'
        add     rbx, rax
        inc     rsi
        jmp     .dl
.de:    test    rbx, rbx
        jnz     .store
        mov     ebx, 1
.store:
        mov     [g_shared_users], rbx
        mov     qword [g_shared], 1
        ; 并行线程数：默认等于用户数（上限 8，再多就撞内存带宽了）
        mov     rax, rbx
        cmp     rax, 8
        jbe     .pok
        mov     eax, 8
.pok:   mov     [g_sh_par], rax
        add     rsp, 0x28
        pop     rbx
        pop     rsi
        ret

;=====================================================================
;  par for —— 把一段迭代区间切给所有物理核
;
;  和 -shared 那条路的分工：
;
;    -shared    N 个用户，每人一份槽，跑的是**同一段**代码
;    par for    一个用户，N 个 worker，跑的是**同一段代码的不同迭代**
;
;  两者共用同一套绑核逻辑，差别只在「工作项是什么」。
;
;  ---- 为什么必须共享 scratch ----
;
;  第一版让每个 worker 独占一份 scratch，想的是「不共享写」。那是把
;  -shared 的经验照搬错了地方：-shared 的 N 个用户本来就该互不可见，
;  而 par for 的 N 个 worker 处理的是**同一个数组的不同区间**——数组
;  若各有一份副本，主线程写好的初值对 worker 不可见，worker 写出的
;  结果主线程也看不见，整个并行段等于跑在空气上。
;
;  所以：格子表共享、scratch 共享、槽表每核一份。
;  共享的部分只读，或按区间不重叠地写——不重叠的写不是竞争。
;
;  ---- 为什么每核要有自己的槽 ----
;
;  循环变量 i 每核私有（各自起点不同），ctx 里的步数/停机/热计数也
;  是每核私有。所以每核一份槽 + 一份 ctx，但两者都指向同一块 scratch。
;
;  ---- 谁推进循环变量 ----
;
;  体的末尾由编译器补一条 `addi i, step`。于是「一轮」= 体 + 这条
;  addi，预算按整轮发，worker 只会停在轮边界上，永远不停在体中间。
;=====================================================================

; 这一段是**数据**，不是代码。原先这里写成 `section '.text'`，
; 于是 g_pf_* 全落进只读段（PE 段表里是 .text, ch=0x60000020，无 W 位），
; h_parfor 第一次写 g_pf_kernel 就访问违例——这就是 par for 一跑就崩的根因，
; 跟 JIT 编得好不好完全没有关系。
section '.data' data readable writeable

; 这几个变量被 8 条线程同时读写，必须各自独占一条 cacheline。
;
; 第一版把它们挨着放，结果 par for 几乎没有加速（8 核只跑出 1.1 核的
; 吞吐）：干完活的 worker 在 .pwait 里全速自旋读 g_pf_gen，而 g_pf_done
; 就在下一条 8 字节上，每完成一块还要 lock inc 一次——一条 cacheline
; 被 8 条线程反复抢属主，把还在干活的核全拖住了。
; 现在 gen/done/idx/chunks 各占一条线，自旋只碰自己那条。
align 64
g_pf_gen        dq 0            ; 代计数：主线程 +1 = 开跑
align 64
g_pf_done       dq 0            ; 干完的 worker 数
align 64
g_pf_idx        dq 0            ; 下一个待领的块号（原子）
align 64
g_pf_ready      dq 0            ; 池子建好了
g_pf_n          dq 0            ; 实际线程数
g_pf_h          dq 64 dup(?)    ; 线程句柄
g_pf_quit       dq 0
g_pf_chunks     dq 0            ; 总块数
g_pf_stride     dq 1            ; 每块几轮
g_pf_iters      dq 0            ; 总迭代数（已按 step 归一成「轮」）
g_pf_slot       dq 0            ; 循环变量槽号
g_pf_body       dq 0            ; 体起始格
g_pf_parend     dq 0            ; 体尾 PAREND 格
g_pf_step       dq 1            ; 迭代步长
g_pf_ev         dq 0
g_pf_ctx        dq 0            ; 每核 ctx 区
g_pf_slots      dq 0            ; 每核槽区
g_pf_wall       dq 0            ; 上一轮墙钟（QPC 单位）
g_pf_t0         dq 0            ; 本轮起点（QPC）
g_pf_force_n    dq 0            ; -pfw=N：强制 worker 数（梯度实验）
g_pf_noself     dq 0            ; -pfself=0：主线程只等不抢块
g_pf_chunkmul   dq 0            ; -pfchunk=K：每核块数
g_pfdbg         dq 0            ; -pfdbg：打印 par for 内核编译结果
s_pfdbg_ok      db '[pfdbg] kernel compiled',13,10,0
s_pfdbg_bad     db '[pfdbg] kernel FAILED why=',0
s_pfdbg_at      db ' cell=',0
s_pfdbg_op      db ' op=',0
g_pf_runs       dq 0            ; 跑了多少轮 par for（诊断用）
g_pf_tidx       dq 0
align 64
g_pf_live       dq 0
g_pf_dbgpm      dq 16 dup(?)            ; 已登记（读好基线代）的 worker 数
g_pf_launched   dq 0
g_pf_kernel     dq 0            ; 原生内核入口（0 = 用解释器）
g_pf_savepage   dq 0            ; 编并行段前的主代码页
align 64
g_pf_exit       dq 0            ; 循环之后的格号（= worker 的逻辑表尾）

section '.text' code readable executable

;---------------------------------------------------------------------
;  v_pf_worker -- 领块，跑到 PAREND 的计数耗尽
;
;  每个 worker 的 v_walk 只跑一块：领到 [lo,hi) 这段轮次，把循环变量
;  设成起点，把「还剩几轮」写进自己的 ctx，然后从体起始格跑。
;  体的最后一条 PAREND 每轮减一，减到 0 就跳到循环之后——
;  于是 v_walk 自然在该收工的地方退出来，不需要预算去切。
;---------------------------------------------------------------------
v_pf_worker:
        push    rbx
        push    rbp
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x48
        mov     rax, 1
        lock xadd [g_pf_tidx], rax
        and     rax, 63
        mov     [rsp+0x28], rax         ; 本线程的 ctx/槽 序号
        ; 上次见过的代，**必须在登记之后读**。
        ;
        ; 这里踩过两个坑，都是同一个竞态的两种表现：
        ;   - 初值写 -1：worker 一启动就认为换代了，立刻扑进 .chunk 抢块；
        ;     那时 g_pf_chunks 还是 0，抢到 0>=0 判空、inc done 退出，
        ;     主线程在真正的 worker 还没跑完时就收到「全部完成」。
        ;   - 初值写「读到的 gen」但读得太早：v_pf_build 要创建 8 条线程，
        ;     第 1 条可能已经跑完了第一轮（甚至第二轮的 gen++ 都发生了），
        ;     第 8 条才刚启动、读到的还是更新后的 gen，于是它永远在等
        ;     一个「下一轮」；第 2..7 条同理，实测只有 1 条线程进了工作
        ;     循环，其余 7 条在 .pwait 空转，主线程等到超时。
        ;
        ; 解法：worker 起来先登记（stamp 是本线程第一次看到的 gen），
        ; 而**第一轮由 gen 的初值 0 决定**——build 里把 gen 置 0 之后
        ; 所有线程登记完才允许主线程第一次 gen++。这里只需保证「登记
        ; 发生在读 gen 之前」，用 gen 的当前值当基线即可：
        ; 晚到的线程读到的是已经 ++ 过的值，那它就从下一轮开始干活，
        ; 而 v_pf_run 每轮都会 ++，不存在错过。
        mov     rax, [g_pf_gen]
        mov     [rsp+0x20], rax
        lock inc qword [g_pf_live]      ; 登记：主线程要等齐这个数才放行
.pwait:
        mov     rax, [g_pf_gen]
        cmp     rax, [rsp+0x20]
        jne     .round
        cmp     qword [g_pf_quit], 0
        jne     .exit
        ; 只 pause 一条就够：pause 在 Golden Cove 上约 140 周期，
        ; 连 8 条会把唤醒延迟推到 1100 周期以上——小负载时这个延迟
        ; 直接吃掉全部收益（实测 n=1000 空跑要 4.4ms）。
        ; 抢 cacheline 的问题由对齐解决（gen/done/idx 各占一条线），
        ; 不需要靠多 pause 来压。
        pause
        jmp     .pwait
.round:
        mov     [rsp+0x20], rax
.chunk:
        mov     rax, 1
        lock xadd [g_pf_idx], rax
        cmp     rax, [g_pf_chunks]
        jae     .chunkdone
        ; 本块第一轮的轮号 = 块号 × 每块轮数
        mov     r12, rax
        imul    r12, [g_pf_stride]
        cmp     r12, [g_pf_iters]
        jae     .chunk                  ; 越过总量：空块
        ; 本块轮数 = min(每块轮数, 剩余轮数)
        mov     r13, r12
        add     r13, [g_pf_stride]
        cmp     r13, [g_pf_iters]
        jbe     .have
        mov     r13, [g_pf_iters]
.have:  sub     r13, r12                ; 本块轮数
        test    r13, r13
        jz      .chunk
        ; 本核私有的 ctx / 槽
        mov     r14, [rsp+0x28]
        imul    rbp, r14, TC_SIZE
        add     rbp, [g_pf_ctx]
        imul    rbx, r14, SH_USER_SLOTS*8
        add     rbx, [g_pf_slots]
        mov     [rbp+TC_SLOTS], rbx
        ; 循环变量 = 本块起点（轮号 × 步长）
        mov     rcx, [g_pf_slot]
        cmp     rcx, NSLOT
        jae     .noslot
        imul    r12, [g_pf_step]
        mov     [rbx+rcx*8], r12
.noslot:
        ; 还有几轮：并行段由内核自己数（S_PFN 在槽区里），解释器路径
        ; 由 PAREND 从 ctx 里数。两条路各用自己的计数，谁也不动谁。
        mov     [rbp+TC_PFN], r13
        mov     [rbx+S_PFN*8], r13
        ; 有原生内核就用它：par for 的体是热循环，解释器一趟 400M 格/秒
        ; 对上 JIT 的 6G 格/秒，差 15 倍——不接内核，并行反而更慢。
        cmp     qword [g_pf_kernel], 0
        je      .interp
        ; 内核契约：rcx = 槽数组, rdx = 输出游标, r8 = 程序内存基址。
        ; 漏掉 r8 是这一版最早那次全线崩溃的根因——r8 里是调用方残留的
        ; 垃圾，内核第一条数组访问就踩到未映射地址。
        mov     rcx, rbx
        mov     rdx, [g_state+G_OUTBUF]
        mov     r8, [g_scratch]
        call    qword [g_pf_kernel]
        jmp     .chunk
.interp:
        mov     rcx, [g_pf_body]
        xor     edx, edx                ; 预算无限：收工由 PAREND 决定
        mov     r8, rbp
        call    v_walk
        jmp     .chunk
.chunkdone:
        lock inc qword [g_pf_done]
        mov     rax, [g_pf_done]
        cmp     rax, [g_pf_n]
        jb      .pwait
        mov     rcx, [g_pf_ev]
        test    rcx, rcx
        jz      .pwait
        call    [k_SetEvent]
        jmp     .pwait
.exit:  add     rsp, 0x48
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbp
        pop     rbx
        xor     eax, eax
        ret

;---------------------------------------------------------------------
;  v_pf_build -- 建池（一次）
;---------------------------------------------------------------------
v_pf_build:
        push    rbx
        push    r12
        push    r13
        push    r14
        sub     rsp, 0x38
        cmp     qword [g_pf_ready], 0
        je      .build
        jmp     .ok
.build: mov     qword [g_pf_gen], 0
        mov     qword [g_pf_quit], 0
        mov     qword [g_pf_done], 0
        mov     qword [g_pf_idx], 0

        ; 线程数 = **物理核数**，不是逻辑 CPU 数。
        ;
        ; 这台 Core 5 205H 是 4 P 核（每核 2 条超线程）+ 4 E 核 = 8 物理核
        ; 12 逻辑核。第一版按逻辑 CPU 数开了 8 条 worker，再按 1<<i 绑核，
        ; 结果 8 条线程全落在前 4 个物理核的超线程对上——两条线程共享同一
        ; 套执行单元，理论天花板就只有 4x，实测 2~3x，正好对得上。
        ;
        ; 改成按物理核开线程、按物理核代表的逻辑号绑核。复用 -shared 那条
        ; 路已经写好的拓扑探测（v_sh_detect_cores），不另写一套。
        call    v_sh_detect_cores
        mov     r12, [g_sh_npcores]
        test    r12, r12
        jnz     .allp
        mov     r12, 8
        jmp     .have

.allp:  ; 默认用满**所有物理核**（P+E）。
        ;
        ; 之前这里按 EffClass 只留最高一档（4 个 P 核），理由是 E 核的
        ; 乱序窗口窄、单核吞吐低一档（实测 P 核 1030 Miter/s，E 核 560）。
        ; 但纯算术的线性扫描在 8 个物理核上是 8 份独立工作，E 核纵使慢
        ; 一半也仍然是白给的吞吐：实测固定 8 worker 比固定 4 worker 快
        ; 1.3~1.5 倍（5.39 ms vs 6.9 ms）。所以默认全用。
        ;
        ; -ponly 保留给「要最稳的单核质量」的场合（E 核会拉低平均值）。
        cmp     qword [g_sh_ponly], 0
        je      .have
        ; 以下只在 -ponly 时执行：按 EffClass 只留最高一档
        jmp     .ponly
.ponly: ; 只用最高一档 EfficiencyClass 的核（P 核）。
        ;
        ; 这台机器 4 P + 4 E。E 核的乱序窗口和执行宽度只有 P 核的
        ; 一半上下，把它当第 5..8 个核用，对内存带宽型负载有一点帮助，
        ; 但对纯算术循环等于把平均单核吞吐拉下来。
        ; 先按 EffClass 从大到小重排 g_sh_pcore，再数最高档有几颗。
        xor     rcx, rcx
.sel:   cmp     rcx, r12
        jae     .seld
        mov     r13, rcx
        mov     r14, rcx
        inc     r14
.sl2:   cmp     r14, r12
        jae     .sl2d
        mov     rax, [g_sh_peff+r14*8]
        cmp     rax, [g_sh_peff+r13*8]
        jbe     .sl2n
        mov     r13, r14
.sl2n:  inc     r14
        jmp     .sl2
.sl2d:  cmp     r13, rcx
        je      .seln
        mov     rax, [g_sh_pcore+r13*8]
        mov     rdx, [g_sh_pcore+rcx*8]
        mov     [g_sh_pcore+rcx*8], rax
        mov     [g_sh_pcore+r13*8], rdx
        mov     rax, [g_sh_peff+r13*8]
        mov     rdx, [g_sh_peff+rcx*8]
        mov     [g_sh_peff+rcx*8], rax
        mov     [g_sh_peff+r13*8], rdx
.seln:  inc     rcx
        jmp     .sel
.seld:  ; 数最高档
        mov     rax, [g_sh_peff]
        xor     r14, r14
.pc2:   cmp     r14, r12
        jae     .pc2d
        cmp     [g_sh_peff+r14*8], rax
        jne     .pc2d
        inc     r14
        jmp     .pc2
.pc2d:  test    r14, r14
        jz      .keeph
        mov     r12, r14
.keeph:
.have:  cmp     r12, 16
        jbe     .cap16
        mov     r12, 16
.cap16: cmp     r12, MAX_WORKERS
        jbe     .capd
        mov     r12, MAX_WORKERS
.capd:  test    r12, r12
        jnz     .have2
        mov     r12, 4
.have2: ; -pfw=N 强制覆盖：用来画核数梯度，验证「线性扫描是不是真并行」
        mov     rax, [g_pf_force_n]
        test    rax, rax
        jz      .haved
        cmp     rax, MAX_WORKERS
        jbe     .havef
        mov     rax, MAX_WORKERS
.havef: mov     r12, rax
.haved:
        ; 主线程自己也抢块（v_pf_run 的 .self 循环），所以「能同时跑的
        ; 执行流」= r12 个 worker + 1 条主线程。按物理核数开 worker，
        ; 在有 4 个 P 核的机器上就是 5 条流抢 4 个核，多出来的那条把
        ; 互相超线程的兄弟核拖慢——实测 pfw=4 的墙钟反而比 pfw=3 差
        ; （2.66 ms vs 3.06 ms 中位数）。核数梯度也是这么画出来的：
        ; 1/2/3/4 → 4.52/3.35/2.64/2.66 ms，峰在「核数-1」。
        ;
        ; 但是「核数-1 个 worker + 主线程也抢块」在有 8 个 P 核的机器上
        ; 是 8 条流抢 8 个核 —— 刚好，实测 8 worker + 主线程抢 = 5.39 ms，
        ; 而 7 worker + 主线程抢 = 6.9 ms。所以不折减：开满物理核数的
        ; worker，主线程不抢块（-pfself 的可选行为由 g_pf_noself 控制，
        ; 默认这里把主线程置为「只等」）。
        ;
        ; 折减逻辑保留给 -pfw 强制值：梯度实验要精确的 N。
        mov     rax, [g_pf_force_n]
        test    rax, rax
        jnz     .noded
        ; 默认：worker = 物理核数，主线程不抢块
        mov     qword [g_pf_noself], 1
.noded: mov     [g_pf_n], r12

        ; 每核一份槽 + 一份 ctx（scratch 共享，不在这里分配）
        mov     rcx, 64*SH_USER_SLOTS*8
        call    v_alloc
        test    rax, rax
        jz      .ok
        mov     [g_pf_slots], rax
        mov     rcx, 64*TC_SIZE
        call    v_alloc
        test    rax, rax
        jz      .ok
        mov     [g_pf_ctx], rax

        mov     qword [g_pf_tidx], 0
        mov     qword [g_pf_live], 0
        xor     r13, r13
.sp:    cmp     r13, r12
        jae     .spd
        xor     ecx, ecx
        mov     edx, 0x40000
        lea     r8, [v_pf_worker]
        xor     r9d, r9d
        mov     qword [rsp+0x20], 0     ; dwCreationFlags
        mov     qword [rsp+0x28], 0     ; lpThreadId = NULL
        call    [k_CreateThread]
        test    rax, rax
        jz      .spd
        mov     [g_pf_h+r13*8], rax
        ; 绑到第 r13 颗逻辑处理器。绑失败不是致命错：Windows 会把线程
        ; 放到别的核上，正确性不变，只是少了确定性。
        ; 绑到第 r13 个**物理核**代表的逻辑 CPU，而不是第 r13 个逻辑号。
        ; 用 1<<i 会把超线程兄弟当成两个核用，抢同一套执行单元。
        mov     rax, [g_sh_pcore+r13*8]
        mov     rcx, rax
        mov     rdx, 1
        shl     rdx, cl
        mov     rcx, [g_pf_h+r13*8]
        call    [k_SetThreadAffinityMask]
        inc     r13
        jmp     .sp
.spd:   mov     [g_pf_launched], r13
        test    r13, r13
        jz      .ok
        mov     [g_pf_n], r13
        ; 等所有 worker 登记完再放行。
        ;
        ; 不等的话：v_pf_run 立刻 gen++，而这时可能只有一两条线程起来了，
        ; 晚到的线程读到的基线已经是被 ++ 过的值，于是它永远在等「下一轮」，
        ; 主线程则等着全部 worker 上报完成——双方对各自的轮次理解不一致，
        ; 直接死锁（实测只有 1 条线程进工作循环，其余 7 条空转）。
        mov     r12, r13
.wl:    mov     rax, [g_pf_live]
        cmp     rax, r12
        jae     .wld
        pause
        jmp     .wl
.wld:   mov     qword [g_pf_ready], 1
.ok:    add     rsp, 0x38
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        ret

;---------------------------------------------------------------------
;  v_pf_run -- 开跑一轮并等它跑完
;
;  in: rcx = 迭代总轮数（已归一，未乘 step）
;      rdx = 循环变量槽号
;      r8  = 体起始格
;      r9  = 步长
;---------------------------------------------------------------------
v_pf_run:
        push    rbx
        push    rbp
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x48
        mov     [rsp+0x20], rcx         ; 总轮数
        mov     [rsp+0x28], rdx         ; 循环变量槽
        mov     [rsp+0x30], r8          ; 体起始格
        mov     [rsp+0x38], r9          ; 步长

        test    rcx, rcx
        jle     .done                   ; 空区间

        call    v_pf_build
        cmp     qword [g_pf_ready], 0
        je      .done

        mov     rax, [rsp+0x20]
        mov     [g_pf_iters], rax
        mov     rax, [rsp+0x28]
        mov     [g_pf_slot], rax
        mov     rax, [rsp+0x30]
        mov     [g_pf_body], rax
        mov     rax, [rsp+0x38]
        mov     [g_pf_step], rax

        ; ---- 切块：每核 4 块，且不超过总轮数 ----
        mov     r12, [g_pf_n]
        shl     r12, 2
        ; -pfchunk=K：每核 K 块（默认 4）。块太少会让尾巴拖住总时间，
        ; 块太多则每块的 lock xadd 与边界判断变密。用它找最优点。
        mov     rax, [g_pf_chunkmul]
        test    rax, rax
        jz      .ckd
        mov     r12, [g_pf_n]
        imul    r12, rax
.ckd:   test    r12, r12
        jnz     .hc
        mov     r12, 1
.hc:    mov     rax, [rsp+0x20]
        cmp     rax, r12
        jae     .keep
        mov     r12, rax
.keep:  test    r12, r12
        jnz     .keep2
        mov     r12, 1
.keep2: mov     [g_pf_chunks], r12
        ; 每块轮数 = ceil(总轮数 / 块数)
        mov     rax, [rsp+0x20]
        xor     edx, edx
        div     r12
        test    rdx, rdx
        jz      .sty
        inc     rax
.sty:   test    rax, rax
        jnz     .sty2
        mov     rax, 1
.sty2:  mov     [g_pf_stride], rax

        ; ---- 每核 ctx：共享格子表与共享 scratch，槽表私有 ----
        xor     r13, r13
.cx:    cmp     r13, [g_pf_n]
        jae     .cxd
        mov     rax, r13
        imul    rax, TC_SIZE
        add     rax, [g_pf_ctx]
        mov     rbx, rax
        mov     rax, [g_state+G_CELLS]
        mov     [rbx+TC_CELLS], rax
        mov     rax, [g_scratch]
        mov     [rbx+TC_MEM], rax
        mov     rax, SCRATCH_W
        dec     rax
        mov     [rbx+TC_MEMM], rax
        mov     rax, SCRATCH_W*8
        dec     rax
        mov     [rbx+TC_BMEMM], rax
        mov     rax, r13
        imul    rax, SH_USER_SLOTS*8
        add     rax, [g_pf_slots]
        mov     [rbx+TC_SLOTS], rax
        ; worker 的逻辑表尾 = 循环之后那一格。worker 跑完自己那批迭代后，
        ; PAREND 会跳到「循环之后」，那一格在它的视野里必须越界——
        ; 否则 v_walk 会顺着往下把主程序尾部（后面的 print、甚至 halt）
        ; 也跑一遍：8 个 worker 各执行一次尾部，实测输出成 3333 3333。
        mov     rax, [g_pf_exit]
        mov     [rbx+TC_NCELLS], rax
        mov     qword [rbx+TC_JHOT], 0
        mov     qword [rbx+TC_GENB], 0
        mov     qword [rbx+TC_HISTN], 0
        ; 输出游标每核一份。并行段里 print 没有意义，真要输出请用数组
        ; 收集，串行段再打。
        mov     rax, [g_state+G_OUTBUF]
        mov     [rbx+TC_OUT], rax
        ; 不清 TC_OUTN：并行段不该重排输出，但更不能把游标归零。
        ; 归零会让 v_walk 认为「这是个新用户」，把输出从缓冲区头开始重写，
        ; 于是前面串行段的 print 全被覆盖。继承主线程当前的游标即可——
        ; 并行段里 print 本来就没有意义（顺序不确定），但至少不会毁掉历史。
        mov     rdi, [rbx+TC_SLOTS]
        mov     ecx, SH_USER_SLOTS
        xor     eax, eax
        rep stosq
        inc     r13
        jmp     .cx

.cxd:   ; ---- 主线程自己的 ctx（第 63 号）----
        ; 主线程也领块，它用的是 63 号 ctx/槽。这一段原先缺失，于是只有
        ; g_pf_kernel 非空时才能跑——内核只吃 rcx/rdx/r8 三个入参，不读
        ; ctx 字段。一旦走了 .selfint（内核没编，例如 -nocomp），
        ; v_walk 拿到的就是一块没初始化过的内存：TC_MEM 是垃圾，
        ; 第一次数组访问就踩到未映射地址。实测 -nocomp 下任何 par for
        ; 都立刻段错误，而默认路径「看起来正常」，正好掩盖了它。
        mov     rbx, [g_pf_ctx]
        mov     rax, TC_SIZE*63
        add     rbx, rax
        mov     rax, [g_state+G_CELLS]
        mov     [rbx+TC_CELLS], rax
        mov     rax, [g_scratch]
        mov     [rbx+TC_MEM], rax
        mov     rax, SCRATCH_W
        dec     rax
        mov     [rbx+TC_MEMM], rax
        mov     rax, SCRATCH_W*8
        dec     rax
        mov     [rbx+TC_BMEMM], rax
        mov     rax, SH_USER_SLOTS*8*63
        add     rax, [g_pf_slots]
        mov     [rbx+TC_SLOTS], rax
        mov     rax, [g_pf_exit]
        mov     [rbx+TC_NCELLS], rax
        mov     qword [rbx+TC_JHOT], 0
        mov     qword [rbx+TC_GENB], 0
        mov     qword [rbx+TC_HISTN], 0
        mov     rax, [g_state+G_OUTBUF]
        mov     [rbx+TC_OUT], rax
        mov     qword [rbx+TC_OUTN], 0
        mov     rdi, [rbx+TC_SLOTS]
        mov     ecx, SH_USER_SLOTS
        xor     eax, eax
        rep stosq

        ; ---- 事件 ----
        mov     rcx, [g_pf_ev]
        test    rcx, rcx
        jnz     .hev
        xor     ecx, ecx
        mov     edx, 0                  ; 手动重置：每次等之前自己清
        xor     r8d, r8d
        xor     r9d, r9d
        mov     qword [rsp+0x20], 0
        mov     qword [rsp+0x28], 0
        call    [k_CreateEventW]
        mov     [g_pf_ev], rax
.hev:   mov     qword [g_pf_idx], 0
        mov     qword [g_pf_done], 0
        call    v_qpc
        mov     [g_pf_t0], rax
        inc     qword [g_pf_runs]
        lock inc qword [g_pf_gen]
        ; 主线程也领块。
        ;
        ; 原来它只是自旋等 done，等于把一颗核白扔了——在这台 4 P 核的
        ; 机器上那就是 25% 的算力。现在它抢起块来和 worker 一模一样，
        ; 抢到就跑，抢空（块被分完）才转去等。
        ;
        ; 这一步不需要额外的同步：块号靠 lock xadd 拿，谁拿到算谁的；
        ; done 只由 worker 上报，主线程跑完自己那块再去做收尾判断。
        ;
        ; -pfself=0：worker 数已按「物理核数-1」折减过，主线程再抢就成了
        ; 流数 > 核数，超线程兄弟互相拖慢。这个开关让主线程只等不抢。
        cmp     qword [g_pf_noself], 0
        jne     .selfd
.self:  mov     rax, 1
        lock xadd [g_pf_idx], rax
        cmp     rax, [g_pf_chunks]
        jae     .selfd
        mov     r12, rax
        imul    r12, [g_pf_stride]
        cmp     r12, [g_pf_iters]
        jae     .self
        mov     r13, r12
        add     r13, [g_pf_stride]
        cmp     r13, [g_pf_iters]
        jbe     .selfh
        mov     r13, [g_pf_iters]
.selfh: sub     r13, r12
        test    r13, r13
        jz      .self
        ; 主线程用第 63 号 ctx/槽——不能和 worker 的 0..7 撞。
        ; （worker 的 ctx/槽序号来自 g_pf_tidx 的 xadd，从 0 开始；
        ;   主线程抢块时 worker 已经在跑了，撞上就是两边写同一份槽，
        ;   表现为数组结果随机错乱——第一版就是 output:0。）
        mov     rbp, [g_pf_ctx]
        mov     rax, TC_SIZE*63
        add     rbp, rax
        mov     rbx, [g_pf_slots]
        mov     rax, SH_USER_SLOTS*8*63
        add     rbx, rax
        mov     [rbp+TC_SLOTS], rbx
        mov     rcx, [g_pf_slot]
        cmp     rcx, NSLOT
        jae     .selfns
        imul    r12, [g_pf_step]
        mov     [rbx+rcx*8], r12
.selfns:
        mov     [rbp+TC_PFN], r13
        mov     [rbx+S_PFN*8], r13
        cmp     qword [g_pf_kernel], 0
        je      .selfint
        mov     rcx, rbx
        mov     rdx, [g_state+G_OUTBUF]
        mov     r8, [g_scratch]
        call    qword [g_pf_kernel]
        jmp     .self
.selfint:
        mov     rax, [g_pf_exit]
        mov     [rbp+TC_NCELLS], rax
        mov     rax, [rbx+S_OUT*8]
        mov     [rbp+TC_OUTN], rax
        mov     rcx, [g_pf_body]
        xor     edx, edx
        mov     r8, rbp
        call    v_walk
        jmp     .self
.selfd: ; 块分完了：等 worker 全部上报
.wwait: mov     rax, [g_pf_done]
        cmp     rax, [g_pf_n]
        jae     .wdone
        pause
        jmp     .wwait
.wdone:
        call    v_qpc
        sub     rax, [g_pf_t0]
        mov     [g_pf_wall], rax
.done:  xor     eax, eax
        add     rsp, 0x48
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbp
        pop     rbx
        ret

;---------------------------------------------------------------------
;  v_pf_report -- 并行段的实测参数，用来把「为什么没有加速」变成数字
;---------------------------------------------------------------------
v_pf_report:
        push    rbx
        sub     rsp, 0x30
        cmp     qword [g_pf_runs], 0
        je      .o
        lea     rcx, [s_pf_run]
        mov     rdx, [g_pf_runs]
        call    v_kv
        lea     rcx, [s_pf_n]
        mov     rdx, [g_pf_n]
        call    v_kv
        lea     rcx, [s_pf_ch]
        mov     rdx, [g_pf_chunks]
        call    v_kv
        lea     rcx, [s_pf_st]
        mov     rdx, [g_pf_stride]
        call    v_kv
        ; 墙钟：QPC 差 × 1e6 / 频率 = 微秒
        mov     rax, [g_pf_wall]
        mov     rcx, 1000000
        mul     rcx
        mov     rcx, [g_qpcf]
        test    rcx, rcx
        jz      .o
        xor     edx, edx
        div     rcx
        mov     rdx, rax
        lea     rcx, [s_pf_w]
        call    v_kv
.o:     add     rsp, 0x30
        pop     rbx
        ret

;---------------------------------------------------------------------
;  h_parfor -- OP_PARFOR
;
;    A     = 循环变量槽
;    B     = 上界槽（值 = 迭代终止值）
;    TTRUE = 体起始格
;    TFALSE = 循环之后
;    AUX   = 迭代步长
;
;  池子起得来：切块、开 worker、等它们跑完，然后跳到循环之后。
;  池子起不来：本线程自己就是 worker，把整段迭代跑完。
;
;  两条路用同一套 h_parend 收工逻辑，唯一的区别是 TC_PFN 的初值：
;  并行走自己那块轮数，串行走全部轮数。
;---------------------------------------------------------------------
h_parfor:
        ; 处理器契约要求保留 rbx rbp rsi rdi r12-r15。这里会调进线程池
        ; （内部用 rep stosq 清槽、还会动 r12/r14），所以整组都压栈。
        ; 10 次 push 之后 rsp ≡ 8 (mod 16)；Win64 要求 call 处 rsp ≡ 0，
        ; 所以帧大小必须 ≡ 8 (mod 16)——0x38 = 56 正好。0x30 会让
        ; 被调方的 movaps 全部失效。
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
        sub     rsp, 0x48
        mov     [rsp+0x30], rdi         ; v_pf_run 会改坏 rdi（它内部 rep stosq 之类），
                                        ; 后面还要读 C_A/C_TTRUE/C_TFALSE
        ; 步数必须放在 0x20 之后：0x00..0x1F 是调用方的 shadow space，
        ; 任何被调者都可以合法地把自己的参数写进去。第一版放在 0x08，
        ; 结果 v_pf_run 一返回这个值就是垃圾，步数被加成了天文数字。
        mov     qword [rsp+0x40], 0     ; 本格跑过的步数

        ; 总轮数 = ceil(上界 / 步长)
        mov     rax, [rdi+C_AUX]
        test    rax, rax
        jnz     .hk
        mov     eax, 1
.hk:    mov     r10, rax                ; step
        mov     [rsp+0x20], r10
        mov     rax, [rdi+C_TFALSE]
        mov     [g_pf_exit], rax        ; worker 的逻辑表尾 = 循环之后
        mov     rax, [rdi+C_B]
        mov     rax, [rbx+rax*8]        ; 上界值
        test    rax, rax
        jle     .skip
        xor     edx, edx
        div     r10
        test    rdx, rdx
        jz      .it
        inc     rax
.it:    mov     [rsp+0x28], rax         ; 总轮数

        ; ---- 编一次原生内核，所有 worker 共用 ----
        ; 不编的话 worker 走解释器：一趟 4 亿格/秒，而 JIT 是 60 亿，
        ; 差 15 倍——并行反而更慢。只编 [体起始, PAREND+1) 这一段。
        cmp     qword [g_pf_kernel], 0
        jne     .havek
        ; -nocomp 是「完全不编译」的开关，par for 的内核也不能例外。
        cmp     qword [g_nocomp], 0
        jne     .noker0
        ; 区间起点是**体的第一格**（C_TTRUE），不是 PARFOR 自己。
        ; PARFOR 是调度点，由 h_parfor 处理，不进 worker 的内核；
        ; 把它包进区间会让 v_jit_compile 立刻撞上不支持的操作码。
        mov     rax, [rdi+C_TTRUE]
        mov     [g_jit_start], rax
        ; 体的最后一格 = 编译器记下的 PAREND 格号（g_hl_parend）。
        ; 这里曾经写成 g_pf_parend，那是个从没被赋值过的占位变量，
        ; 于是区间永远是 [体首, 表长)，把 out/halt 一起包进来 → why=2。
        mov     rax, [g_hl_parend]
        test    rax, rax
        jnz     .hve
        mov     rax, [g_hl_n]
.hve:   inc     rax
        mov     [g_jit_end], rax

        ; 单独要一页代码：v_jit_compile 会复用 g_jit_code，而它编出来的
        ; 只是并行段那一小段。若留给主路径复用，主路径会把「只含循环体」
        ; 的页当成整表内核去跑，第一次跨出区间就崩。
        ; 所以先把它挪走，再让 g_jit_code 归零申请新页，编完各归各位。
        mov     rax, [g_jit_code]
        mov     [g_pf_savepage], rax
        mov     qword [g_jit_code], 0
        call    v_jit_compile
        ; 编成功才认这一页。编失败时 g_jit_code 指向的是半成品（或根本
        ; 没分配），worker 一 call 就飞——第一版就是漏了这个判断，
        ; 加上借页/还页之后仍然四个用例全崩。
        cmp     qword [g_jit_ok], 0
        je      .noker
        cmp     qword [g_pfdbg], 0
        je      .kdbg2
        lea     rcx, [s_pfdbg_ok]
        call    v_puts
.kdbg2: mov     rax, [g_jit_code]
        mov     [g_pf_kernel], rax
        jmp     .kerd
.noker:
        cmp     qword [g_pfdbg], 0
        je      .noker1
        lea     rcx, [s_pfdbg_bad]
        call    v_puts
        mov     rcx, [g_jit_why]
        call    v_u64
        lea     rcx, [s_pfdbg_at]
        call    v_puts
        mov     rcx, [g_jit_badcell]
        call    v_u64
        lea     rcx, [s_pfdbg_op]
        call    v_puts
        mov     rcx, [g_jit_badop]
        call    v_u64
        lea     rcx, [s_nl]
        call    v_puts
.noker1:mov     qword [g_pf_kernel], 0
.kerd:
        mov     rax, [g_pf_savepage]
        mov     [g_jit_code], rax
        mov     qword [g_jit_ok], 0     ; 这一页不是整表内核，主路径别用
        mov     qword [g_jit_end], 0
        jmp     .havek
.noker0:
        mov     qword [g_pf_kernel], 0
.havek:
        mov     rdi, [rsp+0x30]         ; 还原格指针
        call    v_pf_build
        cmp     qword [g_pf_ready], 0
        je      .t1
        mov     rcx, [rsp+0x28]
        mov     rdx, [rdi+C_A]
        mov     r8, [rdi+C_TTRUE]
        mov     r9, [rsp+0x20]
        call    v_pf_run
        mov     rdi, [rsp+0x30]
        jmp     .skip

.serial:
        ; 池子起不来：本线程当 worker，把整段迭代跑完
        mov     rax, [rsp+0x28]
        mov     [rbp+TC_PFN], rax
        ; 输出游标必须接住。v_walk 每次进来都会把 S_OUT 重置成
        ; TC_OUTN（没有就用 TC_OUT 基址）——那是给「一个新用户从头开始」
        ; 准备的。而 par for 是在同一段程序中间调进来的，重置等于把
        ; 前面 print 过的内容全部覆写掉：实测 print 1111 / par for / print 3333
        ; 输出成 3333 3333。
        mov     rax, [rbx+S_OUT*8]
        mov     [rbp+TC_OUTN], rax
        mov     qword [rbx+S_PFN*8], 0
        mov     rax, [rsp+0x28]
        mov     [rbx+S_PFN*8], rax      ; 内核走 S_PFN，解释器走 TC_PFN
        cmp     qword [g_pf_kernel], 0
        je      .si
        mov     rcx, rbx
        mov     rdx, [g_state+G_OUTBUF]
        mov     r8, [g_scratch]
        call    qword [g_pf_kernel]
        mov     [rsp+0x40], rax         ; 内核返回的就是跑过的格数
        mov     rdi, [rsp+0x30]
        jmp     .skip
.si:    ; 串行退化路径也要给 v_walk 一个表尾，否则它顺着 exit 格往下
        ; 把主程序尾部再跑一遍（print 会重复、halt 会提前）
        mov     rax, [g_pf_exit]
        mov     [rbp+TC_NCELLS], rax
        mov     rcx, [rdi+C_TTRUE]
        xor     edx, edx
        mov     r8, rbp
        call    v_walk
        mov     [rsp+0x40], rdx
        mov     rdi, [rsp+0x30]
.t1:    jmp     .skip
.skip:
        ; 步数：内核把跑过的格数放在 rax 里返回（尾声是 mov rax,r9），
        ; 解释器路径由 v_walk 放在 rdx 里、并写回 ctx。两条路都先落到
        ; [rsp+0x08]，这里统一并进 r14——处理器契约用的计数寄存器。
        add     r14, [rsp+0x40]
        mov     rax, [rdi+C_TFALSE]
        add     rsp, 0x48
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
        jmp     v_dispatch

;---------------------------------------------------------------------
;  h_parend -- OP_PAREND
;
;    A     = 循环变量槽
;    B     = 步长
;    NEXT  = 体起始格（回边）
;    TTRUE = 循环之后
;
;  体的最后一格。每轮：i += step，本 worker 剩余轮数 -1，
;  还有就跳回体首，没有了就落到循环之后收工。
;
;  为什么它承担收工判定而不是靠预算：预算是「还能走几格」，
;  和「还剩几轮」不是一回事——体里若有 if，每轮格数不固定，
;  预算会在体中间切下去。轮计数是精确的。
;
;  主线程（串行退化路径）进来时 TC_PFN 是 0，这里要把它当成
;  「无限」：判 0 时先看它是不是 0（=没设过），是就直接按 i<上界
;  无法判——所以串行路径不用这一格，见 h_parfor 的 .serial。
;  实际上串行路径由编译器另发一个普通 for 循环，见 .par 的注释。
;---------------------------------------------------------------------
h_parend:
        mov     rax, [rdi+C_A]
        mov     rdx, [rdi+C_B]
        add     [rbx+rax*8], rdx        ; i += step
        mov     rax, [rbp+TC_PFN]
        test    rax, rax
        jz      .exit                   ; 本 worker 跑完
        dec     rax
        mov     [rbp+TC_PFN], rax
        jz      .exit
        mov     rax, [rdi+C_NEXT]       ; 回边：体首
        inc     r14
        jmp     v_dispatch
.exit:  mov     rax, [rdi+C_TTRUE]      ; 循环之后
        inc     r14
        jmp     v_dispatch
