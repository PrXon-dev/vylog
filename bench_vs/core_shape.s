    .intel_syntax noprefix
    .text

# c_v1: 照抄 Vylog JIT 的 core 内层（按格序：a=muli a, a=addi a; b... 顺序铺开）
    .globl c_v1
c_v1:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov  rbx, rcx           # n
    xor  r13, r13           # i
    mov  r8, 1              # a
    mov  r9, 2              # b
    mov  r10, 3             # c
    mov  r11, 4             # d
    mov  r12, 5             # e
    mov  r14, 6             # f
1:  cmp  r13, rbx
    jae  9f
    imul r8, r8, 1664525
    add  r8, 1013904223
    imul r9, r9, 1664525
    add  r9, 1013904223
    imul r10, r10, 1664525
    add  r10, 1013904223
    imul r11, r11, 1664525
    add  r11, 1013904223
    imul r12, r12, 1664525
    add  r12, 1013904223
    imul r14, r14, 1664525
    add  r14, 1013904223
    add  r13, 1
    jmp  1b
9:  mov  rax, r8
    add  rax, r9
    add  rax, r10
    add  rax, r11
    add  rax, r12
    add  rax, r14
    pop  r15
    pop  r14
    pop  r13
    pop  r12
    pop  rbp
    pop  rbx
    ret

# c_v2: 同样指令，但把 6 条链的 imul 全部排在前、add 全部排在后（gcc 的做法）
    .globl c_v2
c_v2:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov  rbx, rcx
    xor  r13, r13
    mov  r8, 1
    mov  r9, 2
    mov  r10, 3
    mov  r11, 4
    mov  r12, 5
    mov  r14, 6
1:  cmp  r13, rbx
    jae  9f
    imul r8, r8, 1664525
    imul r9, r9, 1664525
    imul r10, r10, 1664525
    imul r11, r11, 1664525
    imul r12, r12, 1664525
    imul r14, r14, 1664525
    add  r8, 1013904223
    add  r9, 1013904223
    add  r10, 1013904223
    add  r11, 1013904223
    add  r12, 1013904223
    add  r14, 1013904223
    add  r13, 1
    jmp  1b
9:  mov  rax, r8
    add  rax, r9
    add  rax, r10
    add  rax, r11
    add  rax, r12
    add  rax, r14
    pop  r15
    pop  r14
    pop  r13
    pop  r12
    pop  rbp
    pop  rbx
    ret

# c_v3: c1 + 真实的溢出形态（两条链走 scratch 数组：lda/muli/addi/sta）
    .globl c_v3
c_v3:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov  rbx, rcx
    xor  r13, r13
    mov  r8, 1
    mov  r9, 2
    mov  r10, 3
    mov  r11, 4
    lea  r14, [rip+scratch_buf]
1:  cmp  r13, rbx
    jae  9f
    imul r8, r8, 1664525
    add  r8, 1013904223
    imul r9, r9, 1664525
    add  r9, 1013904223
    imul r10, r10, 1664525
    add  r10, 1013904223
    imul r11, r11, 1664525
    add  r11, 1013904223
    # 链 5：走内存
    mov  rcx, 0
    mov  rax, [r14+rcx*8]
    mov  r12, rax
    imul r12, r12, 1664525
    add  r12, 1013904223
    mov  rax, r12
    mov  rcx, 0
    mov  [r14+rcx*8], rax
    # 链 6：走内存
    mov  rcx, 1
    mov  rax, [r14+rcx*8]
    mov  r12, rax
    imul r12, r12, 1664525
    add  r12, 1013904223
    mov  rax, r12
    mov  rcx, 1
    mov  [r14+rcx*8], rax
    add  r13, 1
    jmp  1b
9:  mov  rax, r8
    add  rax, r9
    add  rax, r10
    add  rax, r11
    add  rax, r12
    pop  r15
    pop  r14
    pop  r13
    pop  r12
    pop  rbp
    pop  rbx
    ret

    .bss
    .align 64
scratch_buf:
    .zero 4096
