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
        add     rbx, 512
        shl     rbx, 3
        add     rbx, 4095
        and     rbx, -4096
        mov     [g_sh_memsz], rbx
        mov     rcx, r12
        imul    rcx, rbx
        call    v_alloc
        test    rax, rax
        jz      .bad
        mov     [g_sh_membuf], rax
        mov     qword [g_sh_kind], 13

        ; ---- 计时：N 个用户各跑一遍同一个内核 ----
        mov     qword [g_sh_kind], 2
        mov     r12, [g_sh_n]
        call    v_tsc
        mov     [g_sh_t0], rax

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
        add     rsp, 0x28
        pop     rbx
        pop     rsi
        ret
