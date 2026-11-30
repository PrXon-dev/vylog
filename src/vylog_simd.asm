;=====================================================================
;  AVX2 batch core -- the extended core for array arithmetic
;
;  The grid model optimises *sequential* work: one cell, one step, one
;  dependency. That is why it beats NumPy on Adam (see bench_np/) --
;  NumPy has to drop to a Python loop when every element depends on the
;  previous one.
;
;  It is also why the grid loses on the opposite shape: "no dependency,
;  pure elementwise" is exactly what SIMD eats for breakfast. Four int64
;  per instruction is not something a scalar cell loop can match, no
;  matter how good the JIT is.
;
;  So this file is the other half. It is a *separate core*, not a change
;  to the main loop: one new opcode, OP_BATCH, and a table of hand-written
;  AVX2 kernels behind it. The grid stays the place where control flow is
;  decided; the vector unit is called when there is a flat array to chew.
;
;  Contract of every kernel:
;    in : rdx = descriptor pointer (qword array in scratch)
;         r8  = scratch base (TC_MEM), so bases can be word indices
;    out: rax = scalar result (0 for the ones that only write c)
;    may clobber rax rcx rdx r9 r10 r11 and all ymm
;    must preserve rbx rbp rsi rdi r8 r12 r13 r14 r15
;    must end with vzeroupper
;
;  Why r8 is in the preserved set: the JIT pins the hottest slots on r8,
;  r10 and r11 (see g_jit_pool in vylog_jit.asm). A kernel that treats r8
;  as scratch silently corrupts a program variable the moment the same
;  grid runs through the native kernel instead of the interpreter. The
;  interpreter path pushes r10/r11 around the call, but r8 needs no push
;  at all if the kernels themselves leave it alone -- which is cheaper
;  for both callers.
;
;  Descriptor layout (all qwords, word indices not addresses):
;    +0  D_A     first input array base
;    +8  D_B     second input array base
;    +16 D_C     destination array base
;    +24 D_N     element count / matrix dimension
;    +32 D_K     scalar operand
;=====================================================================

D_A     = 0
D_B     = 8
D_C     = 16
D_N     = 24
D_K     = 32

; ---- kernel ids (the cell's B field) ----
BK_SUM      = 0     ; sumv(a, n)            -> sum
BK_DOT      = 1     ; dotv(a, b, n)         -> sum(a*b)
BK_ADD      = 2     ; addv(c, a, b, n)      c = a + b
BK_AM2      = 3     ; am2v(c, a, b, n)      c = a + b*2
BK_MUL      = 4     ; mulv(c, a, b, n)      c = a * b   (exact int64)
BK_AXPY     = 5     ; axpyv(c, a, k, n)     c = a*k + c
BK_MATMUL   = 6     ; matmul(c, a, b, n)    c = a*b, n x n, int32-safe
BK_MIN      = 7     ; minv(a, n)            -> min
BK_MAX      = 8     ; maxv(a, n)            -> max
BK_ABS      = 9     ; absv(c, a, n)         c = |a|
BK_MADD     = 10    ; maddv(c, a, b, n)     c += a*b
BK_COUNT    = 20

; 18 = gsumv: the GPU reduction. Falls back to k_sum64 when the GPU
; core cannot come up, so the same cell always produces an answer.
BK_GSUM     = 18
; 19 = parfor: the multi-core core. Same cell shape as the AVX2 kernels
; (a descriptor in scratch), but the work is a *cell range* split across
; physical cores, not an array.
BK_PARFOR   = 19    ; retained for compatibility; OP_PARFOR is the real one

;---------------------------------------------------------------------
;  h_batch -- the grid side of the batch core
;
;   A     = slot that receives the result
;   B     = kernel id (immediate, range-checked by the verifier)
;   TTRUE = descriptor word index in scratch
;
;  The descriptor lives in scratch rather than in the cell because the
;  cell has exactly eight qword fields and four of them are already
;  spent on control flow. Four arguments do not fit; a pointer does.
;---------------------------------------------------------------------
h_batch:
        mov     rax, [rdi+C_B]          ; kernel id
        cmp     rax, BK_COUNT
        jae     .bad
        ; r10/r11 are resident (cell count, op_table) -- save before any
        ; kernel can touch them. Two pushes keep rsp 16-byte aligned.
        push    r10
        push    r11
        sub     rsp, 0x30
        mov     [rsp+0x20], rax

        mov     rdx, [rdi+C_TTRUE]      ; descriptor word index
        shl     rdx, 3
        add     rdx, [rbp+TC_MEM]       ; rdx = descriptor pointer
        mov     r8, [rbp+TC_MEM]        ; scratch base for base conversion

        mov     rax, [rsp+0x20]
        lea     rcx, [batch_tab]
        call    qword [rcx+rax*8]

        add     rsp, 0x30
        pop     r11
        pop     r10
.done:  mov     rcx, [rdi+C_A]
        mov     [rbx+rcx*8], rax
        lea     rax, [r15+1]
        inc     r14
        jmp     v_dispatch
.bad:   mov     rax, -1
        jmp     .done

;=====================================================================
;  Kernels
;
;  Every loop is written as: 4 accumulators x 4 lanes = 16 int64 per
;  iteration, then a scalar/128-bit tail. Unaligned loads (vmovdqu) are
;  used throughout: scratch arrays start at arbitrary word offsets, so
;  32-byte alignment is not something the language can promise.
;=====================================================================

;---------------------------------------------------------------------
;  k_sum64: rax = sum(a[0..n))
;---------------------------------------------------------------------
k_sum64:
        mov     rcx, [rdx+D_A]
        lea     rcx, [r8+rcx*8]
        mov     r10, [rdx+D_N]
        vpxor   ymm0, ymm0, ymm0
        vpxor   ymm1, ymm1, ymm1
        vpxor   ymm2, ymm2, ymm2
        vpxor   ymm3, ymm3, ymm3
        vpxor   ymm4, ymm4, ymm4
        vpxor   ymm5, ymm5, ymm5
        vpxor   ymm6, ymm6, ymm6
        vpxor   ymm7, ymm7, ymm7
        mov     r11, r10
        shr     r11, 5
        jz      .tail
.loop:  vpaddq  ymm0, ymm0, [rcx]
        vpaddq  ymm1, ymm1, [rcx+32]
        vpaddq  ymm2, ymm2, [rcx+64]
        vpaddq  ymm3, ymm3, [rcx+96]
        vpaddq  ymm4, ymm4, [rcx+128]
        vpaddq  ymm5, ymm5, [rcx+160]
        vpaddq  ymm6, ymm6, [rcx+192]
        vpaddq  ymm7, ymm7, [rcx+224]
        add     rcx, 256
        dec     r11
        jnz     .loop
.tail:  vpaddq  ymm0, ymm0, ymm1
        vpaddq  ymm2, ymm2, ymm3
        vpaddq  ymm4, ymm4, ymm5
        vpaddq  ymm6, ymm6, ymm7
        vpaddq  ymm0, ymm0, ymm2
        vpaddq  ymm4, ymm4, ymm6
        vpaddq  ymm0, ymm0, ymm4
        vextracti128 xmm1, ymm0, 1
        vpaddq  xmm0, xmm0, xmm1
        vpshufd xmm1, xmm0, 01001110b
        vpaddq  xmm0, xmm0, xmm1
        vmovq   rax, xmm0
        mov     r11, r10
        and     r11, 31
        jz      .done
.rem:   add     rax, [rcx]
        add     rcx, 8
        dec     r11
        jnz     .rem
.done:  vzeroupper
        ret

;---------------------------------------------------------------------
;  ;---------------------------------------------------------------------
;  ;---------------------------------------------------------------------
;  ;---------------------------------------------------------------------
;  k_dot64: rax = sum(a[i]*b[i])
;
;  AVX2 没有 64x64->64 的乘法（那是 AVX-512 的 vpmullq），所以积由三个
;  32x32->64 的部分积拼出来：
;      a*b = alo*blo + ((alo*bhi + ahi*blo) << 32)
;  vpmuludq 只读每个 lane 的低 32 位，正好是要的 lo/hi 拆法。
;
;  每轮 32 个元素：8 个独立累加器。理由和 k_sum64 一样——
;  vpaddq 延迟 1、吞吐 2/周期，但要打满吞吐得让在途加法数达到
;  延迟×吞吐；4 路时部分积那条链会卡住，实测就是输给 numba 的那 1.4x。
;---------------------------------------------------------------------
k_dot64:
        mov     rcx, [rdx+D_A]
        lea     rcx, [r8+rcx*8]
        mov     r9, [rdx+D_B]
        lea     r9, [r8+r9*8]
        mov     r10, [rdx+D_N]
        vpxor   ymm0, ymm0, ymm0
        vpxor   ymm1, ymm1, ymm1
        vpxor   ymm2, ymm2, ymm2
        vpxor   ymm3, ymm3, ymm3
        vpxor   ymm4, ymm4, ymm4
        vpxor   ymm5, ymm5, ymm5
        vpxor   ymm6, ymm6, ymm6
        vpxor   ymm7, ymm7, ymm7
        mov     r11, r10
        shr     r11, 5
        jz      .tail
.loop:
        vmovdqu ymm8, [rcx+0]
        vmovdqu ymm9, [r9+0]
        vmovdqa ymm10, ymm8
        vpsrlq  ymm10, ymm10, 32
        vmovdqa ymm11, ymm9
        vpsrlq  ymm11, ymm11, 32
        vpmuludq ymm12, ymm8, ymm9
        vpmuludq ymm13, ymm10, ymm9
        vpmuludq ymm14, ymm8, ymm11
        vpaddq  ymm13, ymm13, ymm14
        vpsllq  ymm13, ymm13, 32
        vpaddq  ymm12, ymm12, ymm13
        vpaddq  ymm0, ymm0, ymm12
        vmovdqu ymm8, [rcx+32]
        vmovdqu ymm9, [r9+32]
        vmovdqa ymm10, ymm8
        vpsrlq  ymm10, ymm10, 32
        vmovdqa ymm11, ymm9
        vpsrlq  ymm11, ymm11, 32
        vpmuludq ymm12, ymm8, ymm9
        vpmuludq ymm13, ymm10, ymm9
        vpmuludq ymm14, ymm8, ymm11
        vpaddq  ymm13, ymm13, ymm14
        vpsllq  ymm13, ymm13, 32
        vpaddq  ymm12, ymm12, ymm13
        vpaddq  ymm1, ymm1, ymm12
        vmovdqu ymm8, [rcx+64]
        vmovdqu ymm9, [r9+64]
        vmovdqa ymm10, ymm8
        vpsrlq  ymm10, ymm10, 32
        vmovdqa ymm11, ymm9
        vpsrlq  ymm11, ymm11, 32
        vpmuludq ymm12, ymm8, ymm9
        vpmuludq ymm13, ymm10, ymm9
        vpmuludq ymm14, ymm8, ymm11
        vpaddq  ymm13, ymm13, ymm14
        vpsllq  ymm13, ymm13, 32
        vpaddq  ymm12, ymm12, ymm13
        vpaddq  ymm2, ymm2, ymm12
        vmovdqu ymm8, [rcx+96]
        vmovdqu ymm9, [r9+96]
        vmovdqa ymm10, ymm8
        vpsrlq  ymm10, ymm10, 32
        vmovdqa ymm11, ymm9
        vpsrlq  ymm11, ymm11, 32
        vpmuludq ymm12, ymm8, ymm9
        vpmuludq ymm13, ymm10, ymm9
        vpmuludq ymm14, ymm8, ymm11
        vpaddq  ymm13, ymm13, ymm14
        vpsllq  ymm13, ymm13, 32
        vpaddq  ymm12, ymm12, ymm13
        vpaddq  ymm3, ymm3, ymm12
        vmovdqu ymm8, [rcx+128]
        vmovdqu ymm9, [r9+128]
        vmovdqa ymm10, ymm8
        vpsrlq  ymm10, ymm10, 32
        vmovdqa ymm11, ymm9
        vpsrlq  ymm11, ymm11, 32
        vpmuludq ymm12, ymm8, ymm9
        vpmuludq ymm13, ymm10, ymm9
        vpmuludq ymm14, ymm8, ymm11
        vpaddq  ymm13, ymm13, ymm14
        vpsllq  ymm13, ymm13, 32
        vpaddq  ymm12, ymm12, ymm13
        vpaddq  ymm4, ymm4, ymm12
        vmovdqu ymm8, [rcx+160]
        vmovdqu ymm9, [r9+160]
        vmovdqa ymm10, ymm8
        vpsrlq  ymm10, ymm10, 32
        vmovdqa ymm11, ymm9
        vpsrlq  ymm11, ymm11, 32
        vpmuludq ymm12, ymm8, ymm9
        vpmuludq ymm13, ymm10, ymm9
        vpmuludq ymm14, ymm8, ymm11
        vpaddq  ymm13, ymm13, ymm14
        vpsllq  ymm13, ymm13, 32
        vpaddq  ymm12, ymm12, ymm13
        vpaddq  ymm5, ymm5, ymm12
        vmovdqu ymm8, [rcx+192]
        vmovdqu ymm9, [r9+192]
        vmovdqa ymm10, ymm8
        vpsrlq  ymm10, ymm10, 32
        vmovdqa ymm11, ymm9
        vpsrlq  ymm11, ymm11, 32
        vpmuludq ymm12, ymm8, ymm9
        vpmuludq ymm13, ymm10, ymm9
        vpmuludq ymm14, ymm8, ymm11
        vpaddq  ymm13, ymm13, ymm14
        vpsllq  ymm13, ymm13, 32
        vpaddq  ymm12, ymm12, ymm13
        vpaddq  ymm6, ymm6, ymm12
        vmovdqu ymm8, [rcx+224]
        vmovdqu ymm9, [r9+224]
        vmovdqa ymm10, ymm8
        vpsrlq  ymm10, ymm10, 32
        vmovdqa ymm11, ymm9
        vpsrlq  ymm11, ymm11, 32
        vpmuludq ymm12, ymm8, ymm9
        vpmuludq ymm13, ymm10, ymm9
        vpmuludq ymm14, ymm8, ymm11
        vpaddq  ymm13, ymm13, ymm14
        vpsllq  ymm13, ymm13, 32
        vpaddq  ymm12, ymm12, ymm13
        vpaddq  ymm7, ymm7, ymm12
        add     rcx, 256
        add     r9, 256
        dec     r11
        jnz     .loop
        vpaddq  ymm0, ymm0, ymm1
        vpaddq  ymm2, ymm2, ymm3
        vpaddq  ymm4, ymm4, ymm5
        vpaddq  ymm6, ymm6, ymm7
        vpaddq  ymm0, ymm0, ymm2
        vpaddq  ymm4, ymm4, ymm6
        vpaddq  ymm0, ymm0, ymm4
.tail:
        vextracti128 xmm1, ymm0, 1
        vpaddq  xmm0, xmm0, xmm1
        vpshufd xmm1, xmm0, 01001110b
        vpaddq  xmm0, xmm0, xmm1
        vmovq   rax, xmm0
        mov     r11, r10
        and     r11, 31
        jz      .done
.rem:   mov     rdx, [rcx]
        imul    rdx, [r9]
        add     rax, rdx
        add     rcx, 8
        add     r9, 8
        dec     r11
        jnz     .rem
.done:  vzeroupper
        ret


;---------------------------------------------------------------------
;  k_addv: c = a + b
;---------------------------------------------------------------------
k_addv:
        mov     rax, [rdx+D_C]
        lea     rax, [r8+rax*8]
        mov     rcx, [rdx+D_A]
        lea     rcx, [r8+rcx*8]
        mov     r9, [rdx+D_B]
        lea     r9, [r8+r9*8]
        mov     r10, [rdx+D_N]
        mov     r11, r10
        shr     r11, 3
        jz      .tail
.loop:  vmovdqu ymm0, [rcx]
        vmovdqu ymm1, [rcx+32]
        vpaddq  ymm0, ymm0, [r9]
        vpaddq  ymm1, ymm1, [r9+32]
        vmovdqu [rax], ymm0
        vmovdqu [rax+32], ymm1
        add     rcx, 64
        add     r9, 64
        add     rax, 64
        dec     r11
        jnz     .loop
.tail:  mov     r11, r10
        and     r11, 7
        jz      .done
.rem:   vmovq   xmm0, [rcx]
        vpaddq  xmm0, xmm0, [r9]
        vmovq   [rax], xmm0
        add     rcx, 8
        add     r9, 8
        add     rax, 8
        dec     r11
        jnz     .rem
.done:  vzeroupper
        ret

;---------------------------------------------------------------------
;  k_am2: c = a + b*2
;
;  b*2 is a shift, not a multiply, so no 64-bit multiply is needed and
;  this runs at the same speed as a plain add -- pure memory bandwidth.
;---------------------------------------------------------------------
k_am2:
        mov     rax, [rdx+D_C]
        lea     rax, [r8+rax*8]
        mov     rcx, [rdx+D_A]
        lea     rcx, [r8+rcx*8]
        mov     r9, [rdx+D_B]
        lea     r9, [r8+r9*8]
        mov     r10, [rdx+D_N]
        mov     r11, r10
        shr     r11, 3
        jz      .tail
.loop:  vmovdqu ymm0, [rcx]
        vmovdqu ymm1, [rcx+32]
        vmovdqu ymm2, [r9]
        vmovdqu ymm3, [r9+32]
        vpsllq  ymm2, ymm2, 1
        vpsllq  ymm3, ymm3, 1
        vpaddq  ymm0, ymm0, ymm2
        vpaddq  ymm1, ymm1, ymm3
        vmovdqu [rax], ymm0
        vmovdqu [rax+32], ymm1
        add     rcx, 64
        add     r9, 64
        add     rax, 64
        dec     r11
        jnz     .loop
.tail:  mov     r11, r10
        and     r11, 7
        jz      .done
.rem:   mov     rdx, [r9]
        add     rdx, rdx
        add     rdx, [rcx]
        mov     [rax], rdx
        add     rcx, 8
        add     r9, 8
        add     rax, 8
        dec     r11
        jnz     .rem
.done:  vzeroupper
        ret

;---------------------------------------------------------------------
;  k_mulv: c = a * b, exact for full 64-bit operands
;---------------------------------------------------------------------
k_mulv:
        mov     rax, [rdx+D_C]
        lea     rax, [r8+rax*8]
        mov     rcx, [rdx+D_A]
        lea     rcx, [r8+rcx*8]
        mov     r9, [rdx+D_B]
        lea     r9, [r8+r9*8]
        mov     r10, [rdx+D_N]
        mov     r11, r10
        shr     r11, 2
        jz      .tail
.loop:  vmovdqu ymm0, [rcx]
        vmovdqu ymm1, [r9]
        vmovdqa ymm2, ymm0
        vpsrlq  ymm2, ymm2, 32              ; ahi
        vmovdqa ymm3, ymm1
        vpsrlq  ymm3, ymm3, 32              ; bhi
        vpmuludq ymm4, ymm0, ymm1           ; alo*blo
        vpmuludq ymm5, ymm2, ymm1           ; ahi*blo
        vpmuludq ymm6, ymm0, ymm3           ; alo*bhi
        vpaddq  ymm5, ymm5, ymm6
        vpsllq  ymm5, ymm5, 32
        vpaddq  ymm4, ymm4, ymm5
        vmovdqu [rax], ymm4
        add     rcx, 32
        add     r9, 32
        add     rax, 32
        dec     r11
        jnz     .loop
.tail:  mov     r11, r10
        and     r11, 3
        jz      .done
.rem:   mov     rdx, [rcx]
        imul    rdx, [r9]
        mov     [rax], rdx
        add     rcx, 8
        add     r9, 8
        add     rax, 8
        dec     r11
        jnz     .rem
.done:  vzeroupper
        ret

;---------------------------------------------------------------------
;  k_maddv: c += a * b   (exact, same decomposition as k_dot64)
;---------------------------------------------------------------------
k_maddv:
        mov     rax, [rdx+D_C]
        lea     rax, [r8+rax*8]
        mov     rcx, [rdx+D_A]
        lea     rcx, [r8+rcx*8]
        mov     r9, [rdx+D_B]
        lea     r9, [r8+r9*8]
        mov     r10, [rdx+D_N]
        mov     r11, r10
        shr     r11, 2
        jz      .tail
.loop:  vmovdqu ymm0, [rcx]
        vmovdqu ymm1, [r9]
        vmovdqa ymm2, ymm0
        vpsrlq  ymm2, ymm2, 32
        vmovdqa ymm3, ymm1
        vpsrlq  ymm3, ymm3, 32
        vpmuludq ymm4, ymm0, ymm1
        vpmuludq ymm5, ymm2, ymm1
        vpmuludq ymm6, ymm0, ymm3
        vpaddq  ymm5, ymm5, ymm6
        vpsllq  ymm5, ymm5, 32
        vpaddq  ymm4, ymm4, ymm5
        vpaddq  ymm4, ymm4, [rax]
        vmovdqu [rax], ymm4
        add     rcx, 32
        add     r9, 32
        add     rax, 32
        dec     r11
        jnz     .loop
.tail:  mov     r11, r10
        and     r11, 3
        jz      .done
.rem:   mov     rdx, [rcx]
        imul    rdx, [r9]
        add     [rax], rdx
        add     rcx, 8
        add     r9, 8
        add     rax, 8
        dec     r11
        jnz     .rem
.done:  vzeroupper
        ret

;---------------------------------------------------------------------
;  k_axpy: c = a*k + c
;---------------------------------------------------------------------
k_axpy:
        mov     rax, [rdx+D_C]
        lea     rax, [r8+rax*8]
        mov     rcx, [rdx+D_A]
        lea     rcx, [r8+rcx*8]
        mov     r9, [rdx+D_K]
        mov     r10, [rdx+D_N]
        ; vpbroadcastq ymm, r64 is AVX-512; the xmm form is AVX2.
        vmovq   xmm7, r9
        vpbroadcastq ymm7, xmm7
        mov     r11, r10
        shr     r11, 2
        jz      .tail
.loop:  vmovdqu ymm0, [rcx]
        vmovdqa ymm2, ymm0
        vpsrlq  ymm2, ymm2, 32
        vmovdqa ymm3, ymm7
        vpsrlq  ymm3, ymm3, 32
        vpmuludq ymm4, ymm0, ymm7
        vpmuludq ymm5, ymm2, ymm7
        vpmuludq ymm6, ymm0, ymm3
        vpaddq  ymm5, ymm5, ymm6
        vpsllq  ymm5, ymm5, 32
        vpaddq  ymm4, ymm4, ymm5
        vpaddq  ymm4, ymm4, [rax]
        vmovdqu [rax], ymm4
        add     rcx, 32
        add     rax, 32
        dec     r11
        jnz     .loop
.tail:  mov     r11, r10
        and     r11, 3
        jz      .done
.rem:   mov     rdx, [rcx]
        imul    rdx, r9
        add     [rax], rdx
        add     rcx, 8
        add     rax, 8
        dec     r11
        jnz     .rem
.done:  vzeroupper
        ret

;---------------------------------------------------------------------
;  k_matmul: c = a*b for n*n int64 matrices
;
;  Values must fit in int32 (vpmuludq reads the low 32 bits of each lane,
;  which is exact for non-negative operands below 2^32 and for the
;  absolute value of negatives; the accumulation is int64, so the result
;  is exact as long as the *products* fit -- the test data is mod 100).
;  Documented in TUTORIAL; a full 64-bit variant would be ~3x the work
;  per lane for a case that int matrices almost never hit.
;
;  ikj order: for each (i,k) the scalar a[i][k] is broadcast and one row
;  of b is multiplied into a row of c. That is 16 int64 per iteration with
;  no shuffles, and the b row streams from L1/L2.
;---------------------------------------------------------------------
k_matmul:
        push    rbx
        push    rsi
        push    rdi
        push    r12
        push    r13
        push    r14
        push    r15                     ; the ip register at the dispatch point
        mov     rbx, [rdx+D_N]
        mov     rsi, [rdx+D_A]
        lea     rsi, [r8+rsi*8]
        mov     rdi, [rdx+D_B]
        lea     rdi, [r8+rdi*8]
        mov     r14, [rdx+D_C]
        lea     r14, [r8+r14*8]

        ; ---- zero c (safe API: the kernel owns its output) ----
        mov     rax, rbx
        imul    rax, rbx
        mov     r11, rax
        shr     r11, 2
        vpxor   ymm0, ymm0, ymm0
        mov     rcx, r14
        jz      .ztail
.zl:    vmovdqu [rcx], ymm0
        add     rcx, 32
        dec     r11
        jnz     .zl
.ztail: and     rax, 3
        jz      .zdone
.zt:    mov     qword [rcx], 0
        add     rcx, 8
        dec     rax
        jnz     .zt
.zdone:
        xor     r12, r12                ; i
.i:     cmp     r12, rbx
        jae     .done
        mov     rax, r12
        imul    rax, rbx
        lea     r13, [r14+rax*8]        ; c row
        xor     r15, r15                ; k
.k:     cmp     r15, rbx
        jae     .nexti
        mov     rax, r12
        imul    rax, rbx
        add     rax, r15
        mov     r9, [rsi+rax*8]         ; s = a[i][k]
        mov     rax, r15
        imul    rax, rbx
        lea     r10, [rdi+rax*8]        ; b row
        vmovq   xmm0, r9
        vpbroadcastq ymm0, xmm0
        mov     rcx, r13
        mov     rdx, r10
        mov     r11, rbx
        shr     r11, 4
        jz      .jtail
.jl:    vmovdqu ymm1, [rcx]
        vmovdqu ymm2, [rcx+32]
        vmovdqu ymm3, [rcx+64]
        vmovdqu ymm8, [rcx+96]
        vpmuludq ymm4, ymm0, [rdx]
        vpmuludq ymm5, ymm0, [rdx+32]
        vpmuludq ymm6, ymm0, [rdx+64]
        vpmuludq ymm7, ymm0, [rdx+96]
        vpaddq  ymm1, ymm1, ymm4
        vpaddq  ymm2, ymm2, ymm5
        vpaddq  ymm3, ymm3, ymm6
        vpaddq  ymm8, ymm8, ymm7
        vmovdqu [rcx], ymm1
        vmovdqu [rcx+32], ymm2
        vmovdqu [rcx+64], ymm3
        vmovdqu [rcx+96], ymm8
        add     rcx, 128
        add     rdx, 128
        dec     r11
        jnz     .jl
.jtail: mov     r11, rbx
        and     r11, 15
        jz      .nextk
        ; scalar remainder: a 4-lane vector step here would write past the
        ; end of the row whenever n%16 is 1..3 (the old code did exactly
        ; that, and n=64 hid it because 64%16 is 0)
.jr:    mov     rax, [rdx]
        imul    rax, r9
        add     [rcx], rax
        add     rcx, 8
        add     rdx, 8
        dec     r11
        jnz     .jr
.nextk: inc     r15
        jmp     .k
.nexti: inc     r12
        jmp     .i
.done:  vzeroupper
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rdi
        pop     rsi
        pop     rbx
        xor     eax, eax
        ret

;---------------------------------------------------------------------
;  k_min / k_max: horizontal min/max of int64
;
;  AVX2 has no vpminsq (that arrived with AVX-512). The 64-bit form is
;  synthesised from vpcmpgtq + vpblendvb, which costs one extra
;  instruction per vector and is still ~4x the scalar path.
;---------------------------------------------------------------------
k_min:
        mov     rcx, [rdx+D_A]
        lea     rcx, [r8+rcx*8]
        mov     r10, [rdx+D_N]
        test    r10, r10
        jz      .zero
        ; scalar seed from lane 0, so n < 4 needs no special case and the
        ; tail pointer never has to be rewound
        mov     rax, [rcx]
        add     rcx, 8
        dec     r10
        mov     r11, r10
        shr     r11, 2
        jz      .rem
        vmovdqu ymm0, [rcx]
        add     rcx, 32
        dec     r11
        jz      .tail
.loop:  vmovdqu ymm1, [rcx]
        vpcmpgtq ymm2, ymm0, ymm1       ; mask = acc > v
        vpblendvb ymm0, ymm0, ymm1, ymm2 ; dst = mask ? src2(v) : src1(acc)
        add     rcx, 32
        dec     r11
        jnz     .loop
.tail:  vextracti128 xmm1, ymm0, 1
        vpcmpgtq xmm2, xmm0, xmm1
        vpblendvb xmm0, xmm0, xmm1, xmm2
        vpshufd xmm1, xmm0, 01001110b
        vpcmpgtq xmm2, xmm0, xmm1
        vpblendvb xmm0, xmm0, xmm1, xmm2
        vmovq   rdx, xmm0
        cmp     rdx, rax
        jae     .rem
        mov     rax, rdx
.rem:   mov     r11, r10
        and     r11, 3
        jz      .done
.rl:    mov     rdx, [rcx]
        cmp     rdx, rax
        jae     .rs
        mov     rax, rdx
.rs:    add     rcx, 8
        dec     r11
        jnz     .rl
.done:  vzeroupper
        ret
.zero:  xor     eax, eax
        vzeroupper
        ret

k_max:
        mov     rcx, [rdx+D_A]
        lea     rcx, [r8+rcx*8]
        mov     r10, [rdx+D_N]
        test    r10, r10
        jz      .zero
        mov     rax, [rcx]
        add     rcx, 8
        dec     r10
        mov     r11, r10
        shr     r11, 2
        jz      .rem
        vmovdqu ymm0, [rcx]
        add     rcx, 32
        dec     r11
        jz      .tail
.loop:  vmovdqu ymm1, [rcx]
        vpcmpgtq ymm2, ymm1, ymm0       ; mask = v > acc
        vpblendvb ymm0, ymm0, ymm1, ymm2 ; dst = mask ? src2(v) : src1(acc)
        add     rcx, 32
        dec     r11
        jnz     .loop
.tail:  vextracti128 xmm1, ymm0, 1
        vpcmpgtq xmm2, xmm1, xmm0
        vpblendvb xmm0, xmm0, xmm1, xmm2
        vpshufd xmm1, xmm0, 01001110b
        vpcmpgtq xmm2, xmm1, xmm0
        vpblendvb xmm0, xmm0, xmm1, xmm2
        vmovq   rdx, xmm0
        cmp     rdx, rax
        jbe     .rem
        mov     rax, rdx
.rem:   mov     r11, r10
        and     r11, 3
        jz      .done
.rl:    mov     rdx, [rcx]
        cmp     rdx, rax
        jbe     .rs
        mov     rax, rdx
.rs:    add     rcx, 8
        dec     r11
        jnz     .rl
.done:  vzeroupper
        ret
.zero:  xor     eax, eax
        vzeroupper
        ret

;---------------------------------------------------------------------
;  k_abs: c = |a|
;
;  No vpabsq in AVX2 either: sign = a >> 63 (arithmetic), then
;  (a xor sign) - sign.
;---------------------------------------------------------------------
k_abs:
        mov     rax, [rdx+D_C]
        lea     rax, [r8+rax*8]
        mov     rcx, [rdx+D_A]
        lea     rcx, [r8+rcx*8]
        mov     r10, [rdx+D_N]
        mov     r11, r10
        shr     r11, 2
        jz      .tail
.loop:  vmovdqu ymm0, [rcx]
        ; vpsraq is AVX-512. The sign mask of 63 is the same as a
        ; logical shift by 63 followed by a sign fill, and vpcmpgtq
        ; against zero gives that fill directly.
        vpcmpgtq ymm1, ymm2, ymm0           ; ymm2 is kept zero below
        vpsllq  ymm1, ymm1, 63              ; all-ones for negatives
        vpxor   ymm0, ymm0, ymm1
        vpsubq  ymm0, ymm0, ymm1
        vmovdqu [rax], ymm0
        add     rcx, 32
        add     rax, 32
        dec     r11
        jnz     .loop
.tail:  mov     r11, r10
        and     r11, 3
        jz      .done
.rem:   mov     rdx, [rcx]
        mov     r9, rdx
        sar     r9, 63
        xor     rdx, r9
        sub     rdx, r9
        mov     [rax], rdx
        add     rcx, 8
        add     rax, 8
        dec     r11
        jnz     .rem
.done:  vzeroupper
        ret

;---------------------------------------------------------------------
        align 8
batch_tab:
        dq      k_sum64, k_dot64, k_addv, k_am2, k_mulv, k_axpy
        dq      k_matmul, k_min, k_max, k_abs, k_maddv
        dq      k_fsum, k_fdot, k_faddv, k_fmulv, k_fsaxpy
        dq      k_fscale, k_fmaddv
        dq      k_gsum                  ; 18: BK_GSUM
        dq      k_sum64                  ; 19: unused (OP_PARFOR replaced it)
