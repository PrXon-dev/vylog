// 大用例 C 基线 · 与 bench_big/*.vy 逐字同算法
// cl /O2 big.c /Fe:big_c.exe
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <windows.h>

static volatile uint64_t sink;

static double now_ns(void) {
    LARGE_INTEGER f, c;
    QueryPerformanceFrequency(&f);
    QueryPerformanceCounter(&c);
    return (double)c.QuadPart * 1e9 / (double)f.QuadPart;
}

// ---- sumbig.vy: s += i*i, n = 1.2e9
static uint64_t b_sumbig(void) {
    uint64_t n = 1200000000ull, s = 0;
    for (uint64_t i = 0; i < n; i++) s += i * i;
    sink = s;
    return s;
}

// ---- bizbig.vy: 4 个分支 + 常数取模, n = 3e8
static uint64_t b_bizbig(void) {
    // Vylog 的 / 与 % 是 64 位有符号语义，这里必须照抄，否则溢出后结果不同
    int64_t n = 300000000ll, total = 0;
    for (int64_t i = 0; i < n; i++) {
        int64_t tmp = (int64_t)((uint64_t)i * 37ull) + 11;
        int64_t amt = tmp - tmp / 100 * 100;
        if (amt < 20) total += amt * 3;
        if (amt < 50) total += amt * 2;
        if (amt < 80) total += amt;
        if (amt > 90) total += 5;
        total += 7;
    }
    sink = total;
    return total;
}

// ---- stream.vy: 1M 字数组跑 1000 遍求和
static uint64_t b_stream(void) {
    static uint64_t a[1000000];
    uint64_t n = 1000000;
    for (uint64_t i = 0; i < n; i++) a[i] = i * 2654435761ull + 1;
    // s += a[i] + r：让内层依赖 r，MSVC 才不会把 1000 遍折叠成一遍
    uint64_t s = 0;
    for (uint64_t r = 0; r < 1000; r++)
        for (int i = 0; i < (int)n; i++) s += a[i] + r;
    sink = s;
    return s;
}

// ---- matmul.vy: 560x560 int64
#define MMN 560
static uint64_t A_[MMN*MMN], B_[MMN*MMN], C_[MMN*MMN];
static uint64_t b_matmul(void) {
    uint64_t seed = 12345;
    for (int i = 0; i < MMN*MMN; i++) {
        seed = seed * 1103515245ull + 12345ull; A_[i] = seed;
        seed = seed * 1103515245ull + 12345ull; B_[i] = seed;
    }
    // 循环变量用 int：这是 C 写法的常态，也是编译器能生成好码的形态。
    // Vylog 只有 64 位整数，它在这一点上天生吃亏，如实记录。
    for (int i = 0; i < MMN; i++) {
        int ib = i * MMN;
        for (int j = 0; j < MMN; j++) {
            uint64_t s = 0;
            for (int k = 0; k < MMN; k++)
                s += A_[ib + k] * B_[k * MMN + j];
            C_[ib + j] = s;
        }
    }
    sink = C_[0];
    return C_[0];
}

// ---- nsieve.vy: n = 7e6
static uint64_t b_nsieve(void) {
    static unsigned char flags[7000000];
    uint64_t n = 7000000;
    for (int i = 2; i < (int)n; i++) flags[i] = 1;
    uint64_t count = 0;
    for (int i = 2; i < (int)n; i++) {
        if (flags[i] == 1) {
            for (int k = i + i; k < (int)n; k += i) flags[k] = 0;
            count++;
        }
    }
    sink = count;
    return count;
}

typedef struct { const char *nm; uint64_t (*fn)(void); int rep; } bench;

int main(int argc, char **argv) {
    SetProcessAffinityMask(GetCurrentProcess(), 1u << 2);
    bench bs[] = {
        {"sumbig",  b_sumbig,  1},
        {"bizbig",  b_bizbig,  1},
        {"stream",  b_stream,  1},
        {"matmul",  b_matmul,  1},
        {"nsieve",  b_nsieve,  1},
    };
    int nc = (int)(sizeof(bs) / sizeof(bs[0]));
    for (int i = 0; i < nc; i++) {
        if (argc > 1 && strcmp(bs[i].nm, argv[1])) continue;
        bs[i].fn();                       // 预热 / 缺页
        double best = 1e18;
        uint64_t r = 0;
        for (int k = 0; k < 5; k++) {
            double t0 = now_ns();
            for (int q = 0; q < bs[i].rep; q++) r = bs[i].fn();
            double dt = (now_ns() - t0) / bs[i].rep;
            if (dt < best) best = dt;
        }
        printf("%-8s %10.3f ms   %llu\n", bs[i].nm, best / 1e6,
               (unsigned long long)r);
    }
    return 0;
}
