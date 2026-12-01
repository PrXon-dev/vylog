
;=====================================================================
;  高层前端的数据
;
;  全部在这里，和运行时数据分开。
;  符号表/回填表/标签表都是定长数组：编译期线性扫描，运行时不留痕迹。
;=====================================================================

section '.data' data readable writeable

g_hl_src        dq 0
g_hl_n          dq 0            ; 已发出的格数
g_hl_seg        dq 0            ; 当前段号（0 = 未分段）
g_hl_nseg       dq 0            ; 已定义的段数
g_hl_segcur     dq 0            ; 段内游标：本段已发出的格数
g_hl_segline    dq 0            ; 段头所在行
g_hl_segname    dq 0            ; 段名（指针+长度）
g_hl_segnlen    dq 0
HL_MAXSEG       = 32
HL_MAXDEP       = 8
SEG_NAME        = 0             ; dq: 名字指针
SEG_NLEN        = 8             ; dq: 名字长度
SEG_START       = 16            ; dq: 起始格号
SEG_END         = 24            ; dq: 结束格号（不含）
SEG_LINE        = 32            ; dq: 头所在行
SEG_NDEP        = 40            ; dq: requires 的条数
SEG_DEPS        = 48            ; dq[HL_MAXDEP]: 依赖的段号（-1 = 未解析）
SEG_XJMP        = 112           ; dq: 跳出本段的跳转数（诊断用）
SEG_SZ          = 128
g_hl_segtab     rb HL_MAXSEG*SEG_SZ
g_hl_segstack   rq 16             ; 段嵌套栈（存段号）
g_hl_segtmpl    rq HL_MAXDEP      ; requires 每条依赖的名字长度
g_hl_nsyms      dq 0
g_hl_nfix       dq 0
g_hl_nlabel     dq 0
g_hl_word       dq 0            ; scratch 分配游标（字）
g_hl_base       dq 0            ; 当前数组的起始字
g_hl_tmp        dq 0            ; 临时寄存器池深度
g_hl_depth      dq 0            ; 块嵌套深度
g_hl_line       dq 1
g_hl_errline    dq 1
g_hl_errpos     dq 0
g_hl_err        dq 0
g_hl_ok         dq 0
g_hl_lbt        dq 0
g_hl_lbf        dq 0
g_hl_lbrk       dq 0
g_hl_lcnt       dq 0
g_hl_copch      dq 0            ; 复合赋值的运算符字符 (+ - * / %)
g_hl_sop        dq 0            ; 小元素数组：寄存器下标版的 opcode（ldb / bt）
g_hl_sop2       dq 0            ; 小元素数组：常量下标版的 opcode（ldbi / bti）
g_hl_sto        dq 0            ; 写路径的 opcode。必须是独立变量：求右值会走读路径，
                                ; 读路径会重写 g_hl_sop，两者共用一个槽就会把
                                ; `h[p] = h[p] + 1` 编成再读一次而不是写。
g_hl_sto2       dq 0            ; 写路径的常量下标版 opcode
g_hl_stx        dq 0
g_hl_sq         dq 0            ; sys() third argument slot            ; 写路径的下标槽号。同理：r15 会被读路径改成 load 的
g_hl_nlit       dq 0            ; 1 = r13 in hl_batch_n is a literal
g_hl_bkf        dq 0            ; 1 = batch kernel K argument is f64
g_hl_vword      dq 0            ; scratch word holding a computed length
g_hl_desc       dq 0
g_hl_desc_a     dq 0
g_hl_desc_b     dq 0
g_hl_desc_c     dq 0
g_hl_pf_k       dq 1            ; par for 的步长
g_hl_parend     dq 0            ; par for 的 PAREND 格号（JIT 区间上界）
                                ; opcode，不能跨 hl_expr 当寄存器用。
g_hl_clbt      dq 0            ; 当前这一格比较的真落点
g_hl_clbf      dq 0            ; 当前这一格比较的假落点
g_hl_cop        dq 0            ; 条件格的 opcode
g_hl_cea        dq 0            ; 条件格的 A
g_hl_ceb        dq 0            ; 条件格的 B
g_hl_flip       dq 0            ; 1 = 交换真/假落点（<= >=）
g_hl_chain      dq 0            ; 1 = 后面还有 && / || 
g_hl_dbg3       dq 0
g_hl_dbg4       dq 0
g_hl_ltop       dq 0
g_hl_lsp        dq 0
g_hl_tname      dq 0
g_hl_tlen       dq 0
; var 声明的名字：解析初值时 hl_atom 会重写 g_hl_tname（它扫到 `a` 就把它
; 当成"当前标识符"），所以声明名必须单独存一份，否则 `var d = a` 会把 d
; 定义成 a 的别名——之后 d 根本查不到。
g_hl_vname      dq 0
g_hl_vlen       dq 0
g_hl_cl         dq 0
g_hl_lreg       dq 0
g_hl_rreg       dq 0
g_hl_q0         dq 0
g_hl_qc         dq 0
g_hl_ns         dq 0
g_hl_nreg       dq 0
; ---- 浮点类型追踪 ----
; 格子模型没有静态类型，但浮点运算和整数运算的操作码不同，所以
; 编译器必须知道「这个槽现在装的是不是 f64」。做法：
;   g_hl_ftype[16]  每槽 1 字节：1 = f64，0 = 整数/未知
;   g_hl_fexpr      当前正在编译的表达式的类型（1 = 浮点）
; 类型只在「明确知道」时置位：赋一个浮点字面量、做一次 itof、
; 或从一个已知浮点槽读。其余情况一律当整数——保守但不会错。
g_hl_ftype      db 16 dup(0)
g_hl_fexpr      dq 0
g_hl_fimm       dq 0            ; hl_fnum 解析出的 f64 位模式
g_hl_fnlit      dq 0            ; 1 = 上面这个值是一个字面量（可直接进 imm）
g_hl_ncellref   dq 0
g_hl_cellref    dq 256 dup(?)
g_hl_pendcell   dq -1
g_hl_stop       dq 0
g_hl_nnl        dq 0
g_hl_nl         dq 256*3 dup(?)

; ---- 扁平优化遍 ----
g_opt_dead      dq MAX_CELLS/64 dup(?)   ; 死格位图
g_opt_ndead     dq 0
g_opt_oldn      dq 0                     ; 压实前的格数
g_opt_mapbuf    dq MAX_CELLS dup(?)      ; old -> new 映射
g_opt_strcnt    dq 0                     ; 强度削减生效次数
g_opt_str_on    dq 0                     ; -str：启用强度削减（默认关）

; ---- 语义验证遍 ----
VF_OP           = 1
VF_SLOT         = 2
VF_ADDR         = 3
VF_TGT          = 4
VF_TAIL         = 5
g_vf_badcell    dq -1
g_vf_kind       dq 0
g_vf_okflag     dq 0
s_vf_head       db '  verify failed at cell ',0
s_vf_kind       db '  kind=',0
s_vf_op         db '  op=',0
s_vf_a          db '  A=',0
s_vf_b          db '  B=',0

g_hl_syms       dq HL_MAXSYM*6 dup(?)
g_hl_fix        dq HL_MAXFIX*3 dup(?)
g_hl_ltgt       dq HL_MAXLABEL dup(?)
; 每个块一条记录，长度必须是 LS_SZ/8 = 9 个 qword。
; 早先写的是 *5（对应 LS_SZ=40 的旧结构），LS_SZ 扩到 72 之后没跟着改，
; 结果 LS_NSYM / LS_NREG 落到下一条记录的 LS_TOP/LS_BT 上——
; 表现为「块作用域根本不回滚」。
g_hl_ls         dq HL_MAXDEPTH*9 dup(?)

; 操作码名（转储用）
s_k_stop  db '  stop reason',0
s_hotokn db '  native hot runs',0
s_pfwhy db '  [pf] jit why: ',0
s_pfk  db '  [pf] kernel: ',0
s_pf_n  db '  [pf] workers',0
s_pf_ch db '  [pf] chunks',0
s_pf_st db '  [pf] iters per chunk',0
s_pf_w  db '  [pf] wall (us)',0
s_pf_run db '  [pf] runs',0

op_names:
        dq o_nop, o_ldi, o_mov, o_add, o_addi
        dq o_sub, o_mul, o_jmp, o_jz, o_jnz
        dq o_out, o_save, o_halt, o_inc, o_dec
        dq o_ldin, o_cmp, o_lt, o_ldiw, o_stw
        dq o_ldw, o_lda, o_sta, o_ldax
        dq o_stax, o_div, o_madd, o_maddi
        dq o_muli, o_mod, o_modi
        dq o_emit, o_patch, o_jmpi
        dq o_ldb, o_stb, o_ldbi, o_stbi
        dq o_bt, o_bts, o_btr, o_bti, o_btsi, o_btri
        dq o_sys, o_batch
        dq o_fadd, o_fsub, o_fmul, o_fdiv, o_faddi, o_fmuli
        dq o_fsubi, o_fdivi, o_ftoi, o_itof, o_fout, o_fouti
        dq o_fneg, o_fsqrt, o_flt, o_flti
        dq o_parfor, o_parend
        dq o_shr, o_shri, o_andi

o_nop   db 'nop',0
o_ldi   db 'ldi',0
o_mov   db 'mov',0
o_add   db 'add',0
o_addi  db 'addi',0
o_sub   db 'sub',0
o_mul   db 'mul',0
o_jmp   db 'jmp',0
o_jz    db 'jz',0
o_jnz   db 'jnz',0
o_out   db 'out',0
o_save  db 'save',0
o_halt  db 'halt',0
o_inc   db 'inc',0
o_dec   db 'dec',0
o_ldin  db 'ldin',0
o_cmp   db 'cmp',0
o_lt    db 'lt',0
o_ldiw  db 'ldiw',0
o_stw   db 'stw',0
o_ldw   db 'ldw',0
o_lda   db 'lda',0
o_sta   db 'sta',0
o_ldax  db 'ldax',0
o_stax  db 'stax',0
o_div   db 'div',0
o_madd  db 'madd',0
o_maddi db 'maddi',0
o_muli  db 'muli',0
o_mod   db 'mod',0
o_modi  db 'modi',0
o_emit  db 'emit',0
o_patch db 'patch',0
o_jmpi  db 'jmpi',0
o_ldb   db 'ldb',0
o_stb   db 'stb',0
o_ldbi  db 'ldbi',0
o_stbi  db 'stbi',0
o_bt    db 'bt',0
o_bts   db 'bts',0
o_btr   db 'btr',0
o_bti   db 'bti',0
o_btsi  db 'btsi',0
o_btri  db 'btri',0
o_sys   db 'sys',0
o_batch db 'batch',0
o_fadd  db 'fadd',0
o_fsub  db 'fsub',0
o_fmul  db 'fmul',0
o_fdiv  db 'fdiv',0
o_faddi db 'faddi',0
o_fmuli db 'fmuli',0
o_fsubi db 'fsubi',0
o_fdivi db 'fdivi',0
o_ftoi  db 'ftoi',0
o_itof  db 'itof',0
o_fout  db 'fout',0
o_fouti db 'fouti',0
o_fneg  db 'fneg',0
o_fsqrt db 'fsqrt',0
o_flt   db 'flt',0
o_flti  db 'flti',0
o_parfor db 'parfor',0
o_parend db 'parend',0
o_shr   db 'shr',0
o_shri  db 'shri',0
o_andi  db 'andi',0

; 编译错误信息
hl_msgs:
        dq e_none, e_cells, e_syms, e_mem, e_eq
        dq e_lbrace, e_rbrace, e_rbrack, e_expr, e_cond
        dq e_undef, e_notarr, e_notsca, e_jump, e_op
        dq e_depth, e_dup, e_lbldup, e_lblcol, e_sysno
        dq e_segname, e_segfull, e_segopen, e_segdep, e_segmism
        dq e_then, e_goto, e_pfvar

e_none   db 'no error',0
e_cells  db 'too many cells',0
e_syms   db 'too many variables',0
e_mem    db 'variable memory exhausted (scratch full)',0
e_eq     db 39,'=',39,' expected',0
e_lbrace db 39,'{',39,' expected',0
e_rbrace db 39,'}',39,' or end of file expected',0
e_rbrack db 39,']',39,' expected',0
e_expr   db 'expression expected',0
e_cond   db 'comparison expected: < > == !=',0
e_undef  db 'undefined variable: ',0
e_notarr db 'not an array (use [i] only on arrays)',0
e_notsca db 'not a scalar (this name is an array)',0
e_jump   db 'jump target undefined or out of grid',0
e_op     db 'invalid statement',0
e_depth  db 'nesting too deep',0
e_dup    db 'variable already defined',0
e_lbldup db 'label defined twice: @',0
e_lblcol db 'label needs a colon: @name:',0
e_sysno  db 'sys() index must be a literal in 0..12',0
e_segname  db 'segment needs a name: <name ...>',0
e_segfull  db 'too many segments (max 32)',0
e_segopen  db 'malformed segment header: expect <name> or <name requires a, b>',0
e_segdep   db 'bad segment dependency list',0
e_then   db "'then' expected after the condition",0
e_pfvar  db 'par for loop variable must be a register variable (one of the first six vars)',0
e_goto   db "'goto' needs a label: goto @name",0
e_segmism  db 'segment close name does not match the open name',0

s_hl_head   db 13,10,'compile error:',13,10,0
s_hl_at     db '  line ',0
s_hl_ind    db '  | ',0
s_hl_sp     db ' ',0
s_hl_caret  db '^',0

s_h_hl      db 13,10,'[1] compile  (source -> grid)  [high-level syntax]',13,10,0
s_k_hlsrc   db '  source bytes',0
s_k_hln     db '  cells',0
s_k_hllab   db '  labels',0
s_unl_nl    db ' UNROLL',13,10,0
s_k_hldump  db '  cell dump (cell | op | A | B | next | true | false)',13,10,0
s_img_ok    db '[IMG] grid image written -> ',0
s_img_path  db '',0
s_img_bad   db '[IMG] failed to write grid image',13,10,0
s_t_hljump  db '  all jump targets inside grid',0
s_t_hllab   db '  no numeric jump (labels only)',0
s_t_hlop    db '  all opcodes valid',0
s_t_hlmem   db '  variables inside scratch',0
s_t_hlregs  db '  r0..r15 all owned by program',0
s_k_syms    db '  variables',0
s_k_words   db '  scratch words used',0
s_k_outs    db '  output:',0
s_k_sps    db '  cells/s',0
s_h_hlchk   db 13,10,'[2] compile-time defences',13,10,0

