;=====================================================================
;  GPU core -- the third core, after the scalar grid and the AVX2 batch
;
;  Why this file exists at all:
;
;  The grid is good at *sequential* work: one cell, one step, one
;  dependency. The AVX2 batch core (vylog_simd.asm) is good at *flat*
;  work that fits in one cache-friendly pass. Neither has anything to
;  say about 10^7..10^8 elements, because the data will not fit in L3
;  and the arithmetic is trivially parallel. That is a GPU's whole
;  reason for being.
;
;  What this ran at on the reference machine (RTX 3050 Laptop, sm_86,
;  16 SM, PCIe):
;
;      pageable H2D     5.9 GB/s   (driver stages through a bounce buffer)
;      pinned   H2D    12.8 GB/s   (DMA straight out of user memory)
;      pinned   D2H    13.1 GB/s
;      kernel on device 175 GB/s   (512 MB summed in 2.9 ms)
;
;  The gap between 13 and 175 is the entire design constraint. A
;  one-shot call -- upload, compute, download -- *cannot* win: moving
;  8 bytes per element over PCIe costs far more than reading them from
;  HBM. So this core is built around a *resident mirror*:
;
;    gpu_upload(a)  copies an array into VRAM once and remembers it;
;    every gpu* call then runs in place in VRAM;
;    only the scalar answer comes back (a few bytes).
;
;  The useful shape is therefore "one upload, many kernels" -- an
;  iterative solver, a training loop, a repeated reduction over a big
;  buffer. The report prints the upload cost separately so the wall is
;  visible instead of hidden in an average.
;
;  Fallback contract: no nvcuda.dll, no device, or a PTX that fails to
;  JIT all make every entry point return 0, and the *same* batch cell
;  runs the AVX2 kernel instead. A program asking for the GPU on a
;  machine without one still gets the right answer, just slower, and
;  the language layer needs no branch for it.
;=====================================================================

; Mutable state and the PTX text live in .data. vylog_simd.asm, which
; concatenates ahead of this file, leaves the current section at .text
; (read-only), so without this the first write to g_gpu_try faults.
section '.data' data readable writeable

GMAXA       = 16            ; resident array slots (a..p, one per base)
GPAD        = 512           ; slack so a later size bump cannot overflow
GPUHOST     = 4*1024*1024   ; pinned staging chunk (large enough for the
                            ; biggest array this language can address)

;---------------------------------------------------------------------
;  driver state
;---------------------------------------------------------------------
g_gpu_dll   dq 0
g_gpu_try   dq 0            ; 1 = bring-up already attempted
g_gpu_ok    dq 0            ; 1 = ready, 0 = software fallback
g_gpu_dev   dq 0
g_gpu_ctx   dq 0
g_gpu_mod   dq 0
g_gpu_fn    dq 0
g_gpu_rc    dq 0


g_gpu_cc    dq 0
g_gpu_sm    dq 0
g_gpu_name  rb 128
g_gpu_errlog rb 2048
g_gpu_dbg   dq 0
g_gpu_step  dq 0
g_gpu_lazy  dq 0
g_gpu_bench dq 0

g_gpu_gsum  dq 0            ; grid-stride i64 partial sums
g_gpu_sum   dq 0            ; fold partials -> scalar
g_gpu_add   dq 0            ; c = a + b     (i64)
g_gpu_mul   dq 0            ; c = a * b     (i64)
g_gpu_axpy  dq 0            ; c = a*k + c   (i64)
g_gpu_fsum  dq 0            ; f64 reduction
g_gpu_addf  dq 0            ; c = a + b     (f64)
g_gpu_mulf  dq 0            ; c = a * b     (f64)
g_gpu_axpyf dq 0            ; c = a*k + c   (f64)

; resident mirrors, one entry per descriptor base slot
g_gpu_dptr  dq GMAXA dup(0)
g_gpu_dcap  dq GMAXA dup(0)
g_gpu_hptr  dq GMAXA dup(0)
g_gpu_dirty dq GMAXA dup(1)
g_gpu_host  dq 0            ; pinned bounce buffer
g_gpu_hostsz dq 0
g_gpu_scr   dq 0            ; device scratch for partial sums
g_gpu_ret   dq 0            ; single-qword device result slot

; counters
g_gpu_nup   dq 0
g_gpu_nk    dq 0
g_gpu_ndn   dq 0
g_gpu_tup   dq 0
g_gpu_tk    dq 0
g_gpu_tdn   dq 0

; resolved driver entry points
g_p_cuInit          dq 0
g_p_cuDeviceGet     dq 0
g_p_cuDeviceGetName dq 0
g_p_cuDeviceGetAttr dq 0
g_p_cuCtxCreate     dq 0
g_p_cuModuleLoadEx  dq 0
g_p_cuModuleGetFn   dq 0
g_p_cuMemAlloc      dq 0
g_p_cuMemcpyHtoD    dq 0
g_p_cuMemcpyDtoH    dq 0
g_p_cuMemHostAlloc  dq 0
g_p_cuLaunch        dq 0
g_p_cuSync          dq 0
g_p_cuMemset        dq 0
g_p_cuFree          dq 0
g_gpu_tput          dq 0

s_nvcuda    db 'nvcuda.dll',0
s_cuInit    db 'cuInit',0
s_cuDeviceGet db 'cuDeviceGet',0
s_cuDeviceGetName db 'cuDeviceGetName',0
s_cuDeviceGetAttr db 'cuDeviceGetAttribute',0
s_cuCtxCreate db 'cuCtxCreate_v2',0
s_cuModuleLoadEx db 'cuModuleLoadDataEx',0
s_cuModuleGetFn db 'cuModuleGetFunction',0
s_cuMemAlloc db 'cuMemAlloc_v2',0
s_cuMemcpyHtoD db 'cuMemcpyHtoD_v2',0
s_cuMemcpyDtoH db 'cuMemcpyDtoH_v2',0
s_cuMemHostAlloc db 'cuMemHostAlloc',0
s_cuLaunch db 'cuLaunchKernel',0
s_cuSync    db 'cuCtxSynchronize',0
s_cuMemset  db 'cuMemsetD8_v2',0
s_cuFree    db 'cuMemFree_v2',0

s_ng_sum    db 'k_sum',0
s_ng_sum1   db 'k_sum1',0
s_ng_add    db 'k_add',0
s_ng_mul    db 'k_mul',0
s_ng_axpy   db 'k_axpy',0
s_ng_fsum   db 'k_fsum',0
s_ng_fadd   db 'k_fadd',0
s_ng_fmul   db 'k_fmul',0
s_ng_faxpy  db 'k_faxpy',0

s_gpu_head  db '  GPU core (nvcuda driver API, PTX JIT)',13,10,0
s_gpu_none  db '  GPU core: unavailable -- the AVX2 batch core stood in',13,10,0
s_gpu_dev   db '  GPU device: ',0
s_gpu_cc    db '  compute capability',0
s_gpu_dot   db '.',0
s_gpu_sm    db '  streaming multiprocessors',0
s_gpu_up    db '  uploaded (bytes)',0
s_gpu_k     db '  kernels launched',0
s_gpu_dn    db '  downloaded (bytes)',0
s_gpu_tup   db '  upload wall (us)',0
s_gpu_tk    db '  kernel wall (us)',0
s_gpu_tdn   db '  download wall (us)',0
s_gpu_tput  db '  device-only throughput (GB/s)',0
s_gpu_err   db '  GPU bring-up failed',0
s_gpu_step  db '  bring-up stage reached',0


;=====================================================================
;  The PTX text
;
;  A static string, not generated. The grid is what generates code in
;  this project; the GPU kernels are a fixed, small, hot set. Emitting
;  them from the grid would buy nothing and cost a templating layer.
;
;  Three shapes:
;
;   * reductions go through a grid-stride loop into 256 partial sums,
;     then a second kernel folds those in one block. Two launches, no
;     atomics, and deterministic: the partial-sum order is pinned by
;     thread id, so the same input gives the same bits every run.
;   * elementwise kernels run one flat index per element, grid sized so
;     the whole array is covered in one launch.
;   * every kernel guards idx < n itself. Language arrays wrap at a
;     power of two; a GPU buffer is sized exactly, so running off the
;     end is a real fault rather than a wrap.
;
;  Two PTX details cost a debugging round each and are worth recording:
;   - predicates need their own declaration (.reg .pred), they are not
;     part of .reg .b32;
;   - .reg .u32 %r<8> declares eight registers r0..r7, so using %r8 in
;     that block is an "unknown symbol" error, not an allocation.
;=====================================================================
g_gpu_ptx:
        db '.version 7.8',10
        db '.target sm_86',10
        db '.address_size 64',10
        db 10
        ; ------------- k_sum: grid-stride i64 partial sums ------------
        db '.visible .entry k_sum(',10
        db '  .param .u64 p_in,',10
        db '  .param .u64 p_out,',10
        db '  .param .u64 p_n',10
        db ')',10
        db '{',10
        db '  .reg .pred %p<4>;',10
        db '  .reg .u32 %r<16>;',10
        db '  .reg .u64 %rd<16>;',10
        db '  ld.param.u64 %rd1, [p_in];',10
        db '  ld.param.u64 %rd2, [p_out];',10
        db '  ld.param.u64 %rd3, [p_n];',10
        db '  mov.u32 %r1, %tid.x;',10
        db '  mov.u32 %r2, %ctaid.x;',10
        db '  mov.u32 %r3, %ntid.x;',10
        db '  mad.lo.u32 %r4, %r2, %r3, %r1;',10
        db '  mov.u32 %r5, %nctaid.x;',10
        db '  mul.lo.u32 %r6, %r5, %r3;',10
        db '  mov.u64 %rd4, 0;',10
        db '  mov.u32 %r7, %r4;',10
        db '  cvt.u64.u32 %rd5, %r4;',10
        db '  setp.ge.u64 %p1, %rd5, %rd3;',10
        db '  @%p1 bra SUMDONE;',10
        db 'SUMLOOP:',10
        db '  mul.wide.u32 %rd6, %r4, 8;',10
        db '  add.u64 %rd6, %rd1, %rd6;',10
        db '  ld.global.u64 %rd7, [%rd6];',10
        db '  add.u64 %rd4, %rd4, %rd7;',10
        db '  add.u32 %r4, %r4, %r6;',10
        db '  cvt.u64.u32 %rd5, %r4;',10
        db '  setp.lt.u64 %p1, %rd5, %rd3;',10
        db '  @%p1 bra SUMLOOP;',10
        db 'SUMDONE:',10
        db '  mul.wide.u32 %rd7, %r7, 8;',10
        db '  add.u64 %rd7, %rd2, %rd7;',10
        db '  st.global.u64 [%rd7], %rd4;',10
        db '  ret;',10
        db '}',10
        db 10
        ; ------------- k_sum1: fold the partials on one block ---------
        ;  Every thread of the single block owns a stripe of the partial
        ;  array. The first version wrote only tid 0's stripe to memory and
        ;  silently dropped the other 255 -- the total came out roughly
        ;  1/256 of the truth. The stripe results therefore have to meet
        ;  in shared memory before anything reaches global.
        db '.visible .entry k_sum1(',10
        db '  .param .u64 p_in,',10
        db '  .param .u64 p_out,',10
        db '  .param .u64 p_n',10
        db ')',10
        db '{',10
        db '  .reg .pred %p<4>;',10
        db '  .reg .u32 %r<16>;',10
        db '  .reg .u64 %rd<20>;',10
        db '  .shared .align 8 .b8 sbuf[2048];',10
        db '  ld.param.u64 %rd1, [p_in];',10
        db '  ld.param.u64 %rd2, [p_out];',10
        db '  ld.param.u64 %rd3, [p_n];',10
        db '  mov.u32 %r1, %tid.x;',10
        db '  mov.u64 %rd4, 0;',10
        db 'FOLDLOOP:',10
        db '  cvt.u64.u32 %rd5, %r1;',10
        db '  setp.ge.u64 %p1, %rd5, %rd3;',10
        db '  @%p1 bra FOLDDONE;',10
        db '  mul.wide.u32 %rd6, %r1, 8;',10
        db '  add.u64 %rd6, %rd1, %rd6;',10
        db '  ld.global.u64 %rd7, [%rd6];',10
        db '  add.u64 %rd4, %rd4, %rd7;',10
        db '  add.u32 %r1, %r1, 256;',10
        db '  bra FOLDLOOP;',10
        db 'FOLDDONE:',10
        db '  mov.u64 %rd12, sbuf;',10
        db '  mov.u32 %r2, %tid.x;',10
        db '  mul.wide.u32 %rd13, %r2, 8;',10
        db '  add.u64 %rd14, %rd12, %rd13;',10
        db '  st.shared.u64 [%rd14], %rd4;',10
        db '  bar.sync 0;',10
        db '  setp.ne.u32 %p1, %r2, 0;',10
        db '  @%p1 bra FOLDEXIT;',10
        db '  mov.u64 %rd9, 0;',10
        db '  mov.u32 %r3, 0;',10
        db 'REDLOOP:',10
        db '  setp.ge.u32 %p1, %r3, 256;',10
        db '  @%p1 bra REDDONE;',10
        db '  mul.wide.u32 %rd15, %r3, 8;',10
        db '  add.u64 %rd16, %rd12, %rd15;',10
        db '  ld.shared.u64 %rd11, [%rd16];',10
        db '  add.u64 %rd9, %rd9, %rd11;',10
        db '  add.u32 %r3, %r3, 1;',10
        db '  bra REDLOOP;',10
        db 'REDDONE:',10
        db '  st.global.u64 [%rd2], %rd9;',10
        db 'FOLDEXIT:',10
        db '  ret;',10
        db '}',10
        db 10
        ; ------------- k_add: c = a + b (i64) ------------------------
        db '.visible .entry k_add(',10
        db '  .param .u64 p_c,',10
        db '  .param .u64 p_a,',10
        db '  .param .u64 p_b,',10
        db '  .param .u64 p_n',10
        db ')',10
        db '{',10
        db '  .reg .pred %p<4>;',10
        db '  .reg .u32 %r<8>;',10
        db '  .reg .u64 %rd<12>;',10
        db '  ld.param.u64 %rd1, [p_c];',10
        db '  ld.param.u64 %rd2, [p_a];',10
        db '  ld.param.u64 %rd3, [p_b];',10
        db '  ld.param.u64 %rd4, [p_n];',10
        db '  mov.u32 %r1, %tid.x;',10
        db '  mov.u32 %r2, %ctaid.x;',10
        db '  mov.u32 %r3, %ntid.x;',10
        db '  mad.lo.u32 %r4, %r2, %r3, %r1;',10
        db '  mov.u32 %r5, %nctaid.x;',10
        db '  mul.lo.u32 %r6, %r5, %r3;',10
        db '  cvt.u64.u32 %rd5, %r4;',10
        db '  setp.ge.u64 %p1, %rd5, %rd4;',10
        db '  @%p1 bra ADDDONE;',10
        db 'ADDLOOP:',10
        db '  mul.wide.u32 %rd6, %r4, 8;',10
        db '  add.u64 %rd7, %rd2, %rd6;',10
        db '  ld.global.u64 %rd8, [%rd7];',10
        db '  add.u64 %rd7, %rd3, %rd6;',10
        db '  ld.global.u64 %rd9, [%rd7];',10
        db '  add.u64 %rd8, %rd8, %rd9;',10
        db '  add.u64 %rd7, %rd1, %rd6;',10
        db '  st.global.u64 [%rd7], %rd8;',10
        db '  add.u32 %r4, %r4, %r6;',10
        db '  cvt.u64.u32 %rd5, %r4;',10
        db '  setp.lt.u64 %p1, %rd5, %rd4;',10
        db '  @%p1 bra ADDLOOP;',10
        db 'ADDDONE:',10
        db '  ret;',10
        db '}',10
        db 10
        ; ------------- k_mul: c = a * b (i64, low 64 bits) -----------
        db '.visible .entry k_mul(',10
        db '  .param .u64 p_c,',10
        db '  .param .u64 p_a,',10
        db '  .param .u64 p_b,',10
        db '  .param .u64 p_n',10
        db ')',10
        db '{',10
        db '  .reg .pred %p<4>;',10
        db '  .reg .u32 %r<8>;',10
        db '  .reg .u64 %rd<12>;',10
        db '  ld.param.u64 %rd1, [p_c];',10
        db '  ld.param.u64 %rd2, [p_a];',10
        db '  ld.param.u64 %rd3, [p_b];',10
        db '  ld.param.u64 %rd4, [p_n];',10
        db '  mov.u32 %r1, %tid.x;',10
        db '  mov.u32 %r2, %ctaid.x;',10
        db '  mov.u32 %r3, %ntid.x;',10
        db '  mad.lo.u32 %r4, %r2, %r3, %r1;',10
        db '  mov.u32 %r5, %nctaid.x;',10
        db '  mul.lo.u32 %r6, %r5, %r3;',10
        db '  cvt.u64.u32 %rd5, %r4;',10
        db '  setp.ge.u64 %p1, %rd5, %rd4;',10
        db '  @%p1 bra MULDONE;',10
        db 'MULLOOP:',10
        db '  mul.wide.u32 %rd6, %r4, 8;',10
        db '  add.u64 %rd7, %rd2, %rd6;',10
        db '  ld.global.u64 %rd8, [%rd7];',10
        db '  add.u64 %rd7, %rd3, %rd6;',10
        db '  ld.global.u64 %rd9, [%rd7];',10
        db '  mul.lo.u64 %rd8, %rd8, %rd9;',10
        db '  add.u64 %rd7, %rd1, %rd6;',10
        db '  st.global.u64 [%rd7], %rd8;',10
        db '  add.u32 %r4, %r4, %r6;',10
        db '  cvt.u64.u32 %rd5, %r4;',10
        db '  setp.lt.u64 %p1, %rd5, %rd4;',10
        db '  @%p1 bra MULLOOP;',10
        db 'MULDONE:',10
        db '  ret;',10
        db '}',10
        db 10
        ; ------------- k_axpy: c = a*k + c (i64) ---------------------
        db '.visible .entry k_axpy(',10
        db '  .param .u64 p_c,',10
        db '  .param .u64 p_a,',10
        db '  .param .u64 p_k,',10
        db '  .param .u64 p_n',10
        db ')',10
        db '{',10
        db '  .reg .pred %p<4>;',10
        db '  .reg .u32 %r<8>;',10
        db '  .reg .u64 %rd<12>;',10
        db '  ld.param.u64 %rd1, [p_c];',10
        db '  ld.param.u64 %rd2, [p_a];',10
        db '  ld.param.u64 %rd3, [p_k];',10
        db '  ld.param.u64 %rd4, [p_n];',10
        db '  mov.u32 %r1, %tid.x;',10
        db '  mov.u32 %r2, %ctaid.x;',10
        db '  mov.u32 %r3, %ntid.x;',10
        db '  mad.lo.u32 %r4, %r2, %r3, %r1;',10
        db '  mov.u32 %r5, %nctaid.x;',10
        db '  mul.lo.u32 %r6, %r5, %r3;',10
        db '  cvt.u64.u32 %rd5, %r4;',10
        db '  setp.ge.u64 %p1, %rd5, %rd4;',10
        db '  @%p1 bra AXPYDONE;',10
        db 'AXPYLOOP:',10
        db '  mul.wide.u32 %rd6, %r4, 8;',10
        db '  add.u64 %rd7, %rd2, %rd6;',10
        db '  ld.global.u64 %rd8, [%rd7];',10
        db '  mul.lo.u64 %rd8, %rd8, %rd3;',10
        db '  add.u64 %rd7, %rd1, %rd6;',10
        db '  ld.global.u64 %rd9, [%rd7];',10
        db '  add.u64 %rd8, %rd8, %rd9;',10
        db '  st.global.u64 [%rd7], %rd8;',10
        db '  add.u32 %r4, %r4, %r6;',10
        db '  cvt.u64.u32 %rd5, %r4;',10
        db '  setp.lt.u64 %p1, %rd5, %rd4;',10
        db '  @%p1 bra AXPYLOOP;',10
        db 'AXPYDONE:',10
        db '  ret;',10
        db '}',10
        db 0


section '.text' code readable executable

;=====================================================================
;  driver plumbing
;=====================================================================

; in: rcx = name.  out: rax = address or 0
v_gpu_pa:
        sub     rsp, 0x38
        mov     [rsp+0x20], rcx
        mov     rdx, rcx
        mov     rcx, [g_gpu_dll]
        call    [k_GetProcAddress]
        add     rsp, 0x38
        ret

;---------------------------------------------------------------------
;  v_gpu_init -- one-shot bring-up, safe to call repeatedly.
;  out: rax = 1 ready / 0 fallback
;---------------------------------------------------------------------
v_gpu_init:
        push    rbx
        push    rbp
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0xC8
        cmp     qword [g_gpu_try], 0
        jne     .had
        mov     qword [g_gpu_try], 1
        mov     qword [g_gpu_step], 1

        lea     rcx, [s_nvcuda]
        call    [k_LoadLibraryA]
        test    rax, rax
        jz      .fail
        mov     [g_gpu_dll], rax
        mov     qword [g_gpu_step], 2

        lea     rcx, [s_cuInit]
        call    v_gpu_pa
        mov     [g_p_cuInit], rax
        lea     rcx, [s_cuDeviceGet]
        call    v_gpu_pa
        mov     [g_p_cuDeviceGet], rax
        lea     rcx, [s_cuDeviceGetName]
        call    v_gpu_pa
        mov     [g_p_cuDeviceGetName], rax
        lea     rcx, [s_cuDeviceGetAttr]
        call    v_gpu_pa
        mov     [g_p_cuDeviceGetAttr], rax
        lea     rcx, [s_cuCtxCreate]
        call    v_gpu_pa
        mov     [g_p_cuCtxCreate], rax
        lea     rcx, [s_cuModuleLoadEx]
        call    v_gpu_pa
        mov     [g_p_cuModuleLoadEx], rax
        lea     rcx, [s_cuModuleGetFn]
        call    v_gpu_pa
        mov     [g_p_cuModuleGetFn], rax
        lea     rcx, [s_cuMemAlloc]
        call    v_gpu_pa
        mov     [g_p_cuMemAlloc], rax
        lea     rcx, [s_cuMemcpyHtoD]
        call    v_gpu_pa
        mov     [g_p_cuMemcpyHtoD], rax
        lea     rcx, [s_cuMemcpyDtoH]
        call    v_gpu_pa
        mov     [g_p_cuMemcpyDtoH], rax
        lea     rcx, [s_cuMemHostAlloc]
        call    v_gpu_pa
        mov     [g_p_cuMemHostAlloc], rax
        lea     rcx, [s_cuLaunch]
        call    v_gpu_pa
        mov     [g_p_cuLaunch], rax
        lea     rcx, [s_cuSync]
        call    v_gpu_pa
        mov     [g_p_cuSync], rax
        lea     rcx, [s_cuMemset]
        call    v_gpu_pa
        mov     [g_p_cuMemset], rax
        lea     rcx, [s_cuFree]
        call    v_gpu_pa
        mov     [g_p_cuFree], rax

        mov     qword [g_gpu_step], 3
        cmp     qword [g_p_cuInit], 0
        je      .fail
        cmp     qword [g_p_cuModuleLoadEx], 0
        je      .fail
        cmp     qword [g_p_cuLaunch], 0
        je      .fail
        cmp     qword [g_p_cuCtxCreate], 0
        je      .fail
        cmp     qword [g_p_cuMemAlloc], 0
        je      .fail
        cmp     qword [g_p_cuMemcpyHtoD], 0
        je      .fail
        cmp     qword [g_p_cuSync], 0
        je      .fail

        mov     qword [g_gpu_step], 4
        xor     ecx, ecx
        call    [g_p_cuInit]

        lea     rcx, [g_gpu_dev]
        xor     edx, edx
        call    [g_p_cuDeviceGet]

        lea     rcx, [g_gpu_name]
        mov     edx, 128
        mov     r8, [g_gpu_dev]
        call    [g_p_cuDeviceGetName]

        lea     rcx, [rsp+0x20]
        mov     edx, 75
        mov     r8, [g_gpu_dev]
        call    [g_p_cuDeviceGetAttr]
        lea     rcx, [rsp+0x24]
        mov     edx, 76
        mov     r8, [g_gpu_dev]
        call    [g_p_cuDeviceGetAttr]
        mov     eax, [rsp+0x20]
        imul    eax, eax, 100
        add     eax, [rsp+0x24]
        mov     [g_gpu_cc], rax
        lea     rcx, [rsp+0x20]
        mov     edx, 16
        mov     r8, [g_gpu_dev]
        call    [g_p_cuDeviceGetAttr]
        mov     eax, [rsp+0x20]
        mov     [g_gpu_sm], rax

        mov     qword [g_gpu_step], 5
        lea     rcx, [g_gpu_ctx]
        xor     edx, edx
        mov     r8, [g_gpu_dev]
        call    [g_p_cuCtxCreate]
        test    rax, rax
        jnz     .fail

        ; cuModuleLoadDataEx(module, image, nopts, opts, vals)
        ; opts = int[] of CUjit_option, vals = void*[] of the same length.
        ; 5 = error log buffer, 6 = its size in bytes. Keeping the log is
        ; what turns a bare 218 into "line 28: Arguments mismatch".
        ; Arg5 travels in the shadow-space slot [rsp+0x20], so the two
        ; arrays must live above it.
        lea     rax, [g_gpu_errlog]
        mov     [rsp+0x60], rax
        mov     rax, 2048
        mov     [rsp+0x68], rax
        mov     dword [rsp+0x70], 5
        mov     dword [rsp+0x74], 6
        mov     qword [g_gpu_step], 6
        lea     rcx, [g_gpu_mod]
        lea     rdx, [g_gpu_ptx]
        mov     r8d, 2
        lea     r9, [rsp+0x70]
        lea     rax, [rsp+0x60]
        mov     [rsp+0x20], rax
        call    [g_p_cuModuleLoadEx]
        test    rax, rax
        jnz     .fail

        mov     qword [g_gpu_step], 7
        lea     rcx, [s_ng_sum]
        call    v_gpu_getfn
        mov     [g_gpu_gsum], rax
        lea     rcx, [s_ng_sum1]
        call    v_gpu_getfn
        mov     [g_gpu_sum], rax
        lea     rcx, [s_ng_add]
        call    v_gpu_getfn
        mov     [g_gpu_add], rax
        lea     rcx, [s_ng_mul]
        call    v_gpu_getfn
        mov     [g_gpu_mul], rax
        lea     rcx, [s_ng_axpy]
        call    v_gpu_getfn
        mov     [g_gpu_axpy], rax

        mov     rcx, 524288
        call    v_gpu_alloc_dev
        test    rax, rax
        jz      .fail
        mov     [g_gpu_scr], rax

        mov     rcx, 4096
        call    v_gpu_alloc_dev
        test    rax, rax
        jz      .fail
        mov     [g_gpu_ret], rax

        ; ---- pinned staging buffer ----
        ; cuMemcpyHtoD out of ordinary pageable memory makes the driver
        ; stage every transfer through its own bounce buffer: measured
        ; 5.9 GB/s, and far worse on this machine (8 MB took 33 ms, i.e.
        ; 0.25 GB/s). Copying into a pinned buffer first and DMA-ing out
        ; of it is what reaches the 12.8 GB/s in the header. The extra
        ; memcpy is cheaper than the driver's hidden one because it is
        ; a plain cached copy with no per-page pinning.
        ; cuMemHostAlloc(void **pp, size_t bytes, unsigned flags)
        lea     rcx, [rsp+0x20]
        mov     rdx, GPUHOST
        xor     r8d, r8d                ; CU_MEMHOSTALLOC_PORTABLE = 0
        call    [g_p_cuMemHostAlloc]
        test    rax, rax
        jnz     .nopin                  ; no pinned buffer: stay pageable
        mov     rax, [rsp+0x20]
        test    rax, rax
        jz      .nopin
        mov     [g_gpu_host], rax
        mov     qword [g_gpu_hostsz], GPUHOST

.nopin:
        mov     qword [g_gpu_step], 9
        mov     qword [g_gpu_ok], 1
        cmp     qword [g_gpu_bench], 0
        je      .nobench
        ; NOTE: off by default. Turning it on runs a pure-device benchmark
        ; that needs its own large device buffer; it is here so the number
        ; can be reproduced without a separate CUDA install.
        mov     rcx, 64*1024*1024
        mov     rdx, 100
        call    v_gpu_selftest
.nobench:
        mov     eax, 1
        jmp     .o
.fail:  mov     qword [g_gpu_ok], 0
        xor     eax, eax
        jmp     .o
.had:   mov     rax, [g_gpu_ok]
.o:     add     rsp, 0xC8
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbp
        pop     rbx
        ret

; in: rcx = name.  out: rax = CUfunction or 0
;  cuModuleGetFunction(CUfunction* hfunc, CUmodule hmod, const char* name)
v_gpu_getfn:
        sub     rsp, 0x28
        mov     r8, rcx
        mov     rdx, [g_gpu_mod]
        lea     rcx, [g_gpu_fn]
        call    [g_p_cuModuleGetFn]
        test    rax, rax
        jnz     .no
        mov     rax, [g_gpu_fn]
        jmp     .o
.no:    xor     eax, eax
.o:     add     rsp, 0x28
        ret

; in: rcx = bytes.  out: rax = device pointer or 0
v_gpu_alloc_dev:
        push    rbx
        sub     rsp, 0x30
        mov     rax, rcx
        add     rax, 4095
        and     rax, -4096
        mov     rbx, rax
        lea     rcx, [rsp+0x20]
        mov     rdx, rbx
        call    [g_p_cuMemAlloc]
        test    rax, rax
        jnz     .no
        mov     rax, [rsp+0x20]
        add     rsp, 0x30
        pop     rbx
        ret
.no:    xor     eax, eax
        add     rsp, 0x30
        pop     rbx
        ret

;---------------------------------------------------------------------
;  v_gpu_mirror -- upload slot rcx if the host side is dirty.
;  in : rcx = slot, rdx = host base, r8 = bytes
;  out: rax = device pointer or 0
;---------------------------------------------------------------------
v_gpu_mirror:
        push    rbx
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x40
        mov     rbx, rcx
        mov     r12, rdx
        mov     r13, r8
        cmp     rbx, GMAXA
        jae     .no
        mov     rax, r13
        add     rax, GPAD
        mov     r14, [g_gpu_dptr+rbx*8]
        test    r14, r14
        jz      .alloc
        cmp     [g_gpu_hptr+rbx*8], r12
        jne     .alloc
        cmp     [g_gpu_dcap+rbx*8], rax
        jb      .alloc
        cmp     qword [g_gpu_dirty+rbx*8], 0
        je      .have
        jmp     .copy
.alloc: mov     rcx, rax
        call    v_gpu_alloc_dev
        test    rax, rax
        jz      .no
        mov     [g_gpu_dptr+rbx*8], rax
        mov     r14, rax
        mov     rax, r13
        add     rax, GPAD
        mov     [g_gpu_dcap+rbx*8], rax
        mov     [g_gpu_hptr+rbx*8], r12
.copy:  mov     r15, 0
.up:    cmp     r15, r13
        jae     .updone
        mov     rax, r13
        sub     rax, r15
        mov     r10, [g_gpu_hostsz]
        test    r10, r10
        jnz     .chunk
        mov     rcx, r14
        add     rcx, r15
        mov     rdx, r12
        add     rdx, r15
        mov     r8, rax
        call    v_gpu_htod
        jmp     .updone
.chunk: cmp     rax, r10
        jbe     .c2
        mov     rax, r10
.c2:    mov     [rsp+0x20], rax
        mov     rcx, [g_gpu_host]
        mov     rdx, r12
        add     rdx, r15
        mov     r8, rax
        call    v_memcpy
        mov     rcx, r14
        add     rcx, r15
        mov     rdx, [g_gpu_host]
        mov     r8, [rsp+0x20]
        call    v_gpu_htod
        add     r15, [rsp+0x20]
        jmp     .up
.updone:
        mov     qword [g_gpu_dirty+rbx*8], 0
.have:  mov     rax, r14
        jmp     .o
.no:    xor     eax, eax
.o:     add     rsp, 0x40
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        ret

; in: rcx = device, rdx = host, r8 = bytes
v_gpu_htod:
        push    rbx
        push    r12
        push    r13
        sub     rsp, 0x30
        mov     rbx, rdx
        mov     r12, r8
        mov     r13, rcx
        call    v_qpc
        mov     [rsp+0x20], rax
        mov     rcx, r13
        mov     rdx, rbx
        mov     r8, r12
        call    [g_p_cuMemcpyHtoD]
        call    v_qpc
        sub     rax, [rsp+0x20]
        add     [g_gpu_tup], rax
        add     [g_gpu_nup], r12
        add     rsp, 0x30
        pop     r13
        pop     r12
        pop     rbx
        ret

; in: rcx = host, rdx = device, r8 = bytes
v_gpu_dtoh:
        push    rbx
        push    r12
        push    r13
        sub     rsp, 0x30
        mov     r13, rcx
        mov     rbx, rdx
        mov     r12, r8
        call    v_qpc
        mov     [rsp+0x20], rax
        mov     rcx, r13        ; cuMemcpyDtoH(dstHost, srcDevice, bytes)
        mov     rdx, rbx
        mov     r8, r12
        call    [g_p_cuMemcpyDtoH]
        call    v_qpc
        sub     rax, [rsp+0x20]
        add     [g_gpu_tdn], rax
        add     [g_gpu_ndn], r12
        add     rsp, 0x30
        pop     r13
        pop     r12
        pop     rbx
        ret

;---------------------------------------------------------------------
;  v_gpu_launch -- cuLaunchKernel + sync.
;  in : rcx = CUfunction, rdx = &args[0], r8 = blocks, r9 = threads
;  cuLaunchKernel(f, gridX, gridY, gridZ, blockX, blockY, blockZ,
;                 shmem, stream, kernelParams, extra)
;  args 1-4 in rcx/rdx/r8/r9, args 5-11 on the stack from [rsp+0x20],
;  which sits immediately above the 32-byte shadow space.
;---------------------------------------------------------------------
v_gpu_launch:
        push    rbx
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x70
        mov     rbx, rcx
        mov     r12, rdx
        mov     r13, r8
        mov     r14, r9
        mov     [rsp+0x20], r14        ; blockX = threads
        mov     qword [rsp+0x28], 1    ; blockY
        mov     qword [rsp+0x30], 1    ; blockZ
        mov     qword [rsp+0x38], 0    ; shmem
        mov     qword [rsp+0x40], 0    ; stream
        mov     [rsp+0x48], r12        ; kernelParams
        mov     qword [rsp+0x50], 0    ; extra
        call    v_qpc
        mov     [rsp+0x60], rax
        mov     rcx, rbx
        mov     rdx, r13
        mov     r8, 1
        mov     r9, 1
        call    [g_p_cuLaunch]
        mov     [g_gpu_rc], rax
        ; WDDM charges a full round trip per synchronise. A two-kernel
        ; reduction only needs the second one to block, so the first
        ; launch runs lazily and the sync at the end covers both.
        cmp     qword [g_gpu_lazy], 0
        jne     .nosync
        call    [g_p_cuSync]
.nosync:
        call    v_qpc
        sub     rax, [rsp+0x60]
        add     [g_gpu_tk], rax
        inc     qword [g_gpu_nk]
        mov     rax, [g_gpu_rc]
        add     rsp, 0x70
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        ret

; rep movsb eats rsi/rdi, and those two are the grid pointer and the
; program counter in the main loop. Any helper shared with the interpreter
; has to give them back.
v_memcpy:
        push    rsi
        push    rdi
        mov     rdi, rcx
        mov     rsi, rdx
        mov     rcx, r8
        rep movsb
        pop     rdi
        pop     rsi
        ret

;---------------------------------------------------------------------
;  v_gpu_report
;---------------------------------------------------------------------
v_gpu_report:
        push    rbx
        sub     rsp, 0x30
        cmp     qword [g_gpu_try], 0
        je      .o
        cmp     qword [g_gpu_ok], 0
        jne     .live
        lea     rcx, [s_gpu_none]
        call    v_puts
        lea     rcx, [s_gpu_step]
        mov     rdx, [g_gpu_step]
        call    v_kv
        lea     rcx, [g_gpu_errlog]
        cmp     byte [rcx], 0
        je      .o
        call    v_puts
        jmp     .o
.live:  lea     rcx, [s_gpu_head]
        call    v_puts
        lea     rcx, [s_gpu_dev]
        call    v_puts
        lea     rcx, [g_gpu_name]
        call    v_puts
        lea     rcx, [s_nl]
        call    v_puts
        lea     rcx, [s_gpu_cc]
        call    v_puts
        lea     rcx, [s_colon]
        call    v_puts
        mov     rax, [g_gpu_cc]
        xor     edx, edx
        mov     r8, 100
        div     r8
        mov     [rsp+0x20], rdx
        mov     rcx, rax
        call    v_u64
        lea     rcx, [s_gpu_dot]
        call    v_puts
        mov     rcx, [rsp+0x20]
        call    v_u64
        lea     rcx, [s_nl]
        call    v_puts
        lea     rcx, [s_gpu_sm]
        mov     rdx, [g_gpu_sm]
        call    v_kv
        lea     rcx, [s_gpu_up]
        mov     rdx, [g_gpu_nup]
        call    v_kv
        lea     rcx, [s_gpu_k]
        mov     rdx, [g_gpu_nk]
        call    v_kv
        lea     rcx, [s_gpu_dn]
        mov     rdx, [g_gpu_ndn]
        call    v_kv
        lea     rcx, [s_gpu_tup]
        mov     rdx, [g_gpu_tup]
        call    v_kv
        lea     rcx, [s_gpu_tk]
        mov     rdx, [g_gpu_tk]
        call    v_kv
        lea     rcx, [s_gpu_tdn]
        mov     rdx, [g_gpu_tdn]
        call    v_kv
        cmp     qword [g_gpu_tput], 0
        je      .notp
        lea     rcx, [s_gpu_tput]
        mov     rdx, [g_gpu_tput]
        call    v_kv
.notp:
.o:     add     rsp, 0x30
        pop     rbx
        ret

;---------------------------------------------------------------------
;  v_gpu_sum -- i64 reduction over a resident mirror.
;  in : rcx = slot, rdx = host base, r8 = element count
;  out: rax = sum, rdx = 1 when the GPU did the work, 0 when it stood down
;---------------------------------------------------------------------
v_gpu_sum:
        push    rbx
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x60
        mov     rbx, rcx
        mov     r12, rdx
        mov     r13, r8
        test    r13, r13
        jz      .zero
        mov     r8, r13
        shl     r8, 3
        mov     rcx, rbx
        mov     rdx, r12
        call    v_gpu_mirror
        test    rax, rax
        jz      .zero
        mov     r14, rax

        mov     r15, 256
        mov     rax, r13
        add     rax, r15
        dec     rax
        xor     edx, edx
        div     r15
        cmp     rax, 256
        jbe     .nb
        mov     rax, 256
.nb:    mov     [rsp+0x20], rax
        mov     [rsp+0x30], r14
        mov     rax, [g_gpu_scr]
        mov     [rsp+0x38], rax
        mov     [rsp+0x40], r13
        lea     rax, [rsp+0x30]
        mov     [rsp+0x48], rax
        lea     rax, [rsp+0x38]
        mov     [rsp+0x50], rax
        lea     rax, [rsp+0x40]
        mov     [rsp+0x58], rax
        mov     rcx, [g_gpu_gsum]
        lea     rdx, [rsp+0x48]
        mov     r8, [rsp+0x20]
        mov     r9, r15
        mov     qword [g_gpu_lazy], 1
        call    v_gpu_launch
        mov     qword [g_gpu_lazy], 0

        mov     rax, [g_gpu_scr]
        mov     [rsp+0x30], rax
        mov     rax, [g_gpu_ret]
        mov     [rsp+0x38], rax
        mov     rax, [rsp+0x20]
        shl     rax, 8          ; blocks * 256 = partials written by stage 1
        mov     [rsp+0x40], rax
        mov     rax, [rsp+0x20]
        lea     rax, [rsp+0x30]
        mov     [rsp+0x48], rax
        lea     rax, [rsp+0x38]
        mov     [rsp+0x50], rax
        lea     rax, [rsp+0x40]
        mov     [rsp+0x58], rax
        mov     rcx, [g_gpu_sum]
        lea     rdx, [rsp+0x48]
        mov     r8d, 1
        mov     r9d, 256
        call    v_gpu_launch

        lea     rcx, [rsp+0x30]
        mov     rdx, [g_gpu_ret]
        mov     r8d, 8
        call    v_gpu_dtoh

        mov     rax, [rsp+0x30]
        mov     edx, 1
        jmp     .o
.zero:  xor     eax, eax
        xor     edx, edx
.o:     add     rsp, 0x60
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        ret

;---------------------------------------------------------------------
;  k_gsum -- the batch-core entry point for BK_GSUM.
;
;  Same contract as every other AVX2 kernel (see the header comment in
;  vylog_simd.asm): rdx = descriptor, r8 = scratch base, rax = result.
;  The difference is where the work happens: this one hands the array to
;  the GPU and only comes back with a scalar.
;
;  Slot numbering: a descriptor base is a *word* index into scratch, so
;  the GPU mirror slot is derived from it modulo GMAXA. Two arrays that
;  happen to collide mod 16 would evict each other, which costs a
;  re-upload but is never wrong.
;---------------------------------------------------------------------
; D_A/D_N already come from vylog_simd.asm; redefining them here would
; be a duplicate-symbol error once build.py concatenates the parts.
k_gsum:
        push    rbx
        push    rbp
        push    r12
        sub     rsp, 0x20
        mov     rbp, r8
        mov     rbx, rdx
        mov     r12, [rbx+D_N]
        test    r12, r12
        jz      .fallback
        call    v_gpu_init
        test    rax, rax
        jz      .fallback
        mov     rcx, r12
        shl     rcx, 3
        cmp     rcx, 4*1024*1024
        jb      .fallback
        ; Below 4 MB the round trip costs more than the reduction itself;
        ; that crossover was measured, not guessed (see the bench notes).
        mov     rcx, [rbx+D_A]
        and     rcx, GMAXA-1
        mov     rdx, [rbx+D_A]
        lea     rdx, [rbp+rdx*8]
        mov     r8, r12
        call    v_gpu_sum
        test    rdx, rdx
        jz      .fallback
        jmp     .o
.fallback:
        mov     rdx, rbx
        mov     r8, rbp
        call    k_sum64
.o:     add     rsp, 0x20
        pop     r12
        pop     rbp
        pop     rbx
        ret

;---------------------------------------------------------------------
;  v_gpu_selftest -- how fast is the device alone?
;
;  Every number in the table above includes a host syringe: the upload
;  happens once, but a reduction still needs one scalar downloaded and,
;  more importantly, one WDDM round trip per launch. At the sizes this
;  language can address (SCRATCH_W caps an array at 8 MB) that round
;  trip dominates and the GPU loses to AVX2 for reasons that have
;  nothing to do with the device.
;
;  So this routine measures the device with no host traffic in the loop:
;  fill device memory once, then launch the reduction K times back to
;  back and only collect the answer at the end. K launches are enqueued
;  and one synchronise covers all of them, which is the shape a real
;  workload would have if the array stayed resident.
;
;  in: rcx = element count, rdx = repeats
;  prints one kv line: bytes moved inside the GPU / elapsed -> GB/s
;---------------------------------------------------------------------
v_gpu_selftest:
        push    rbx
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 0x90
        mov     r12, rcx
        mov     r13, rdx
        test    r12, r12
        jz      .o
        test    r13, r13
        jz      .o
        call    v_gpu_init
        test    rax, rax
        jz      .o

        mov     rbx, r12
        shl     rbx, 3          ; bytes

        mov     rcx, rbx
        call    v_gpu_alloc_dev
        test    rax, rax
        jz      .o
        mov     r14, rax
        mov     rcx, r14
        xor     edx, edx
        mov     r8, rbx
        call    [g_p_cuMemset]

        mov     r15, 256
        mov     rax, r12
        add     rax, r15
        dec     rax
        xor     edx, edx
        div     r15
        cmp     rax, 256
        jbe     .nb
        mov     rax, 256
.nb:    mov     [rsp+0x60], rax    ; blocks

        ; kernel arg values live in three consecutive qwords
        mov     [rsp+0x20], r14         ; p_in
        mov     rax, [g_gpu_scr]
        mov     [rsp+0x28], rax         ; p_out
        mov     [rsp+0x30], r12         ; p_n
        ; kernelParams = &those three
        lea     rax, [rsp+0x20]
        mov     [rsp+0x40], rax
        lea     rax, [rsp+0x28]
        mov     [rsp+0x48], rax
        lea     rax, [rsp+0x30]
        mov     [rsp+0x50], rax

        call    v_qpc
        mov     [rsp+0x68], rax
        mov     qword [rsp+0x70], 0
.kloop:
        mov     rcx, [g_gpu_gsum]
        lea     rdx, [rsp+0x40]
        mov     r8, [rsp+0x60]
        mov     r9, r15
        mov     qword [g_gpu_lazy], 1
        call    v_gpu_launch
        inc     qword [rsp+0x70]
        mov     rax, [rsp+0x70]
        cmp     rax, r13
        jb      .kloop
        mov     qword [g_gpu_lazy], 0

        call    [g_p_cuSync]
        call    v_qpc
        sub     rax, [rsp+0x68]
        mov     r10, rax

        mov     rcx, r14
        call    [g_p_cuFree]

        ; bytes * repeats, in GB/s: value = bytes*reps*freq/elapsed / 2^30
        mov     rax, rbx
        imul    rax, r13
        mov     rcx, [g_qpcf]
        imul    rax, rcx
        test    r10, r10
        jz      .o
        xor     edx, edx
        div     r10
        shr     rax, 30
        mov     [g_gpu_tput], rax
.o:     add     rsp, 0x90
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        ret
