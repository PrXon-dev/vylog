    .intel_syntax noprefix
    .text

# ---- v1: 逐条照抄 Vylog JIT 的 biz 内层循环（含块内步数 lea）----
    .globl b_v1
b_v1:
    push rbx
    push rbp
    push r13
    mov  rbx, rcx
    xor  r13, r13
    xor  r10, r10
    xor  r9,  r9
1:  cmp  r13, rbx
    jae  9f
    imul r11, r13, 37
    add  r11, 11
    mov  rbp, r11
    mov  r8,  r11
    mov  ecx, 0x51eb851f
    imul rcx, rbp
    shr  rcx, 0x25
    imul rcx, rcx, 100
    sub  rbp, rcx
    lea  r9, [r9+8]
    cmp  rbp, 20
    jae  2f
    imul rax, rbp, 3
    add  r10, rax
    lea  r9, [r9+1]
2:  lea  r9, [r9+2]
    cmp  rbp, 50
    jae  3f
    lea  r10, [r10+rbp*2]
    lea  r9, [r9+1]
3:  lea  r9, [r9+2]
    cmp  rbp, 80
    jae  4f
    add  r10, rbp
    lea  r9, [r9+1]
4:  lea  r9, [r9+2]
    cmp  rbp, 90
    jle  5f
    add  r10, 5
    lea  r9, [r9+1]
5:  add  r10, 7
    add  r13, 1
    lea  r9, [r9+3]
    jmp  1b
9:  mov  rax, r10
    pop  r13
    pop  rbp
    pop  rbx
    ret

# ---- v2: 同 v1，但去掉所有步数 lea ----
    .globl b_v2
b_v2:
    push rbx
    push rbp
    push r13
    mov  rbx, rcx
    xor  r13, r13
    xor  r10, r10
1:  cmp  r13, rbx
    jae  9f
    imul r11, r13, 37
    add  r11, 11
    mov  rbp, r11
    mov  r8,  r11
    mov  ecx, 0x51eb851f
    imul rcx, rbp
    shr  rcx, 0x25
    imul rcx, rcx, 100
    sub  rbp, rcx
    cmp  rbp, 20
    jae  2f
    imul rax, rbp, 3
    add  r10, rax
2:  cmp  rbp, 50
    jae  3f
    lea  r10, [r10+rbp*2]
3:  cmp  rbp, 80
    jae  4f
    add  r10, rbp
4:  cmp  rbp, 90
    jle  5f
    add  r10, 5
5:  add  r10, 7
    add  r13, 1
    jmp  1b
9:  mov  rax, r10
    pop  r13
    pop  rbp
    pop  rbx
    ret

# ---- v3: v1 + 增量强度削减（i*37+11 -> 累加 37），保留步数 lea ----
    .globl b_v3
b_v3:
    push rbx
    push rbp
    push r13
    mov  rbx, rcx
    xor  r13, r13
    xor  r10, r10
    xor  r9,  r9
    mov  r11, 11
1:  cmp  r13, rbx
    jae  9f
    mov  rbp, r11
    mov  r8,  r11
    mov  ecx, 0x51eb851f
    imul rcx, rbp
    shr  rcx, 0x25
    imul rcx, rcx, 100
    sub  rbp, rcx
    lea  r9, [r9+8]
    cmp  rbp, 20
    jae  2f
    imul rax, rbp, 3
    add  r10, rax
    lea  r9, [r9+1]
2:  lea  r9, [r9+2]
    cmp  rbp, 50
    jae  3f
    lea  r10, [r10+rbp*2]
    lea  r9, [r9+1]
3:  lea  r9, [r9+2]
    cmp  rbp, 80
    jae  4f
    add  r10, rbp
    lea  r9, [r9+1]
4:  lea  r9, [r9+2]
    cmp  rbp, 90
    jle  5f
    add  r10, 5
    lea  r9, [r9+1]
5:  add  r10, 7
    add  r13, 1
    lea  r9, [r9+3]
    add  r11, 37
    jmp  1b
9:  mov  rax, r10
    pop  r13
    pop  rbp
    pop  rbx
    ret

# ---- v4: v2 + 增量强度削减（无步数 lea）----
    .globl b_v4
b_v4:
    push rbx
    push rbp
    push r13
    mov  rbx, rcx
    xor  r13, r13
    xor  r10, r10
    mov  r11, 11
1:  cmp  r13, rbx
    jae  9f
    mov  rbp, r11
    mov  r8,  r11
    mov  ecx, 0x51eb851f
    imul rcx, rbp
    shr  rcx, 0x25
    imul rcx, rcx, 100
    sub  rbp, rcx
    cmp  rbp, 20
    jae  2f
    imul rax, rbp, 3
    add  r10, rax
2:  cmp  rbp, 50
    jae  3f
    lea  r10, [r10+rbp*2]
3:  cmp  rbp, 80
    jae  4f
    add  r10, rbp
4:  cmp  rbp, 90
    jle  5f
    add  r10, 5
5:  add  r10, 7
    add  r13, 1
    add  r11, 37
    jmp  1b
9:  mov  rax, r10
    pop  r13
    pop  rbp
    pop  rbx
    ret

# ---- v5: v2 - 两条冗余 mov（直接用 r11 当 amt）----
    .globl b_v5
b_v5:
    push rbx
    push rbp
    push r13
    mov  rbx, rcx
    xor  r13, r13
    xor  r10, r10
1:  cmp  r13, rbx
    jae  9f
    imul r11, r13, 37
    add  r11, 11
    mov  ecx, 0x51eb851f
    imul rcx, r11
    shr  rcx, 0x25
    imul rcx, rcx, 100
    sub  r11, rcx
    cmp  r11, 20
    jae  2f
    imul rax, r11, 3
    add  r10, rax
2:  cmp  r11, 50
    jae  3f
    lea  r10, [r10+r11*2]
3:  cmp  r11, 80
    jae  4f
    add  r10, r11
4:  cmp  r11, 90
    jle  5f
    add  r10, 5
5:  add  r10, 7
    add  r13, 1
    jmp  1b
9:  mov  rax, r10
    pop  r13
    pop  rbp
    pop  rbx
    ret

# ---- v6: v2 但分支按蕴含关系折叠成 4 条路径（gcc 的做法）----
    .globl b_v6
b_v6:
    push rbx
    push rbp
    push r13
    mov  rbx, rcx
    xor  r13, r13
    xor  r10, r10
1:  cmp  r13, rbx
    jae  9f
    imul r11, r13, 37
    add  r11, 11
    mov  ecx, 0x51eb851f
    imul rcx, r11
    shr  rcx, 0x25
    imul rcx, rcx, 100
    sub  r11, rcx
    cmp  r11, 20
    jae  2f
    # amt<20: 三条 <50 <80 都成立
    lea  rax, [r11+r11*2]      # amt*3
    add  r10, rax
    lea  r10, [r10+r11*2]
    add  r10, r11
    add  r10, 7
    add  r13, 1
    jmp  1b
2:  cmp  r11, 50
    jae  3f
    lea  r10, [r10+r11*2]
    add  r10, r11
    add  r10, 7
    add  r13, 1
    jmp  1b
3:  cmp  r11, 80
    jae  4f
    add  r10, r11
    add  r10, 7
    add  r13, 1
    jmp  1b
4:  cmp  r11, 90
    jle  5f
    add  r10, 5
5:  add  r10, 7
    add  r13, 1
    jmp  1b
9:  mov  rax, r10
    pop  r13
    pop  rbp
    pop  rbx
    ret

# ---- v7: v6 + 循环旋转（底部 cmp/jne，每轮 1 条分支）----
    .globl b_v7
b_v7:
    push rbx
    push rbp
    push r13
    mov  rbx, rcx
    xor  r13, r13
    xor  r10, r10
    cmp  r13, rbx
    jae  9f
1:  imul r11, r13, 37
    add  r11, 11
    mov  ecx, 0x51eb851f
    imul rcx, r11
    shr  rcx, 0x25
    imul rcx, rcx, 100
    sub  r11, rcx
    cmp  r11, 20
    jae  2f
    lea  rax, [r11+r11*2]
    add  r10, rax
    lea  r10, [r10+r11*2]
    add  r10, r11
    jmp  5f
2:  cmp  r11, 50
    jae  3f
    lea  r10, [r10+r11*2]
    add  r10, r11
    jmp  5f
3:  cmp  r11, 80
    jae  4f
    add  r10, r11
    jmp  5f
4:  cmp  r11, 90
    jle  5f
    add  r10, 5
5:  add  r10, 7
    add  r13, 1
    cmp  r13, rbx
    jb   1b
9:  mov  rax, r10
    pop  r13
    pop  rbp
    pop  rbx
    ret

# ---- v8: v2 + 循环旋转（不折叠分支，只旋转）----
    .globl b_v8
b_v8:
    push rbx
    push rbp
    push r13
    mov  rbx, rcx
    xor  r13, r13
    xor  r10, r10
    cmp  r13, rbx
    jae  9f
1:  imul r11, r13, 37
    add  r11, 11
    mov  ecx, 0x51eb851f
    imul rcx, r11
    shr  rcx, 0x25
    imul rcx, rcx, 100
    sub  r11, rcx
    cmp  r11, 20
    jae  2f
    imul rax, r11, 3
    add  r10, rax
2:  cmp  r11, 50
    jae  3f
    lea  r10, [r10+r11*2]
3:  cmp  r11, 80
    jae  4f
    add  r10, r11
4:  cmp  r11, 90
    jle  5f
    add  r10, 5
5:  add  r10, 7
    add  r13, 1
    cmp  r13, rbx
    jb   1b
9:  mov  rax, r10
    pop  r13
    pop  rbp
    pop  rbx
    ret

# ---- v9: v6 但把每条的 +7 融进 lea 位移，并把 amt*3+amt*2+amt 折成 amt*6 ----
    .globl b_v9
b_v9:
    push rbx
    push rbp
    push r13
    mov  rbx, rcx
    xor  r13, r13
    xor  r10, r10
1:  cmp  r13, rbx
    jae  9f
    imul r11, r13, 37
    add  r11, 11
    mov  ecx, 0x51eb851f
    imul rcx, r11
    shr  rcx, 0x25
    imul rcx, rcx, 100
    sub  r11, rcx
    cmp  r11, 20
    jae  2f
    lea  rax, [r11+r11*2]        # amt*3
    lea  r10, [r10+rax*2+7]      # + amt*6 + 7
    add  r13, 1
    jmp  1b
2:  cmp  r11, 50
    jae  3f
    lea  rax, [r11+r11*2]        # amt*3
    lea  r10, [r10+rax+7]
    add  r13, 1
    jmp  1b
3:  cmp  r11, 80
    jae  4f
    lea  r10, [r10+r11+7]
    add  r13, 1
    jmp  1b
4:  cmp  r11, 90
    jle  5f
    add  r10, 12
    add  r13, 1
    jmp  1b
5:  lea  r10, [r10+7]
    add  r13, 1
    jmp  1b
9:  mov  rax, r10
    pop  r13
    pop  rbp
    pop  rbx
    ret

# ---- v10: v5 + 只跳过冗余比较（不合并加数）----
    .globl b_v10
b_v10:
    push rbx
    push rbp
    push r13
    mov  rbx, rcx
    xor  r13, r13
    xor  r10, r10
1:  cmp  r13, rbx
    jae  9f
    imul r11, r13, 37
    add  r11, 11
    mov  ecx, 0x51eb851f
    imul rcx, r11
    shr  rcx, 0x25
    imul rcx, rcx, 100
    sub  r11, rcx
    cmp  r11, 20
    jae  2f
    imul rax, r11, 3
    add  r10, rax
    lea  r10, [r10+r11*2]
    add  r10, r11
    add  r10, 7
    add  r13, 1
    jmp  1b
2:  cmp  r11, 50
    jae  3f
    lea  r10, [r10+r11*2]
    add  r10, r11
    add  r10, 7
    add  r13, 1
    jmp  1b
3:  cmp  r11, 80
    jae  4f
    add  r10, r11
    add  r10, 7
    add  r13, 1
    jmp  1b
4:  cmp  r11, 90
    jle  5f
    add  r10, 5
5:  add  r10, 7
    add  r13, 1
    jmp  1b
9:  mov  rax, r10
    pop  r13
    pop  rbp
    pop  rbx
    ret

# ---- v11: v5 但把取模魔数提出循环（gcc 的做法）----
    .globl b_v11
b_v11:
    push rbx
    push rbp
    push r12
    push r13
    mov  rbx, rcx
    xor  r13, r13
    xor  r10, r10
    mov  r12d, 0x51eb851f
1:  cmp  r13, rbx
    jae  9f
    imul r11, r13, 37
    add  r11, 11
    imul rcx, r11, 1
    mov  rcx, r12
    imul rcx, r11
    shr  rcx, 0x25
    imul rcx, rcx, 100
    sub  r11, rcx
    cmp  r11, 20
    jae  2f
    imul rax, r11, 3
    add  r10, rax
2:  cmp  r11, 50
    jae  3f
    lea  r10, [r10+r11*2]
3:  cmp  r11, 80
    jae  4f
    add  r10, r11
4:  cmp  r11, 90
    jle  5f
    add  r10, 5
5:  add  r10, 7
    add  r13, 1
    jmp  1b
9:  mov  rax, r10
    pop  r13
    pop  r12
    pop  rbp
    pop  rbx
    ret
