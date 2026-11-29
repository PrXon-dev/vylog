;=====================================================================
;  编译器模式：全量编译（AOT，-aot=名字.exe）
;
;  ------------------------------------------------------------------
;  两种模式，同一个前端：
;
;    -fast   运行期快速编译（默认）。静态部分一次 JIT 成原生码；程序
;            里若出现 emit / patch / jmpi（运行期造格子），那部分交给
;            内嵌解释器 v_walk 边走边跑，热到 JIT_HOT 步再 tier-up 编
;            那一段。本文件不参与。
;
;    -aot=   全量编译。把静态格子表一次编成独立 PE64 可执行文件。
;            目标机器上不需要 .vy 源码，也不需要本运行时。
;
;  两者不冲突。aot 产物里同样内嵌了解释器，所以 emit/patch/jmpi 在
;  产物里照样能用，只是那部分走解释路径。全量编译不是「遇到新代码就
;  再编一次」——那是运行期 tier-up 干的事；全量编译只是把静态那部分
;  提前编译到磁盘上。
;
;  ------------------------------------------------------------------
;  为什么可以直接固化 JIT 出来的机器码：
;
;  它完全位置无关。跳转全部是 disp32 相对位移，回填在 v_jit_compile
;  的 .fx 段完成（g_jit_off 记每格代码偏移，g_jit_fixoff 记待回填位置），
;  从不引用平台内存的绝对地址。程序内存一律通过 [r14+rcx*8] 访问，
;  r14 在序言里从 r8 取。所以这段字节搬进任何可执行页、按同样的寄存器
;  约定调用，就能跑。
;
;  ------------------------------------------------------------------
;  产物形状：自包含。以本运行时镜像为底，追加一个可执行节，节内依次：
;
;      +0    附加块头，48 字节（magic 'VAOT' + 各段偏移/长度）
;      +48   JIT 原生码
;      ..    静态格子表
;      ..    输出缓冲
;
;  scratch 不进文件：它是每核私有的运行期工作区，启动时清零即可。
;
;  不重新链接：本运行时本身就是 PE64 镜像，整块复制、加一节、改节表
;  就够了，比重新生成导入表和重定位表可靠得多。
;
;  产物启动时走同一个入口，只在入口处加一句：若自己的镜像里有 'vaot'
;  节，就跳过读源码和编译，直接把节里的格子表和 JIT 码装起来跑。
;=====================================================================

AOT_MAGIC   = 'VAOT'
AOT_HDR     = 48                ; 附加块头长度
AOT_O_JIT   = 48
AOT_O_CELLS = 40                ; 头内的偏移槽

; 附加块头布局
AOT_H_MAGIC = 0                 ; dword 'VAOT'
AOT_H_VER   = 4                 ; dword 版本
AOT_H_RVA   = 8                 ; qword 本块 RVA
AOT_H_N     = 16                ; qword 静态格数
AOT_H_JLEN  = 24                ; qword JIT 码长度
AOT_H_JOFF  = 32                ; qword JIT 码块内偏移
AOT_H_COFF  = 40                ; qword 格子表块内偏移
AOT_H_ENTRY = 48                ; qword 入口格号
AOT_H_SIZE  = 56

;---------------------------------------------------------------------
;  -aot=NAME  解析（预扫阶段，早于 v_cmdline）
;---------------------------------------------------------------------
v_aot_parse:
        push    rsi
        push    rdi
        push    rbx
        sub     rsp, 0x28
        call    [k_GetCommandLineA]
        mov     rsi, rax
.find:  movzx   eax, byte [rsi]
        test    al, al
        jz      .out
        cmp     al, '-'
        jne     .next
        ; "-aot=" 不区分大小写，逐字节比较
        mov     eax, dword [rsi]
        or      eax, 20202020h
        cmp     eax, '-aot'
        jne     .next
        cmp     byte [rsi+4], '='
        jne     .next
        mov     qword [g_aot_on], 1
        lea     rdi, [g_aot_path]
        lea     rsi, [rsi+5]
.cp:    movzx   eax, byte [rsi]
        test    al, al
        jz      .cpd
        cmp     al, ' '
        je      .cpd
        mov     [rdi], al
        inc     rdi
        inc     rsi
        jmp     .cp
.cpd:   mov     byte [rdi], 0
        jmp     .out
.next:  inc     rsi
        jmp     .find
.out:   add     rsp, 0x28
        pop     rbx
        pop     rdi
        pop     rsi
        ret

;---------------------------------------------------------------------
;  -fast 显式选择快速编译模式（默认就是它，只为把意图写明）
;  -aot=  排除它：两者同时给时以后者为准
;---------------------------------------------------------------------
v_fast_parse:
        push    rsi
        sub     rsp, 0x20
        call    [k_GetCommandLineA]
        mov     rsi, rax
.find:  movzx   eax, byte [rsi]
        test    al, al
        jz      .out
        cmp     al, '-'
        jne     .next
        mov     eax, dword [rsi]
        or      eax, 20202020h
        cmp     eax, '-fas'
        jne     .next
        cmp     byte [rsi+4], 't'
        jne     .next
        ; 后面必须是空白或结尾
        movzx   eax, byte [rsi+5]
        cmp     al, 0
        je      .set
        cmp     al, ' '
        jne     .next
.set:   mov     qword [g_fast_on], 1
        jmp     .out
.next:  inc     rsi
        jmp     .find
.out:   add     rsp, 0x20
        pop     rsi
        ret

;---------------------------------------------------------------------
;  本进程可执行文件完整路径 -> g_self_path，rax = 长度
;---------------------------------------------------------------------
v_self_path:
        sub     rsp, 0x28
        xor     ecx, ecx
        lea     rdx, [g_self_path]
        mov     r8d, 512
        call    [k_GetModuleFileNameA]
        add     rsp, 0x28
        ret

;---------------------------------------------------------------------
;  只读文件头  in: rcx = 路径, rdx = 要读的字节数
;  out: rax = 缓冲（至少读满 4 KB 或整个文件）, 0 = 失败
;  长度记在 [g_hdr_len]
;---------------------------------------------------------------------
v_file_hdr:
        push    rbx
        push    rsi
        push    r12
        push    r13
        sub     rsp, 0x38
        mov     rbx, rcx
        mov     r12, rdx
        mov     edx, GENERIC_READ_
        xor     r8d, r8d
        xor     r9d, r9d
        mov     qword [rsp+0x20], OPEN_EXISTING_
        mov     qword [rsp+0x28], FILE_ATTR_NORMAL
        mov     rcx, rbx
        call    [k_CreateFileA]
        cmp     rax, -1
        je      .fail
        mov     r13, rax
        mov     rcx, r13
        xor     edx, edx
        call    [k_GetFileSize]
        cmp     rax, r12
        jae     .szok
        mov     r12, rax                ; 文件比窗口还小：整个读
.szok:
        lea     rcx, [r12+16]
        call    v_alloc_rw
        test    rax, rax
        jz      .close_fail
        mov     rbx, rax
        mov     rcx, r13
        mov     rdx, rbx
        mov     r8d, r12d
        lea     r9, [rsp+0x30]
        mov     qword [rsp+0x20], 0
        call    [k_ReadFile]
        test    rax, rax
        jz      .free_fail
        mov     rcx, [rsp+0x30]
        test    rcx, rcx
        jz      .free_fail
        mov     [g_hdr_len], rcx
        mov     rcx, r13
        call    [k_CloseHandle]
        mov     rax, rbx
        jmp     .out
.free_fail:
        mov     rcx, rbx
        xor     edx, edx
        call    [k_VirtualFree]
.close_fail:
        mov     rcx, r13
        call    [k_CloseHandle]
.fail:  xor     eax, eax
.out:   add     rsp, 0x38
        pop     r13
        pop     r12
        pop     rsi
        pop     rbx
        ret

;---------------------------------------------------------------------
;  读文件中一段  in: rcx = 路径, rdx = 偏移, r8 = 长度
;  out: rax = 缓冲（独立分配，长度向上取整到页）, 0 = 失败
;---------------------------------------------------------------------
v_file_at:
        push    rbx
        push    rsi
        push    r12
        push    r13
        push    r14
        sub     rsp, 0x40        ; 5 push + 0x40 = 16 对齐（Win64 调用约定）
        mov     rbx, rcx
        mov     r12, rdx
        mov     r13, r8
        mov     edx, GENERIC_READ_
        xor     r8d, r8d
        xor     r9d, r9d
        mov     qword [rsp+0x20], OPEN_EXISTING_
        mov     qword [rsp+0x28], FILE_ATTR_NORMAL
        mov     rcx, rbx
        call    [k_CreateFileA]
        cmp     rax, -1
        je      .fail
        mov     r14, rax
        mov     rcx, r14
        mov     rdx, r12
        xor     r8d, r8d
        mov     r9d, 0                  ; FILE_BEGIN
        call    [k_SetFilePointer]
        cmp     eax, -1
        je      .close_fail
        mov     rcx, r13
        add     rcx, 4095
        and     rcx, -4096
        call    v_alloc_rw
        test    rax, rax
        jz      .close_fail
        mov     rbx, rax
        mov     [g_aot_blkbuf], rax
        mov     rcx, r14
        mov     rdx, rbx
        mov     r8d, r13d
        lea     r9, [rsp+0x38]
        mov     qword [rsp+0x20], 0
        call    [k_ReadFile]
        test    rax, rax
        jz      .free_fail
        mov     rcx, [rsp+0x38]
        test    rcx, rcx
        jz      .free_fail
        mov     rcx, r14
        call    [k_CloseHandle]
        mov     rax, rbx
        jmp     .out
.free_fail:
        mov     rcx, rbx
        xor     edx, edx
        call    [k_VirtualFree]
        mov     qword [g_aot_blkbuf], 0
.close_fail:
        mov     rcx, r14
        call    [k_CloseHandle]
.fail:  xor     eax, eax
.out:   add     rsp, 0x40
        pop     r14
        pop     r13
        pop     r12
        pop     rsi
        pop     rbx
        ret

;---------------------------------------------------------------------
;  整文件读入  in: rcx = 路径  out: rax = 缓冲, rdx = 长度（0 = 失败）
;---------------------------------------------------------------------
v_file_slurp:
        push    rbx
        push    rsi
        push    r12
        push    r13
        sub     rsp, 0x38
        mov     rbx, rcx
        mov     edx, GENERIC_READ_
        xor     r8d, r8d
        xor     r9d, r9d
        mov     qword [rsp+0x20], OPEN_EXISTING_
        mov     qword [rsp+0x28], FILE_ATTR_NORMAL
        mov     rcx, rbx
        call    [k_CreateFileA]
        cmp     rax, -1
        jne     .got
        call    [k_GetLastError]
        lea     rcx, [s_aot_err]
        mov     rdx, rax
        call    v_kv
        jmp     .fail
.got:   mov     r12, rax
        mov     rcx, r12
        xor     edx, edx
        call    [k_GetFileSize]
        mov     r13, rax
        test    r13, r13
        jnz     .havegold
        lea     rcx, [s_aot_m1]
        call    v_puts
        jmp     .close_fail
.havegold:
        lea     rcx, [r13+16]
        call    v_alloc_rw
        test    rax, rax
        jnz     .havebuf
        lea     rcx, [s_aot_m2]
        call    v_puts
        jmp     .close_fail
.havebuf:
        mov     rbx, rax
        mov     rcx, r12
        mov     rdx, rbx
        mov     r8d, r13d
        lea     r9, [rsp+0x30]
        mov     qword [rsp+0x20], 0
        call    [k_ReadFile]
        test    rax, rax
        jnz     .rdfine
        lea     rcx, [s_aot_m3]
        call    v_puts
        call    [k_GetLastError]
        lea     rcx, [s_aot_err]
        mov     rdx, rax
        call    v_kv
        jmp     .free_fail
.rdfine:
        mov     rcx, [rsp+0x30]
        test    rcx, rcx
        jz      .free_fail
        mov     rcx, r12
        call    [k_CloseHandle]
        mov     rax, rbx
        mov     rdx, r13
        jmp     .out
.free_fail:
        mov     rcx, rbx
        xor     edx, edx
        call    [k_VirtualFree]
.close_fail:
        mov     rcx, r12
        call    [k_CloseHandle]
.fail:  xor     eax, eax
        xor     edx, edx
.out:   add     rsp, 0x38
        pop     r13
        pop     r12
        pop     rsi
        pop     rbx
        ret

;---------------------------------------------------------------------
;  整文件写出  in: rcx = 路径, rdx = 缓冲, r8 = 长度  out: rax = 1/0
;---------------------------------------------------------------------
v_file_spew:
        push    rbx
        push    rsi
        push    r12
        push    r13
        sub     rsp, 0x38
        mov     rbx, rdx
        mov     r13, r8
        mov     edx, 40000000h          ; GENERIC_WRITE
        xor     r8d, r8d
        xor     r9d, r9d
        mov     qword [rsp+0x20], 2     ; CREATE_ALWAYS
        mov     qword [rsp+0x28], FILE_ATTR_NORMAL
        call    [k_CreateFileA]
        cmp     rax, -1
        je      .bad
        mov     r12, rax
        mov     rcx, r12
        mov     rdx, rbx
        mov     r8d, r13d
        lea     r9, [rsp+0x30]
        mov     qword [rsp+0x20], 0
        call    [k_WriteFile]
        mov     rsi, rax
        mov     rcx, r12
        call    [k_CloseHandle]
        mov     rax, rsi
        jmp     .out
.bad:   xor     eax, eax
.out:   add     rsp, 0x38
        pop     r13
        pop     r12
        pop     rsi
        pop     rbx
        ret

;---------------------------------------------------------------------
;  给镜像追加一个可执行节。
;
;  只改节表，不碰重定位、不碰导入表：
;    * 节表追加一项 vaot，Characteristics = RWX
;    * 新节 VA = 最后一个节 VA+vsize，按 SectionAlignment 上对齐
;    * SizeOfImage 相应放大
;
;  in: rcx = 镜像基址, rdx = 原文件长度, r8 = 块长度, r9 = 块文件偏移
;  out: rax = 新节 RVA（0 = 失败）
;---------------------------------------------------------------------
v_pe_add_section:
        push    rbx
        push    rbp
        push    rsi
        push    rdi
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x28
        mov     rbx, rcx
        mov     r13, r8                 ; 块长度
        mov     r14, r9                 ; 块文件偏移

        mov     eax, dword [rbx+3Ch]
        add     rax, rbx
        mov     r15, rax                ; NT 头
        cmp     word [r15+4], 8664h
        jne     .bad

        movzx   ebp, word [r15+6]       ; 节数
        movzx   eax, word [r15+20]      ; 可选头长度
        lea     rsi, [r15+24]           ; 可选头
        lea     rdi, [rsi+rax]          ; 节表

        mov     r8d, dword [rsi+32]     ; SectionAlignment
        mov     r9d, dword [rsi+36]     ; FileAlignment

        ; 最后一个节的末地址
        xor     rcx, rcx
        xor     r10, r10
.lp:    cmp     rcx, rbp
        jae     .lpd
        mov     rax, rcx
        imul    rax, rax, 40
        add     rax, rdi
        mov     edx, dword [rax+12]
        mov     r11d, dword [rax+8]
        add     rdx, r11
        cmp     rdx, r10
        jbe     .lpn
        mov     r10, rdx
.lpn:   inc     rcx
        jmp     .lp
.lpd:
        ; 新节 VA
        mov     rax, r10
        mov     rcx, r8
        dec     rcx
        add     rax, rcx
        not     rcx
        and     rax, rcx
        mov     r11, rax

        ; 写节表项
        mov     rax, rbp
        imul    rax, rax, 40
        add     rax, rdi
        mov     dword [rax], 'vaot'
        mov     dword [rax+4], 0
        mov     dword [rax+8], r13d
        mov     dword [rax+12], r11d
        mov     dword [rax+16], r13d
        mov     dword [rax+20], r14d
        mov     dword [rax+24], 0
        mov     dword [rax+28], 0
        mov     word  [rax+32], 0
        mov     word  [rax+34], 0
        mov     dword [rax+36], 0E0000040h

        inc     ebp
        mov     word [r15+6], bp

        ; SizeOfImage
        mov     rax, r11
        add     rax, r13
        mov     rcx, r8
        dec     rcx
        add     rax, rcx
        not     rcx
        and     rax, rcx
        mov     dword [rsi+56], eax

        mov     rax, r11
        jmp     .out
.bad:   xor     eax, eax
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

;---------------------------------------------------------------------
;  全量编译  ->  rax = 1 成功 / 0 失败
;  前置：v_compile_hl 已跑完并通过四道防线
;---------------------------------------------------------------------
v_aot_emit:
        push    rbx
        push    rbp
        push    rsi
        push    rdi
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x68

        ; ---- 1. 静态表整段 JIT ----
        call    v_qpc
        mov     [g_aot_t0], rax
        mov     qword [g_jit_start], 0
        mov     rax, [g_hl_n]
        mov     [g_jit_end], rax
        mov     qword [g_jit_code], 0
        mov     qword [g_jit_ok], 0
        call    v_jit_compile
        cmp     qword [g_jit_ok], 0
        je      .nojit
        cmp     qword [g_jit_used], 0
        jne     .jitok
.nojit: lea     rcx, [s_aot_nojit]
        call    v_puts
        mov     rcx, [g_jit_why]
        call    v_u64
        lea     rcx, [s_nl]
        call    v_puts
        lea     rcx, [s_aot_hint]
        call    v_puts
        xor     eax, eax
        jmp     .ret
.jitok:
        call    v_qpc
        mov     [g_aot_t1], rax

        ; ---- 2. 读自身镜像 ----
        call    v_self_path
        lea     rcx, [g_self_path]
        call    v_file_slurp
        test    rax, rax
        jz      .eread
        mov     rbx, rax
        mov     r12, rdx

        ; ---- 3. 尺寸 ----
        mov     r13, [g_jit_used]
        mov     rax, [g_hl_n]
        shl     rax, 6
        mov     r14, rax
        ; 这里原本还预留 MAX_OUTS*8 = 2 MB 的输出区，但加载器从未用过它：
        ; 产物跑起来时输出游标取的是 g_state+G_OUTBUF，那是启动时就
        ; VirtualAlloc 好的独立缓冲。这 2 MB 纯粹是写盘时的死重量
        ; （sum 的产物总共才几十 KB，其中 2 MB 是它），去掉不影响语义。
        xor     r15, r15

        mov     rax, AOT_H_SIZE
        add     rax, r13
        add     rax, r14
        add     rax, r15
        mov     [g_aot_blk], rax

        mov     rcx, r12
        add     rcx, 511
        and     rcx, -512
        mov     [g_aot_pad], rcx
        add     rcx, [g_aot_blk]
        add     rcx, 511
        and     rcx, -512
        mov     [g_aot_total], rcx

        ; ---- 4. 新镜像 ----
        call    v_alloc_rw
        test    rax, rax
        jz      .ealloc
        mov     [g_aot_new], rax
        mov     rdi, rax
        mov     rsi, rbx
        mov     rcx, r12
        rep movsb

        ; ---- 5. 加节 ----
        mov     rcx, [g_aot_new]
        mov     rdx, r12
        mov     r8, [g_aot_blk]
        mov     r9, [g_aot_pad]
        call    v_pe_add_section
        test    rax, rax
        jz      .epe
        mov     [g_aot_rva], rax

        ; ---- 6. 铺块 ----
        mov     rbx, [g_aot_new]
        add     rbx, [g_aot_pad]

        mov     dword [rbx+AOT_H_MAGIC], AOT_MAGIC
        mov     dword [rbx+AOT_H_VER], 1
        mov     rax, [g_aot_rva]
        mov     [rbx+AOT_H_RVA], rax
        mov     rax, [g_hl_n]
        mov     [rbx+AOT_H_N], rax
        mov     rax, r13
        mov     [rbx+AOT_H_JLEN], rax
        mov     qword [rbx+AOT_H_JOFF], AOT_H_SIZE
        mov     rax, AOT_H_SIZE
        add     rax, r13
        mov     [rbx+AOT_H_COFF], rax
        mov     rax, [g_state+G_ENTRY]
        mov     [rbx+AOT_H_ENTRY], rax

        ; JIT 码
        lea     rdi, [rbx+AOT_H_SIZE]
        mov     rsi, [g_jit_code]
        mov     rcx, r13
        rep movsb

        ; 格子表
        mov     rdi, rbx
        add     rdi, [rbx+AOT_H_COFF]
        mov     rsi, [g_state+G_CELLS]
        mov     rcx, r14
        rep movsb

        ; ---- 7. 写盘 ----
        call    v_qpc
        mov     [g_aot_t2], rax
        lea     rcx, [g_aot_path]
        mov     rdx, [g_aot_new]
        mov     r8, [g_aot_total]
        call    v_file_spew
        test    rax, rax
        jz      .ewrite

        call    v_qpc
        mov     [g_aot_t3], rax

        lea     rcx, [s_aot_ok]
        call    v_puts
        lea     rcx, [g_aot_path]
        call    v_puts
        lea     rcx, [s_nl]
        call    v_puts
        lea     rcx, [s_aot_k1]
        mov     rdx, [g_hl_n]
        call    v_kv
        lea     rcx, [s_aot_k2]
        mov     rdx, [g_jit_used]
        call    v_kv
        lea     rcx, [s_aot_k3]
        mov     rdx, [g_aot_total]
        call    v_kv

        ; 编译分四段计时：JIT / 读镜像 / 加节铺块 / 写盘。
        ; 「AOT 编译要多久」就是这四段之和，单报一个总数看不出该优化谁。
        mov     rcx, [g_aot_t0]
        mov     rdx, [g_aot_t1]
        call    v_ns
        mov     rdx, rax
        lea     rcx, [s_aot_p1]
        call    v_kv
        mov     rcx, [g_aot_t1]
        mov     rdx, [g_aot_t2]
        call    v_ns
        mov     rdx, rax
        lea     rcx, [s_aot_p2]
        call    v_kv
        mov     rcx, [g_aot_t2]
        mov     rdx, [g_aot_t3]
        call    v_ns
        mov     rdx, rax
        lea     rcx, [s_aot_p3]
        call    v_kv
        mov     rcx, [g_aot_t0]
        mov     rdx, [g_aot_t3]
        call    v_ns
        mov     rdx, rax
        lea     rcx, [s_aot_p4]
        call    v_kv
        mov     eax, 1
        jmp     .ret

.eread: lea     rcx, [s_aot_eread]
        call    v_puts
        xor     eax, eax
        jmp     .ret
.ealloc:
        lea     rcx, [s_aot_ealloc]
        call    v_puts
        xor     eax, eax
        jmp     .ret
.epe:   lea     rcx, [s_aot_epe]
        call    v_puts
        xor     eax, eax
        jmp     .ret
.ewrite:
        lea     rcx, [s_aot_ewrite]
        call    v_puts
        xor     eax, eax
.ret:   add     rsp, 0x68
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
;  产物启动：本镜像是不是 AOT 产物？是就跑起来。
;
;  定位：读自己的文件，遍历节表找 'vaot' 节。不依赖外部文件。
;
;  out: rax = 1 已跑完（调用方直接退出）/ 0 不是产物，走正常编译路径
;---------------------------------------------------------------------
v_aot_boot:
        push    rbx
        push    rbp
        push    rsi
        push    rdi
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x48

        xor     ecx, ecx
        lea     rdx, [g_self_path]
        mov     r8d, 512
        call    [k_GetModuleFileNameA]
        test    rax, rax
        jz      .no
        ; 只读文件头：3.4 MB 的镜像整块读进来只为找节表，
        ; 每次启动就白付一次磁盘/页映射钱。先读 4 KB，定位到
        ; 'vaot' 节之后再按需读那一块。
        mov     rcx, g_self_path
        mov     rdx, 4096
        call    v_file_hdr
        test    rax, rax
        jz      .no
        mov     rbx, rax                ; 头部缓冲

        mov     eax, dword [rbx+3Ch]
        cmp     rax, 4096-24-256
        jae     .nofree
        add     rax, rbx
        mov     r15, rax
        cmp     word [r15+4], 8664h
        jne     .nofree
        movzx   ebp, word [r15+6]
        movzx   eax, word [r15+20]
        lea     rsi, [r15+24]
        lea     rdi, [rsi+rax]
        mov     rax, rdi
        sub     rax, rbx
        mov     rcx, rbp
        imul    rcx, rcx, 40
        add     rax, rcx
        cmp     rax, [g_hdr_len]        ; 节表整个落在头部缓冲里吗
        ja      .nofree

        xor     r12, r12
.find:  cmp     r12, rbp
        jae     .nofree
        mov     rax, r12
        imul    rax, rax, 40
        add     rax, rdi
        cmp     dword [rax], 'vaot'
        je      .hit
        inc     r12
        jmp     .find
.hit:
        mov     r13d, dword [rax+20]    ; PointerToRawData
        mov     r10d, dword [rax+16]    ; SizeOfRawData

        ; 把 'vaot' 那一块单独读出来（只有几十 KB，不是 3.4 MB）
        mov     rcx, g_self_path
        mov     rdx, r13
        mov     r8, r10
        call    v_file_at
        test    rax, rax
        jz      .nofree
        mov     r13, rax                ; r13 = 块基址（独立缓冲）

        cmp     dword [r13+AOT_H_MAGIC], AOT_MAGIC
        jne     .no

        ; ---- 格子表 -> 运行时格子区 ----
        mov     r14, [r13+AOT_H_N]      ; 格数
        mov     rdi, [g_state+G_CELLS]
        mov     rsi, r13
        add     rsi, [r13+AOT_H_COFF]
        mov     rcx, r14
        shl     rcx, 6
        rep movsb

        mov     [g_hl_n], r14
        mov     [g_state+G_NCELLS], r14
        mov     rax, [r13+AOT_H_ENTRY]
        mov     [g_state+G_ENTRY], rax

        ; ---- JIT 码 -> 可执行页 ----
        mov     r12, [r13+AOT_H_JLEN]   ; 字节数
        mov     rcx, r12
        add     rcx, 64
        call    v_alloc_rw
        test    rax, rax
        jz      .no
        mov     rbp, rax
        mov     rdi, rax
        mov     rsi, r13
        add     rsi, [r13+AOT_H_JOFF]
        mov     rcx, r12
        rep movsb

        mov     rcx, rbp
        mov     rdx, r12
        add     rdx, 64
        mov     r8d, 0x20               ; PAGE_EXECUTE_READ
        lea     r9, [rsp+0x30]
        call    [k_VirtualProtect]

        ; ---- 跑 ----
        ; 计时口径与解释器/JIT 对齐：只掐内核本身，不含读镜像、
        ; 拷格表、建可执行页这些一次性启动成本，否则启动费会把
        ; 「每格多少纳秒」整个淹掉。
        call    v_tsc
        mov     [rsp+0x38], rax
        call    v_qpc
        mov     [rsp+0x40], rax

        mov     rcx, [g_state+G_SLOTBASE]
        mov     rdx, [g_state+G_OUTBUF]
        mov     r8, [g_scratch]
        mov     rax, rbp
        call    rax
        mov     [rsp+0x28], rax
        ; 放开头部/块缓冲，免得驻留集平白多出几 MB
        mov     rcx, [g_aot_blkbuf]
        test    rcx, rcx
        jz      .nodrop
        xor     edx, edx
        call    [k_VirtualFree]
        mov     qword [g_aot_blkbuf], 0
.nodrop:

        call    v_tsc
        sub     rax, [rsp+0x38]
        mov     [g_aot_cyc], rax
        call    v_qpc
        mov     rdx, rax
        mov     rcx, [rsp+0x40]
        call    v_ns
        mov     [g_aot_ns], rax

        lea     rcx, [s_k_jitcyc]
        mov     rdx, [g_aot_cyc]
        call    v_kv
        lea     rcx, [s_k_jitns]
        mov     rdx, [g_aot_ns]
        call    v_kv

        ; 启动成本：从进程进来到内核开始，含读镜像/定位节/装表。
        ; 与解释器口径一致，直接可比。
        mov     rdx, [rsp+0x40]
        mov     rcx, [g_boot_q0]
        call    v_ns
        mov     rdx, rax
        lea     rcx, [s_k_bootns]
        call    v_kv

        ; 步数
        lea     rcx, [s_aot_k4]
        mov     rdx, [rsp+0x28]
        call    v_kv

        ; 输出
        mov     rsi, [g_state+G_OUTBUF]
        mov     rdi, [g_state+G_SLOTBASE]
        mov     rdi, [rdi+S_OUT*8]
        xor     r14, r14
.od:    cmp     rsi, rdi
        jae     .odd
        test    r14, r14
        jz      .od1
        lea     rcx, [s_hl_sp]
        call    v_puts
.od1:   mov     rcx, [rsi]
        call    v_u64
        add     rsi, 8
        inc     r14
        jmp     .od
.odd:   lea     rcx, [s_nl]
        call    v_puts
        mov     eax, 1
        jmp     .out
.nofree:
        ; 头读到了但不是产物：把头缓冲还掉，让调用方走正常编译路径
        test    rbx, rbx
        jz      .no
        mov     rcx, rbx
        xor     edx, edx
        call    [k_VirtualFree]
.no:    xor     eax, eax
.out:   add     rsp, 0x48
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rdi
        pop     rsi
        pop     rbp
        pop     rbx
        ret

;=====================================================================
;  数据
;=====================================================================
section '.data' data readable writeable

g_aot_on        dq 0
g_fast_on       dq 0
g_aot_path      rb 512
g_self_path     rb 512
g_aot_img       dq 0
g_aot_imgln     dq 0
g_aot_new       dq 0
g_aot_total     dq 0
g_aot_blk       dq 0
g_aot_pad       dq 0
g_aot_rva       dq 0
g_aot_rv        dq 0
g_aot_cyc       dq 0
g_aot_ns        dq 0
g_aot_blkbuf    dq 0
g_aot_t0        dq 0
g_aot_t1        dq 0
g_aot_t2        dq 0
g_aot_t3        dq 0
g_hdr_len       dq 0

s_aot_ok        db 13,10,'[AOT] full compile -> ',0
s_aot_k1        db '  static cells',0
s_aot_k2        db '  native bytes',0
s_aot_k3        db '  image bytes',0
s_aot_k4        db '  steps',0
s_aot_p1        db '  t: jit (ns)',0
s_aot_p2        db '  t: read image + add section (ns)',0
s_aot_p3        db '  t: write image (ns)',0
s_aot_p4        db '  t: total compile (ns)',0
s_aot_nojit     db '[AOT] rejected: static part cannot be fully specialised, reason=',0
s_aot_hint      db '  hint: this program creates cells at run time (emit/patch/jmpi);'
                db ' use -fast so the interpreter handles it, or keep -aot out of the build',13,10,0
s_aot_eread     db '[AOT] cannot read own image',13,10,0
s_aot_ealloc    db '[AOT] out of memory',13,10,0
s_aot_epe       db '[AOT] not a PE64 image',13,10,0
s_aot_ewrite    db '[AOT] cannot write output',13,10,0
s_aot_err       db '  lasterr',0
s_aot_m1        db '[AOT] zero size',13,10,0
s_aot_m2        db '[AOT] alloc failed',13,10,0
s_aot_m3        db '[AOT] read failed',13,10,0
