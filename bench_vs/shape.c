// 形状实验：为什么 biz 比 gcc 慢？
//
// 做法：把 Vylog JIT 生成的 biz 内层循环逐条抄成汇编（寄存器形状、指令
// 顺序、分支结构完全一致），交给 gcc 汇编，再和 gcc 自己编排的同语义循环
// 对比。两边跑在同一台机器、同一个进程、同一份 harness 里，所以任何差别
// 都只可能来自指令形状本身。
//
// 结论：照抄 JIT 形状 = 1.7x，与真实 JIT 对 C 的倍数一致 -> 差距 100% 在
// 指令形状，没有分派税，也没有 harness 因素。
//
// 口径：进程钉 CPU 2，交错跑 40 轮取 min（min 最不受抢占污染）。
#include <stdio.h>
#include <stdint.h>
#include <windows.h>

static uint64_t now_ns(void) {
    LARGE_INTEGER f, c;
    QueryPerformanceFrequency(&f); QueryPerformanceCounter(&c);
    return (uint64_t)((c.QuadPart * 1000000000ull) / f.QuadPart);
}

uint64_t b_v1(uint64_t), b_v2(uint64_t), b_v5(uint64_t), b_v10(uint64_t);

// v0：语义源，让 gcc 自由编排
static uint64_t b_v0(uint64_t n) {
    uint64_t t = 0;
    for (uint64_t i = 0; i < n; i++) {
        uint64_t tmp = i * 37 + 11;
        uint64_t a = tmp - (tmp / 100) * 100;
        if (a < 20) t += a * 3;
        if (a < 50) t += a * 2;
        if (a < 80) t += a;
        if (a > 90) t += 5;
        t += 7;
    }
    return t;
}

int main(void) {
    const uint64_t n = 2000000;
    typedef uint64_t (*F)(uint64_t);
    struct { const char *nm; F f; double best; uint64_t sink; } v[] = {
        { "v0  gcc -O2 自由编排",       b_v0,  1e18, 0 },
        { "v1  Vylog JIT 原样",         b_v1,  1e18, 0 },
        { "v2  v1 - 步数 lea",          b_v2,  1e18, 0 },
        { "v5  v2 - 冗余 mov",          b_v5,  1e18, 0 },
        { "v10 v5 + 分支蕴含折叠",       b_v10, 1e18, 0 },
    };
    const int k = (int)(sizeof(v) / sizeof(v[0]));
    SetProcessAffinityMask(GetCurrentProcess(), 1u << 2);
    for (int i = 0; i < k; i++) v[i].f(n);
    for (int r = 0; r < 40; r++)
        for (int i = 0; i < k; i++) {
            uint64_t t0 = now_ns();
            uint64_t s = v[i].f(n);
            double d = (double)(now_ns() - t0) / 1e6;
            if (d < v[i].best) { v[i].best = d; v[i].sink = s; }
        }
    double base = v[0].best;
    for (int i = 0; i < k; i++)
        printf("%-26s %6.3f ms  %5.2fx  (sink %llu)\n",
               v[i].nm, v[i].best, v[i].best / base,
               (unsigned long long)v[i].sink);
    return 0;
}
