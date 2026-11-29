    .intel_syntax noprefix
    .text
    .globl k_vylog6          # 逐条照抄 Vylog 对 6 标量生成的形状
k_vylog6:
    push rbx
    push rbp
    push r12
    push r13
    mov  rbx, rcx
    xor  r13, r13            # i
    mov  r8, 1               # a
    mov  r9, 2               # b
    mov  r10, 3              # c
    mov  r11, 4              # d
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
    add  r13, 1
    jmp  1b
9:  mov  rax, r8
    add  rax, r9
    add  rax, r10
    add  rax, r11
    pop  r13
    pop  r12
    pop  rbp
    pop  rbx
    ret
    .globl k_gcc6
k_gcc6:
    push rbx
    push rbp
    push r12
    push r13
    mov  rbx, rcx
    xor  r13, r13
    mov  r8, 1
    mov  r9, 2
    mov  r10, 3
    mov  r11, 4
1:  cmp  r13, rbx
    jae  9f
    imul r8, r8, 1664525
    imul r9, r9, 1664525
    imul r10, r10, 1664525
    imul r11, r11, 1664525
    add  r8, 1013904223
    add  r9, 1013904223
    add  r10, 1013904223
    add  r11, 1013904223
    add  r13, 1
    jmp  1b
9:  mov  rax, r8
    add  rax, r9
    add  rax, r10
    add  rax, r11
    pop  r13
    pop  r12
    pop  rbp
    pop  rbx
    ret
