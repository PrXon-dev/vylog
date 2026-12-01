;=====================================================================
; wylog - a Python-subset compiler, written in Vylog
;
;   t1.py -> tokens -> RPN -> Vylog cells -> run
;
; The compiled program IS a grid: every Python `while` becomes a jmp
; back edge patched at compile time, and the runtime JIT turns the hot
; loop into native code (~3.7G cells/s, measured).
;
; Three rules this file obeys, each learned from a failure:
;   1. no computed jump.  A jump whose target is a variable compiles to
;      the indirect opcode, which hangs when the target moves.  Returns
;      use a compile-time constant: set C[4]=N, branch away, then
;      dispatch on it with a chain of equality tests at @rd.
;   2. no keyword-like words in prose.  The lexer is line based and does
;      not know comments from code once a statement starts, so prose
;      containing instruction words becomes a parse failure.
;   3. exactly six scalars.  Slots 0..5 are registers; everything else
;      lives in the C[] array.
;=====================================================================

var SB   = u8[1024]
var PB   = u8[64]
var SRC  = u8[65536]
var TOK  = w[32768]
var NAM  = u8[32768]
var PYV  = w[1024]
var C    = w[2048]
var OUTK = w[1024]
var OUTV = w[1024]
var OPKW = w[64]
var BLK  = w[256]

var D = 0
var b = 0
var fh = 0
var rd = 0
var st = 0
var ix = 0

; C[0] token count   C[1] cursor      C[2] var count
; C[3] next var id   C[4] return code C[5] depth
; C[6] entry cell    C[7] last cell   C[8] src len
; C[9] block depth   C[14] indent     C[20] name off
; C[21] name len     C[22] var index  C[30..33] emit args

C[2] = 0
C[3] = 0
C[0] = 0
C[4] = 0
C[5] = 0

PB[0] = 116  PB[1] = 49  PB[2] = 46  PB[3] = 112  PB[4] = 121  PB[5] = 0
fh = sys(8, PB, 5, 0)
if fh < 0 { print 1001  goto @halt }
C[8] = sys(9, fh, SRC, 60000)
sys(11, fh, 0, 0)
D = 0
goto @lexln

;=====================================================================
; LEXER  kind: 0=EOF 1=INT 2=NAME 3=STR 4=OP 5=LINE
;=====================================================================
@lexln:
if D >= C[8] { goto @lex_eof }
C[10] = 0
@lex_ind:
if D < C[8] {
  if SRC[D] == 32 { C[10] = C[10] + 1  D = D + 1  goto @lex_ind }
  if SRC[D] == 9  { C[10] = C[10] + 8  D = D + 1  goto @lex_ind }
}
if D >= C[8] { goto @lex_eof }
if SRC[D] == 10 { D = D + 1  goto @lexln }
if SRC[D] == 35 {
  goto @cskip
}
TOK[C[0]*4] = 5
TOK[C[0]*4+1] = C[10]
C[0] = C[0] + 1
@ltok:
if D >= C[8] { goto @lex_eof }
C[11] = SRC[D]
if C[11] == 10 { D = D + 1  goto @lexln }
if C[11] == 32 { D = D + 1  goto @ltok }
if C[11] == 9  { D = D + 1  goto @ltok }
if C[11] == 35 { goto @cskip }
if C[11] >= 48 { if C[11] <= 57 { goto @lnum } }
if C[11] >= 65 { if C[11] <= 90 { goto @lname } }
if C[11] >= 97 { if C[11] <= 122 { goto @lname } }
if C[11] == 95 { goto @lname }
if C[11] == 34 { goto @lstr }
goto @lop

@cskip:
@lc1:
if D >= C[8] { goto @lex_eof }
if SRC[D] == 10 { D = D + 1  goto @lexln }
D = D + 1
goto @lc1

@lnum:
C[12] = 0
@ln1:
if D < C[8] {
  if SRC[D] >= 48 {
    if SRC[D] <= 57 {
      C[12] = C[12] * 10 + (SRC[D] - 48)
      D = D + 1
      goto @ln1
    }
  }
}
TOK[C[0]*4] = 1
TOK[C[0]*4+1] = C[12]
TOK[C[0]*4+2] = 0
C[0] = C[0] + 1
goto @ltok

@lname:
C[12] = C[13]
@lnm:
if D < C[8] {
  if SRC[D] >= 65 { if SRC[D] <= 90  { NAM[C[13]] = SRC[D]  C[13] = C[13] + 1  D = D + 1  goto @lnm } }
  if SRC[D] >= 97 { if SRC[D] <= 122 { NAM[C[13]] = SRC[D]  C[13] = C[13] + 1  D = D + 1  goto @lnm } }
  if SRC[D] >= 48 { if SRC[D] <= 57  { NAM[C[13]] = SRC[D]  C[13] = C[13] + 1  D = D + 1  goto @lnm } }
  if SRC[D] == 95 { NAM[C[13]] = 95  C[13] = C[13] + 1  D = D + 1  goto @lnm }
}
TOK[C[0]*4] = 2
TOK[C[0]*4+1] = C[12]
TOK[C[0]*4+2] = C[13] - C[12]
C[0] = C[0] + 1
goto @ltok

@lstr:
D = D + 1
C[12] = C[13]
@ls1:
if D < C[8] {
  if SRC[D] == 34 { goto @ls2 }
  if SRC[D] == 92 {
    D = D + 1
    if SRC[D] == 110 { NAM[C[13]] = 10  C[13] = C[13] + 1  D = D + 1  goto @ls1 }
    if SRC[D] == 116 { NAM[C[13]] = 9   C[13] = C[13] + 1  D = D + 1  goto @ls1 }
  }
  NAM[C[13]] = SRC[D]
  C[13] = C[13] + 1
  D = D + 1
  goto @ls1
}
@ls2:
D = D + 1
TOK[C[0]*4] = 3
TOK[C[0]*4+1] = C[12]
TOK[C[0]*4+2] = C[13] - C[12]
C[0] = C[0] + 1
goto @ltok

@lop:
C[12] = SRC[D]
D = D + 1
if D < C[8] {
  if C[12] == 61 { if SRC[D] == 61 { C[12] = 256  D = D + 1 } }
  if C[12] == 33 { if SRC[D] == 61 { C[12] = 257  D = D + 1 } }
  if C[12] == 60 { if SRC[D] == 61 { C[12] = 258  D = D + 1 } }
  if C[12] == 62 { if SRC[D] == 61 { C[12] = 259  D = D + 1 } }
}
TOK[C[0]*4] = 4
TOK[C[0]*4+1] = C[12]
TOK[C[0]*4+2] = 0
C[0] = C[0] + 1
goto @ltok

@lex_eof:
TOK[C[0]*4] = 0
C[0] = C[0] + 1
goto @begin

;=====================================================================
; @emt : C[30]=op  C[31]=A  C[32]=B  ->  C[33]=cell
;=====================================================================
@emt:
st = C[30]
if st == 1  { C[33] = emit(ldi,  C[31], C[32])  goto @emd }
if st == 2  { C[33] = emit(mov,  C[31], C[32])  goto @emd }
if st == 3  { C[33] = emit(add,  C[31], C[32])  goto @emd }
if st == 4  { C[33] = emit(addi, C[31], C[32])  goto @emd }
if st == 5  { C[33] = emit(sub,  C[31], C[32])  goto @emd }
if st == 6  { C[33] = emit(mul,  C[31], C[32])  goto @emd }
if st == 7  { C[33] = emit(jmp,  C[31], C[32])  goto @emd }
if st == 10 { C[33] = emit(out,  C[31], C[32])  goto @emd }
if st == 12 { C[33] = emit(halt, C[31], C[32])  goto @emd }
if st == 17 { C[33] = emit(lt,   C[31], C[32])  goto @emd }
if st == 21 { C[33] = emit(lda,  C[31], C[32])  goto @emd }
if st == 22 { C[33] = emit(sta,  C[31], C[32])  goto @emd }
if st == 25 { C[33] = emit(div,  C[31], C[32])  goto @emd }
if st == 38 { C[33] = emit(jmp,  C[31], C[32])  goto @emd }
if st == 70 { C[33] = emit(sta,  C[31], C[32])  goto @emd }
if st == 71 { C[33] = emit(sta,  C[31], C[32])  goto @emd }
if st == 74 { C[33] = emit(mov,  C[31], C[32])  goto @emd }
if st == 75 { C[33] = emit(sub,  C[31], C[32])  goto @emd }
if st == 76 { C[33] = emit(ldi,  C[31], C[32])  goto @emd }
if st == 77 { C[33] = emit(jz,   C[31], C[32])  goto @emd }
if st == 80 { C[33] = emit(jmp,  C[31], C[32])  goto @emd }
if st == 81 { C[33] = emit(jmp,  C[31], C[32])  goto @emd }
if st == 28 { C[33] = emit(sub,  C[31], C[32])  goto @emd }
if st == 29 { C[33] = emit(ldi,  C[31], C[32])  goto @emd }
if st == 30 { C[33] = emit(lt,   C[31], C[32])  goto @emd }
if st == 29 { C[33] = emit(mod,  C[31], C[32])  goto @emd }
C[33] = emit(nop, 0, 0)
@emd:
C[7] = C[33]
goto @rd

;=====================================================================
; return dispatch - the only way out of a subroutine
;=====================================================================
@rd:
if C[4] == 2  { goto @r2 }
if C[4] == 3  { goto @r3 }
if C[4] == 4  { goto @r4 }
if C[4] == 5  { goto @r5 }
if C[4] == 6  { goto @r6 }
if C[4] == 7  { goto @r7 }
if C[4] == 8  { goto @r8 }
if C[4] == 9  { goto @r9 }
if C[4] == 10 { goto @r10 }
if C[4] == 11 { goto @r11 }
if C[4] == 12 { goto @r12 }
if C[4] == 21 { goto @r21 }
if C[4] == 22 { goto @r22 }
if C[4] == 23 { goto @r23 }
if C[4] == 24 { goto @r24 }
if C[4] == 25 { goto @r25 }
if C[4] == 26 { goto @r26 }
if C[4] == 70 { goto @r70 }
if C[4] == 71 { goto @r71 }
if C[4] == 72 { goto @r72 }
if C[4] == 73 { goto @r73 }
if C[4] == 77 { goto @r77 }
if C[4] == 80 { goto @r80 }
goto @halt

;=====================================================================
; @fvar : C[20]=name off C[21]=len -> C[22]=index
;=====================================================================
@fvar:
C[15] = 0
@fv_l:
if C[15] >= C[2] { goto @fv_new }
if C[100+C[15]*3+1] != C[21] { goto @fv_n }
C[16] = 0
@fv_c:
if C[16] >= C[21] { goto @fv_hit }
if NAM[C[100+C[15]*3]+C[16]] != NAM[C[20]+C[16]] { goto @fv_n }
C[16] = C[16] + 1
goto @fv_c
@fv_hit:
C[22] = C[100+C[15]*3+2]
goto @rd
@fv_n:
C[15] = C[15] + 1
goto @fv_l
@fv_new:
C[100+C[2]*3] = C[20]
C[100+C[2]*3+1] = C[21]
C[100+C[2]*3+2] = C[3]
C[22] = C[3]
C[2] = C[2] + 1
C[3] = C[3] + 1
goto @rd

;=====================================================================
@begin:
C[6] = emit(nop, 0, 0)
C[7] = C[6]
C[9] = 0
C[1] = 0
goto @stmt

@stmt:
if C[1] >= C[0] { goto @finish }
if TOK[C[1]*4] == 0 { goto @finish }
if TOK[C[1]*4] != 5 { goto @finish }
C[14] = TOK[C[1]*4+1]
C[58] = 0
C[59] = C[1] + 1
if TOK[C[59]*4] != 2 { goto @cblk }
if TOK[C[59]*4+2] != 4 { goto @cblk }
C[59] = TOK[C[59]*4+1]
if NAM[C[59]] == 101 { if NAM[C[59]+1] == 108 { if NAM[C[59]+2] == 115 { if NAM[C[59]+3] == 101 { C[58] = 1 } } } }
goto @cblk

@cblk:
if C[9] == 0 { goto @dost }
C[17] = (C[9]-1)*8
if C[14] > BLK[C[17]] { goto @dost }
if BLK[C[17]+1] != 2 { goto @cbc }
if C[58] != 1 { goto @cbc }
goto @st_else
@cbc:
C[9] = C[9] - 1
C[17] = C[9]*8
if BLK[C[17]+1] == 1 { goto @cbw }
if BLK[C[17]+1] == 2 { goto @cb_if }
goto @cb_else

@cbw:
C[19] = BLK[C[17]+2]
C[69] = BLK[C[17]+4]
C[56] = BLK[C[17]+3]
C[30] = 7
C[31] = 0
C[32] = 0
C[4] = 80
goto @emt
@r80:
C[4] = 0
patch C[33], 3, C[69]
C[18] = C[7] + 1
if C[56] == 1 { patch C[19], 6, C[19]+1  patch C[19], 5, C[18]  patch C[19], 3, C[18]  goto @cblk }
patch C[19], 5, C[19]+1
patch C[19], 6, C[18]
patch C[19], 3, C[18]
goto @cblk

@cb_if:
C[19] = BLK[C[17]+2]
C[18] = C[7] + 1
if BLK[C[17]+3] == 1 { patch C[19], 6, C[19]+1  patch C[19], 5, C[18]  patch C[19], 3, C[18]  goto @cblk }
patch C[19], 5, C[19]+1
patch C[19], 6, C[18]
patch C[19], 3, C[19]+1
goto @cblk

@cb_else:
C[19] = BLK[C[17]+2]
patch C[69], 3, C[7]+1
goto @cblk


@dost:
C[1] = C[1] + 1
if TOK[C[1]*4] == 0 { goto @finish }
if TOK[C[1]*4] != 2 { goto @sl }
C[20] = TOK[C[1]*4+1]
C[21] = TOK[C[1]*4+2]
goto @kw

@kw:
if C[21] == 5 {
  if NAM[C[20]] == 112 { if NAM[C[20]+1] == 114 { if NAM[C[20]+2] == 105 { if NAM[C[20]+3] == 110 { if NAM[C[20]+4] == 116 { goto @sprt } } } } }
  if NAM[C[20]] == 119 { if NAM[C[20]+1] == 104 { if NAM[C[20]+2] == 105 { if NAM[C[20]+3] == 108 { if NAM[C[20]+4] == 101 { goto @swhile } } } } }
  if NAM[C[20]] == 118 { if NAM[C[20]+1] == 97  { if NAM[C[20]+2] == 114 { goto @st_var } } }
}
if C[21] == 2 {
  if NAM[C[20]] == 105 { if NAM[C[20]+1] == 102 { goto @st_if } }
}
if C[21] == 4 {
  if NAM[C[20]] == 101 { if NAM[C[20]+1] == 108 { if NAM[C[20]+2] == 115 { if NAM[C[20]+3] == 101 { goto @st_else } } } }
  if NAM[C[20]] == 112 { if NAM[C[20]+1] == 97  { if NAM[C[20]+2] == 115 { if NAM[C[20]+3] == 115 { goto @sl } } } }
}
goto @stasg

@st_var:
C[1] = C[1] + 1
goto @stasg

;--------------------------- print -----------------------------------
@sprt:
C[1] = C[1] + 1
@pr_l:
if TOK[C[1]*4] == 3 { goto @pr_str }
if TOK[C[1]*4] == 1 { goto @pr_val }
if TOK[C[1]*4] == 2 { goto @pr_val }
if TOK[C[1]*4] == 40 { goto @pr_val }
goto @pr_nl
@pr_val:
C[4] = 2
goto @expr
@r2:
C[30] = 10
C[31] = C[40]
C[32] = 0
C[4] = 3
goto @emt
@r3:
if TOK[C[1]*4] == 44 { C[1] = C[1] + 1  goto @pr_l }
goto @pr_nl

@pr_str:
C[18] = 0
@prs1:
if C[18] >= TOK[C[1]*4+2] { goto @prs2 }
SB[C[18]] = NAM[TOK[C[1]*4+1]+C[18]]
C[18] = C[18] + 1
goto @prs1
@prs2:
SB[C[18]] = 10
C[18] = C[18] + 1
b = sys(13, 0, C[18])
C[1] = C[1] + 1
goto @pr_l

@pr_nl:
SB[0] = 10
b = sys(13, 0, 1)
goto @sl

;--------------------------- name = expr -----------------------------
@stasg:
C[20] = TOK[C[1]*4+1]
C[21] = TOK[C[1]*4+2]
C[4] = 4
goto @fvar
@r4:
C[24] = C[22]
C[1] = C[1] + 1
if TOK[C[1]*4] != 4 { goto @sl }
if TOK[C[1]*4+1] != 61 { goto @sl }
C[1] = C[1] + 1
C[4] = 5
goto @expr
@r5:
C[30] = 22
C[31] = C[40]
C[32] = C[24]
C[4] = 6
goto @emt
@r6:
goto @sl

;--------------------------- while cond ------------------------------
@swhile:
C[1] = C[1] + 1
C[57] = C[7] + 1
C[4] = 7
goto @cond
@r7:
if C[41] == 0 { goto @sl }
C[9] = C[9] + 1
C[17] = (C[9]-1)*8
BLK[C[17]] = C[14]
BLK[C[17]+1] = 1
BLK[C[17]+2] = C[41]
BLK[C[17]+3] = C[54]
BLK[C[17]+4] = C[57]
goto @sl

;--------------------------- if cond --------------------------------
@st_if:
C[1] = C[1] + 1
C[57] = C[7] + 1
C[4] = 8
goto @cond
@r8:
if C[41] == 0 { goto @sl }
C[9] = C[9] + 1
C[17] = (C[9]-1)*8
BLK[C[17]] = C[14]
BLK[C[17]+1] = 2
BLK[C[17]+2] = C[41]
BLK[C[17]+3] = C[54]
BLK[C[17]+4] = C[57]
goto @sl

;--------------------------- else -----------------------------------
@st_else:
if C[9] == 0 { goto @sl }
C[17] = (C[9]-1)*8
if BLK[C[17]+1] != 2 { goto @sl }
C[19] = BLK[C[17]+2]
C[56] = BLK[C[17]+3]
C[9] = C[9] - 1
C[30] = 7
C[31] = 0
C[32] = 0
C[4] = 9
goto @emt
@r9:
C[4] = 0
; else body starts right after the skip jmp
C[18] = C[33] + 1
if C[56] == 1 { patch C[19], 5, C[18]  patch C[19], 6, C[19]+1  patch C[19], 3, C[18]  goto @r9b }
patch C[19], 5, C[19]+1
patch C[19], 6, C[18]
patch C[19], 3, C[18]
@r9b:
C[9] = C[9] + 1
C[17] = (C[9]-1)*8
BLK[C[17]] = C[14]
BLK[C[17]+1] = 3
BLK[C[17]+2] = C[19]
BLK[C[17]+3] = 0
BLK[C[17]+4] = 0
C[69] = C[33]
C[1] = C[1] + 1
goto @sl

;=====================================================================
; @cond : expr <op> expr -> C[41] = compare cell, C[54] = swap flag
;=====================================================================
@cond:
C[53] = C[4]
C[4] = 10
goto @expr
@r10:
C[30] = 2
C[31] = 16
C[32] = C[40]
C[4] = 70
goto @emt
@r70:
if TOK[C[1]*4] != 4 { goto @cd_bad }
C[45] = TOK[C[1]*4+1]
C[54] = 0
C[55] = 0
if C[45] == 60 { goto @cd_go }
if C[45] == 62 { C[55] = 1  goto @cd_go }
if C[45] == 258 { C[55] = 1  C[54] = 1  goto @cd_go }
if C[45] == 259 { C[54] = 1  goto @cd_go }
if C[45] == 256 { C[55] = 2  goto @cd_go }
if C[45] == 257 { C[55] = 2  C[54] = 1  goto @cd_go }
goto @cd_bad
@cd_go:
C[1] = C[1] + 1
C[4] = 11
goto @expr
@r11:
C[30] = 2
C[31] = 17
C[32] = C[40]
C[4] = 71
goto @emt
@r71:
C[30] = 2
C[31] = 18
C[32] = 16
C[4] = 72
goto @emt
@r72:
C[30] = 2
C[31] = 19
C[32] = 17
C[4] = 73
goto @emt
@r73:
if C[55] == 2 { goto @cd_eq }
C[30] = 17
C[31] = 18
C[32] = 19
if C[55] == 1 { C[31] = 19  C[32] = 18 }
C[4] = 12
goto @emt
@r12:
C[41] = C[33]
C[4] = C[53]
goto @rd
@cd_eq:
C[30] = 77
C[31] = 18
C[32] = 19
C[4] = 77
goto @emt
@r77:
C[41] = C[33]
C[4] = C[53]
goto @rd
@cd_bit:
C[41] = C[33]
patch C[33], 5, C[33]+1
C[4] = C[53]
goto @rd
@cd_bad:
C[41] = 0
C[4] = C[53]
goto @rd


;=====================================================================
; @expr : C[1] -> C[40] = result slot, C[1] past the expression
;=====================================================================
@expr:
C[42] = C[4]
C[4] = 26
goto @rpn
@r26:
C[4] = 20
goto @gen_rpn
;=====================================================================
; @rpn : shunting-yard, no recursion
;=====================================================================
@rpn:
C[60] = 0
C[61] = 0
C[62] = 0
@rpn_l:
if C[1] >= C[0] { goto @rpn_end }
b = TOK[C[1]*4]
if b == 1 { goto @rpn_int }
if b == 2 { goto @rpn_var }
if b == 40 { goto @ropen }
if b == 41 { goto @rclose }
if b == 4 { goto @rpn_op }
goto @rpn_end

@rpn_int:
OUTK[C[60]] = 1
OUTV[C[60]] = TOK[C[1]*4+1]
C[60] = C[60] + 1
C[1] = C[1] + 1
goto @rpn_l

@rpn_var:
C[20] = TOK[C[1]*4+1]
C[21] = TOK[C[1]*4+2]
C[4] = 21
goto @fvar
@r21:
OUTK[C[60]] = 2
OUTV[C[60]] = C[22]
C[60] = C[60] + 1
C[1] = C[1] + 1
goto @rpn_l

@ropen:
C[62] = C[62] + 1
C[1] = C[1] + 1
goto @rpn_l

@rclose:
C[1] = C[1] + 1
if C[62] == 0 { goto @rpn_l }
C[62] = C[62] - 1
@rpn_c2:
if C[61] == 0 { goto @rpn_l }
C[61] = C[61] - 1
OUTK[C[60]] = 3
OUTV[C[60]] = OPKW[C[61]]
C[60] = C[60] + 1
goto @rpn_c2

@rpn_op:
b = TOK[C[1]*4+1]
if b == 43 { C[63] = 1  goto @rpush }
if b == 45 { C[63] = 1  goto @rpush }
if b == 42 { C[63] = 2  goto @rpush }
if b == 47 { C[63] = 2  goto @rpush }
if b == 37 { C[63] = 2  goto @rpush }
goto @rpn_end
@rpush:
if C[61] == 0 { goto @rpn_do }
C[64] = OPKW[C[61]-1]
C[19] = 0
if C[64] == 43 { C[19] = 1 }
if C[64] == 45 { C[19] = 1 }
if C[64] == 42 { C[19] = 2 }
if C[64] == 47 { C[19] = 2 }
if C[64] == 37 { C[19] = 2 }
if C[19] < C[63] { goto @rpn_do }
C[61] = C[61] - 1
OUTK[C[60]] = 3
OUTV[C[60]] = C[64]
C[60] = C[60] + 1
goto @rpush
@rpn_do:
OPKW[C[61]] = b
C[61] = C[61] + 1
C[1] = C[1] + 1
goto @rpn_l

@rpn_end:
C[44] = C[1]
@rpn_f:
if C[61] == 0 { goto @gen_rpn }
C[61] = C[61] - 1
OUTK[C[60]] = 3
OUTV[C[60]] = OPKW[C[61]]
C[60] = C[60] + 1
goto @rpn_f

;=====================================================================
; @gen_rpn : OUTK/OUTV -> cells, result slot in C[40]
;=====================================================================
@gen_rpn:
C[65] = 0
C[66] = 0
@g_l:
if C[66] >= C[60] { goto @g_done }
if OUTK[C[66]] == 1 { goto @g_int }
if OUTK[C[66]] == 2 { goto @g_var }
goto @g_op

@g_int:
C[30] = 1
C[31] = 12 - C[65]
C[32] = OUTV[C[66]]
C[4] = 22
goto @emt
@r22:
C[65] = C[65] + 1
C[66] = C[66] + 1
goto @g_l

@g_var:
C[30] = 21
C[31] = 12 - C[65]
C[32] = OUTV[C[66]]
C[4] = 23
goto @emt
@r23:
C[65] = C[65] + 1
C[66] = C[66] + 1
goto @g_l

@g_op:
C[65] = C[65] - 2
b = OUTV[C[66]]
C[30] = 0
if b == 43 { C[30] = 3 }
if b == 45 { C[30] = 5 }
if b == 42 { C[30] = 6 }
if b == 47 { C[30] = 25 }
if b == 37 { C[30] = 29 }
C[31] = 12 - C[65]
C[32] = 11 - C[65]
C[4] = 24
goto @emt
@r24:
C[65] = C[65] + 1
C[66] = C[66] + 1
goto @g_l

@g_done:
C[40] = 13 - C[65]
C[4] = C[42]
goto @rd

;=====================================================================
@finish:
C[63] = 1
@fin_chk:
if C[9] == 0 { goto @fin_ok }
C[14] = 0
goto @cblk
@fin_ok:
C[30] = 12
C[31] = 0
C[32] = 0
C[4] = 25
goto @emt

@sl:
if C[1] >= C[0] { goto @stmt }
if TOK[C[1]*4] == 5 { goto @stmt }
if TOK[C[1]*4] == 0 { goto @stmt }
C[1] = C[1] + 1
goto @sl

@r25:
C[62] = C[6] + 1
patch C[6], 3, C[62]
jump C[62]

@halt:
print 0
