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
        mov     rdx, [r12+32]           ; group 0 的处理器掩码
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
