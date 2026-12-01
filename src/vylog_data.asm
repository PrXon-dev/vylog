
;=====================================================================
;  数据
;=====================================================================

; 主循环处理器表：可写。换掉表项 = 改写语言语义。
section '.data' data readable writeable

; 分派点内联的两条。正常是 addi / lt；
; -prof 时置 -1，让这两条也回到 op_table 去计数。
; 为什么放内存而不是立即数：「内联谁」应该是可运行期改的决策，
; 而不是每次改都要重汇编。
g_inl_op1       dq OP_ADDI
g_inl_op2       dq OP_LT

op_table:
        dq      h_nop
        dq      h_ldi
        dq      h_mov
        dq      h_add
        dq      h_addi
        dq      h_sub
        dq      h_mul
        dq      h_jmp
        dq      h_jz
        dq      h_jnz
        dq      h_out
        dq      h_save
        dq      h_halt
        dq      h_inc
        dq      h_dec
        dq      h_ldin
        dq      h_cmp
        dq      h_lt
        dq      h_ldiw
        dq      h_stw
        dq      h_ldw
        dq      h_lda
        dq      h_sta
        dq      h_ldax
        dq      h_stax
        dq      h_div
        dq      h_madd
        dq      h_maddi
        dq      h_muli
        dq      h_mod
        dq      h_modi
        dq      h_emit
        dq      h_patch
        dq      h_jmpi
        dq      h_ldb
        dq      h_stb
        dq      h_ldbi
        dq      h_stbi
        dq      h_bt
        dq      h_bts
        dq      h_btr
        dq      h_bti
        dq      h_btsi
        dq      h_btri
        dq      h_sys
        dq      h_batch
; 46..48
        dq      h_fadd
        dq      h_fsub
        dq      h_fmul
; 49..53
        dq      h_fdiv
        dq      h_faddi
        dq      h_fmuli
        dq      h_fsubi
        dq      h_fdivi
; 54..55
        dq      h_ftoi
        dq      h_itof
; 56..57
        dq      h_fout
        dq      h_fouti
; 58..59
        dq      h_fneg
        dq      h_fsqrt
; 60..61
        dq      h_flt
        dq      h_flti
; 62..63 并行
        dq      h_parfor
        dq      h_parend
; 64..66 强度削减
        dq      h_shr
        dq      h_shri
        dq      h_andi

g_state         dq 128 dup(?)
g_fdig          rb 96            ; v_fmt_f64: 17 digits + exponent scratch
g_wsadata       dq 64 dup(?)
g_ctx           dq 0
g_lowmem        dq 0   ; -lowmem: 输入/输出/历史都按需提交
g_nocomp        dq 0   ; -nocomp: 只做快速编译（长路径留给解释器）
g_fullcomp      dq 0   ; -fullcomp: 全量编译（不设 JIT 上限）
g_shared        dq 0   ; -shared: 多用户共用一个进程（diff 复用格子表）
g_shared_users  dq 0   ; -shared=N 的用户数
g_shared_files  dq 0   ; 每个用户跑的 .vy
g_users         dq 0
g_shared_hits   dq 0
g_shared_miss   dq 0
g_shared_edits  dq 0
g_hist          dq 0   ; -> allocated buffer (MAX_HIST*16)
g_histn         dq 0
g_ADD_HITS      dq 0
g_all_steps     dq 0
g_procmask      dq 0
g_sysmask       dq 0
g_maingrid      dq 0
g_shardcells    dq 0
g_shardentry    dq 0
g_shard_out     dq 0
g_refsum        dq 0
g_ver_seen      dq 0
g_hot_start     dq 0
g_hot_end       dq 0
g_hot_cur       dq 0
g_hot_steps     dq 0
g_hot_resume    dq 0
g_hot_bad0      dq -1
g_hot_bad1      dq -1
g_hot_badst     dq 0
g_hot_off       dq 0
g_dumpcode      dq 0
g_segreport     dq 0      ; -seg: 打印段表
g_nocount       dq 0      ; -nocount：不发步数 lea（只用于 A/B，步数将失真）
g_nobounds      dq 0      ; -nobounds：JIT 省掉环形掩码（越界行为未定义，同 C）
g_hot_okn       dq 0
g_hot_badon     dq 0
g_hot_lstop     dq 0
g_hl_lastcell   dq 0
g_cell_edits    dq 0        ; 格子表被 emit/patch 改写的次数（原生代码据此失效）
g_jit_stamp     dq 0
g_snap_ok       dq 0
g_snhdr         dq 4 dup(?)
g_ckbuf         dq 26 dup(?)
g_chunk         dq 0
g_scratch       dq 0
g_base_cyc      dq 0
g_shard_wall    dq 0
g_maincells     dq 0
g_mainentry     dq 0
g_mainsrc       dq 0
g_mainilen      dq 0
g_threads       dq 64 dup(?)
g_qpcf          dq 0
g_boot_q0       dq 0
g_ck_cur        dq 0
g_ck_oupos      dq 0
g_ck_hist       dq 0
g_ck_slots      dq 32 dup(?)

; 助记符表：名字指针 | 操作码 | 形式<<32
mnem_table:
        dq m_nop,  OP_NOP  or (F_NONE  shl 32)
        dq m_ldi,  OP_LDI  or (F_RI    shl 32)
        dq m_mov,  OP_MOV  or (F_RR    shl 32)
        dq m_add,  OP_ADD  or (F_RR    shl 32)
        dq m_addi, OP_ADDI or (F_RI    shl 32)
        dq m_sub,  OP_SUB  or (F_RR    shl 32)
        dq m_mul,  OP_MUL  or (F_RR    shl 32)
        dq m_jmp,  OP_JMP  or (F_LABEL shl 32)
        dq m_jz,   OP_JZ   or (F_RR    shl 32)
        dq m_jnz,  OP_JNZ  or (F_RR    shl 32)
        dq m_out,  OP_OUT  or (F_R     shl 32)
        dq m_save, OP_SAVE or (F_NONE  shl 32)
        dq m_halt, OP_HALT or (F_NONE  shl 32)
        dq m_inc,  OP_INC  or (F_R     shl 32)
        dq m_dec,  OP_DEC  or (F_R     shl 32)
        dq m_ldin, OP_LDIN or (F_RR    shl 32)
        dq m_cmp,  OP_CMP  or (F_RR    shl 32)
        dq m_lt,   OP_LT   or (F_RR    shl 32)
        dq m_stw,  OP_STW  or (F_RR    shl 32)
        dq m_ldw,  OP_LDW  or (F_RR    shl 32)
        dq m_ldiw, OP_LDIW or (F_RI    shl 32)
        dq m_div,  OP_DIV  or (F_RR    shl 32)
        dq m_muli, OP_MULI or (F_RI    shl 32)
        dq m_mod,  OP_MOD  or (F_RR    shl 32)
        dq m_modi, OP_MODI or (F_RI    shl 32)
        dq 0

;---- 内置程序：Vylog 源码 ----
; 语义：r1 = 累加器, r2 = 循环变量, r3 = 上限, r4 = 0
;       r5 = 输入下标, r6 = 临时
prog_builtin:
        db '; Vylog demo: sum of squares over the input table',13,10
        db '; jump targets are cell numbers, fixed at compile time',13,10
        db '        ldi r1, 0',13,10
        db '        ldi r2, 0',13,10
        db '        ldi r3, 1048576',13,10
        db '        ldi r4, 0',13,10
        db '        ldi r5, 0',13,10
        db 'top:    ldin r6, r5',13,10
        db '        mul r6, r6',13,10
        db '        add r1, r6',13,10
        db '        save',13,10
        db '        inc r5',13,10
        db '        inc r2',13,10
        db '        jz r2, r3, @done, @top',13,10
        db '        jmp top',13,10
        db 'done:   out r1',13,10
        db '        halt',13,10
        db 0

shard_src:
        db '; shard kernel: sum of input rows inside this shard''s window',13,10
        db '        ldi r1, 0',13,10
        db '        ldi r2, 0',13,10
        db '        ldi r5, 0',13,10
        db 'top:    ldin r6, r5',13,10
        db '        mul r6, r6',13,10
        db '        add r1, r6',13,10
        db '        save',13,10
        db '        inc r5',13,10
        db '        inc r2',13,10
        db '        jz r2, r3, @done, @top',13,10
        db '        jmp top',13,10
        db 'done:   out r1',13,10
        db '        halt',13,10
        db 0

;---- 字符串 ----
s_banner db '=== Vylog 64  /  grid-walk language runtime  (FASM, Win64) ===',13,10
         db 'program = a grid of 64-byte cells; positions are cell numbers,',13,10
         db 'never addresses; the main loop is the writable table op_table.',13,10,13,10,0
s_oom       db 'FATAL: out of memory',0
s_nofile    db 'FATAL: cannot open source file',0
s_cerr      db 'compile error:',13,10,0
s_srcfile   db '  source file: ',0
s_h_hlsrc   db '  source file: ',0

s_e_big     db '  too many cells',0
s_e_mnem    db '  unknown mnemonic',0
s_e_label   db '  undefined label',0
s_e_shard   db '  shard kernel failed to compile',0
s_patched   db '  [op_table] OP_ADD handler replaced at run time',0

s_h_compile db 13,10,'[1] compile  (text -> grid)',13,10,0
s_k_cells   db '  cells',0
s_k_labels  db '  labels resolved',0
s_k_tsize   db '  grid bytes',0
s_k_entry   db '  entry cell',0
s_k_dump    db '  cell dump (cell: op, a, b, next)',13,10,0
s_dump1     db '  ',0

s_h_single  db 13,10,'[2] single-core walk',13,10,0
s_k_steps   db '  steps',0
s_k_halt    db '  halted at cell',0
s_k_cyc     db '  TSC cycles',0
s_k_ns      db '  elapsed (ns)',0
s_k_cmpns   db '  compile+warmup (ns)',0
s_k_bootns  db '  boot to kernel (ns)',0
s_k_cycstep db '  cycles per step (x1000)',0
s_k_out     db '  output xor',0
s_k_outn    db '  outputs',0
s_k_sum     db '  output sum',0
s_k_hists   db '  version saves',0

s_h_snap    db 13,10,'[3] version snapshot to .jxsnap (append-only history)',13,10,0
s_k_snent   db '  history entries',0
s_k_snbytes db '  bytes written',0
s_k_snsize  db '  file size',0
s_h_ckpt    db 13,10,'[4] checkpoint in memory (cell number + slots)',13,10,0
s_k_ckcell  db '  breakpoint cell',0
s_k_cksteps db '  steps before break',0
s_k_cktotal db '  total steps after resume',0

s_h_ckfile  db 13,10,'[5] checkpoint to .jxstate (Rsi + Version on disk)',13,10,0
s_k_ckbytes db '  bytes written',0
s_h_shards  db 13,10,'[6] sharded walks (private grid copy per core)',13,10,0
s_k_shards  db '  shards',0
s_k_cores   db '  cores available',0
s_k_core    db '  slowest core walk cycles',0
s_k_shcells db '  shard kernel cells',0
s_k_shlen   db '  rows per shard',0
s_k_shmask  db '  shard index mask',0
s_k_shsum   db '  sum of shard outputs',0
s_k_refsum  db '  whole table, one core',0
s_k_onecore db '  baseline: one core, whole table, cycles',0
s_k_speedup db '  speedup over that baseline (x100)',0

s_h_jump    db 13,10,'[7] program jump by cell number (never by address)',13,10,0
s_k_jumpcell db '  jmp cell (read from grid)',0
s_k_jumptgt  db '  target cell (from C_NEXT)',0
s_k_haltcell db '  halt cell',0
s_k_jumpA    db '  steps when entering at halt cell',0
s_k_jumpB    db '  steps via jmp target',0

s_h_report  db 13,10,'[8] checks',13,10,0
s_t_compiled db '  compile: ok',0
s_t_grid    db '  grid non-empty',0
s_t_patch   db '  op_table writable',0
s_t_mult    db '  version counter present',0
s_t_gc      db '  save count == version-1',0
s_t_ck      db '  resume == one-shot (memory)',0
s_t_ckfile  db '  resume == one-shot (.jxstate)',0
s_t_snap    db '  .jxsnap == memory history',0
s_t_shard   db '  shards ran',0
s_t_jump    db '  jump target reachable',0

m_nop   db 'nop',0
m_ldi   db 'ldi',0
m_mov   db 'mov',0
m_add   db 'add',0
m_addi  db 'addi',0
m_sub   db 'sub',0
m_mul   db 'mul',0
m_jmp   db 'jmp',0
m_jz    db 'jz',0
m_jnz   db 'jnz',0
m_out   db 'out',0
m_save  db 'save',0
m_halt  db 'halt',0
m_inc   db 'inc',0
m_dec   db 'dec',0
m_ldin  db 'ldin',0
m_cmp   db 'cmp',0
m_lt    db 'lt',0
m_stw   db 'stw',0
m_ldw   db 'ldw',0
m_ldiw  db 'ldiw',0
m_div   db 'div',0
m_muli  db 'muli',0
m_mod   db 'mod',0
m_modi  db 'modi',0

s_colon db ': ',0
s_m1 db '  m1',13,10,0
s_m2 db '  m2',13,10,0
s_m3 db '  m3',13,10,0
s_m4 db '  m4',13,10,0
s_arr   db ', ',0
s_arr2  db ' | ',0
s_dot   db '.',0
s_pct   db '%',0
s_na    db 'n/a',0
s_yes   db 'PASS',0
s_no    db 'MISS',0
s_0x    db '0x',0
s_nl    db 13,10,0
s_snpath db '.jxsnap',0
s_ckpath db '.jxstate',0
s_fatal db 'FATAL: ',0

;=====================================================================
;  导入表（只用 kernel32）
;=====================================================================
section '.idata' import data readable writeable

  dd 0,0,0,RVA kern_name,RVA kern_table
  dd 0,0,0,RVA ws2_name,RVA ws2_table
  dd 0,0,0,0,0

kern_table:
  k_ExitProcess               dq RVA _ExitProcess
  k_GetStdHandle              dq RVA _GetStdHandle
  k_WriteFile                 dq RVA _WriteFile
  k_ReadFile                  dq RVA _ReadFile
  k_CreateFileA               dq RVA _CreateFileA
  k_DeleteFileA               dq RVA _DeleteFileA
  k_MoveFileA                 dq RVA _MoveFileA
  k_GetFileSize               dq RVA _GetFileSize
  k_CloseHandle               dq RVA _CloseHandle
  k_VirtualAlloc              dq RVA _VirtualAlloc
  k_VirtualFree               dq RVA _VirtualFree
  k_QueryPerformanceCounter   dq RVA _QueryPerformanceCounter
  k_QueryPerformanceFrequency dq RVA _QueryPerformanceFrequency
  k_GetCommandLineA           dq RVA _GetCommandLineA
  k_SetConsoleOutputCP        dq RVA _SetConsoleOutputCP
  k_CreateThread              dq RVA _CreateThread
  k_WaitForSingleObject       dq RVA _WaitForSingleObject
  k_SetThreadAffinityMask     dq RVA _SetThreadAffinityMask
  k_GetCurrentProcess         dq RVA _GetCurrentProcess
  k_GetProcessAffinityMask    dq RVA _GetProcessAffinityMask
  k_GetCurrentThread          dq RVA _GetCurrentThread
  k_VirtualProtect            dq RVA _VirtualProtect
  k_SetFilePointer            dq RVA _SetFilePointer
  k_K32GetProcessMemoryInfo   dq RVA _K32GetProcessMemoryInfo
  k_GetModuleFileNameA        dq RVA _GetModuleFileNameA
  k_GetLastError              dq RVA _GetLastError
  k_LoadLibraryA              dq RVA _LoadLibraryA
  k_GetProcAddress            dq RVA _GetProcAddress
  k_GetLogicalProcessorInformationEx dq RVA _GetLogicalProcessorInformationEx
  k_CreateEventW              dq RVA _CreateEventW
  k_SetEvent                  dq RVA _SetEvent
  dq 0

ws2_table:
  k_WSAStartup                dq RVA _WSAStartup
  k_WSACleanup                dq RVA _WSACleanup
  k_socket                    dq RVA _socket
  k_bind                      dq RVA _bind
  k_listen                    dq RVA _listen
  k_accept                    dq RVA _accept
  k_recv                      dq RVA _recv
  k_send                      dq RVA _send
  k_closesocket               dq RVA _closesocket
  dq 0

ws2_name db 'WS2_32.DLL',0

kern_name db 'KERNEL32.DLL',0

align 8
_ExitProcess dw 0
  db 'ExitProcess',0
align 8
_GetStdHandle dw 0
  db 'GetStdHandle',0
align 8
_WriteFile dw 0
  db 'WriteFile',0
align 8
_ReadFile dw 0
  db 'ReadFile',0
align 8
_CreateFileA dw 0
  db 'CreateFileA',0
align 8
_DeleteFileA dw 0
  db 'DeleteFileA',0
align 8
_MoveFileA dw 0
  db 'MoveFileA',0
align 8
_GetFileSize dw 0
  db 'GetFileSize',0
align 8
_CloseHandle dw 0
  db 'CloseHandle',0
align 8
_VirtualAlloc dw 0
  db 'VirtualAlloc',0
align 8
_VirtualFree dw 0
  db 'VirtualFree',0
align 8
_QueryPerformanceCounter dw 0
  db 'QueryPerformanceCounter',0
align 8
_QueryPerformanceFrequency dw 0
  db 'QueryPerformanceFrequency',0
align 8
_GetCommandLineA dw 0
  db 'GetCommandLineA',0
align 8
_SetConsoleOutputCP dw 0
  db 'SetConsoleOutputCP',0
align 8
_CreateThread dw 0
  db 'CreateThread',0
align 8
_WaitForSingleObject dw 0
  db 'WaitForSingleObject',0
align 8
_SetThreadAffinityMask dw 0
  db 'SetThreadAffinityMask',0
align 8
_GetCurrentProcess dw 0
  db 'GetCurrentProcess',0
align 8
_GetProcessAffinityMask dw 0
  db 'GetProcessAffinityMask',0
align 8
_GetCurrentThread dw 0
  db 'GetCurrentThread',0
align 8
_VirtualProtect dw 0
  db 'VirtualProtect',0
align 8
_SetFilePointer dw 0
  db 'SetFilePointer',0
align 8
_GetLogicalProcessorInformationEx dw 0
  db 'GetLogicalProcessorInformationEx',0
align 8
_CreateEventW dw 0
  db 'CreateEventW',0
align 8
_SetEvent dw 0
  db 'SetEvent',0
align 8
_K32GetProcessMemoryInfo dw 0
  db 'K32GetProcessMemoryInfo',0
align 8
_GetModuleFileNameA dw 0
  db 'GetModuleFileNameA',0
align 8
_GetLastError dw 0
  db 'GetLastError',0
align 8
_LoadLibraryA dw 0
  db 'LoadLibraryA',0
align 8
_GetProcAddress dw 0
  db 'GetProcAddress',0
align 8
_WSAStartup dw 0
  db 'WSAStartup',0
align 8
_WSACleanup dw 0
  db 'WSACleanup',0
align 8
_socket dw 0
  db 'socket',0
align 8
_bind dw 0
  db 'bind',0
align 8
_listen dw 0
  db 'listen',0
align 8
_accept dw 0
  db 'accept',0
align 8
_recv dw 0
  db 'recv',0
align 8
_send dw 0
  db 'send',0
align 8
_closesocket dw 0
  db 'closesocket',0

