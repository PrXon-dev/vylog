// 结构差异组的对手：C 版「把程序当数据，用 switch 解释执行」。
//
// 对齐 bench_vs/diff1.vy：
//   for round < 4 {                      <- 外层只跑 4 轮
//       cnt = 0
//       patch c0, 2, round               <- 每轮改写内核常数
//       jump c0                          <- 跳进运行期生成的内核
//   }
//   内核：c0: addi s,K ; c1: addi cnt,1 ; c2: lt cnt,n ? c0 : back
//   n = 200000，所以总步数 = 4 × 200000 × 3 ≈ 2.4M
//
// C 不能跳到运行期算出的位置，也不能改写已编译好的代码，只能把指令
// 放进数组、每步 switch 分派。这就是它在「程序即数据」上的极限。
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <windows.h>

typedef struct {
    uint64_t op, a, b, next, ttrue, tfalse;
} cell;

#define MAXC 8192
static cell g[MAXC];
static uint64_t slots[32];
static volatile uint64_t sink;

static double now_ns(void) {
    LARGE_INTEGER f, c;
    QueryPerformanceFrequency(&f);
    QueryPerformanceCounter(&c);
    return (double)c.QuadPart * 1e9 / (double)f.QuadPart;
}

// 主循环：每格取操作码、switch 分派、跳下一格。
static uint64_t walk(uint64_t pc, uint64_t budget) {
    uint64_t steps = 0;
    while (steps < budget) {
        if (pc >= MAXC) break;
        cell *c = &g[pc];
        switch (c->op) {
        case 0:  pc = c->next; break;                        // nop
        case 1:  slots[c->a] = c->b; pc = c->next; break;    // ldi
        case 4:  slots[c->a] += c->b; pc = c->next; break;   // addi
        case 8:  pc = c->next; break;                        // jmp
        case 17:                                             // lt
            pc = (slots[c->a] < slots[c->b]) ? c->ttrue : c->tfalse;
            break;
        case 12: return steps;                               // halt
        default: return steps;
        }
        steps++;
    }
    return steps;
}

// ---- diff1：4 轮 × 200000 次内循环 × 3 格 ----
static void bench_diff1(void) {
    memset(g, 0, sizeof(g));
    memset(slots, 0, sizeof(slots));
    const uint64_t n = 200000;
    // 内核放在 0..2，back 是 3
    g[0] = (cell){4, 0, 0, 1, 0, 0};       // addi s, K
    g[1] = (cell){4, 1, 1, 2, 0, 0};       // addi cnt, 1
    g[2] = (cell){17, 1, 2, 0, 0, 3};      // lt cnt,n ? c0 : back
    g[3] = (cell){12, 0, 0, 4, 0, 0};      // halt
    slots[2] = n;
    for (uint64_t round = 0; round < 4; round++) {
        slots[1] = 0;                       // cnt = 0
        g[0].b = round;                     // patch 内核常数
        walk(0, 10000000);
    }
    sink = slots[0];
    printf("diff1   C-switch   result=%llu\n", (unsigned long long)slots[0]);
}

int main(void) {
    double best = 1e18;
    for (int k = 0; k < 5; k++) {
        double t0 = now_ns();
        bench_diff1();
        double dt = now_ns() - t0;
        if (dt < best) best = dt;
    }
    printf("diff1   C-switch   %14.3f ns\n", best);
    return 0;
}
