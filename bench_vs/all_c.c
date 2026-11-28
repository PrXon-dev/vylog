// 六语言跑分 · C 版
// 每个用例的算法必须与 bench_vs/*.vy 逐字对应，否则比出来的数字没有意义。
// 计时用 QueryPerformanceCounter（MinGW 的 timespec_get 不可用）。
// gcc -O2 会把纯算术循环化简成闭式解，所以各用例的轮次从 argv 派生。
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <windows.h>

static volatile uint64_t sink;
static uint64_t g_n;

static double now_ns(void) {
    LARGE_INTEGER f, c;
    QueryPerformanceFrequency(&f);
    QueryPerformanceCounter(&c);
    return (double)c.QuadPart * 1e9 / (double)f.QuadPart;
}

// ---- sum.vy: s += i*i, n=3000000 ----
static uint64_t b_sum(void) {
    uint64_t n = g_n;
    uint64_t s = 0;
    for (uint64_t i = 0; i < n; i++) s += i * i;
    sink = s;
    return s;
}

// ---- biz.vy: 每轮 4 个分支, n=2000000 ----
static uint64_t b_biz(void) {
    uint64_t n = g_n + 2000000 - 3000000;
    uint64_t total = 0;
    for (uint64_t i = 0; i < n; i++) {
        uint64_t tmp = i * 37 + 11;
        uint64_t amt = tmp - (tmp / 100) * 100;
        if (amt < 20) total += amt * 3;
        if (amt < 50) total += amt * 2;
        if (amt < 80) total += amt;
        if (amt > 90) total += 5;
        total += 7;
    }
    sink = total;
    return total;
}

// ---- core.vy: 6 条 LCG 链，a=1..f=6，常数 1664525/1013904223，n=200000 ----
static uint64_t b_core(void) {
    uint64_t n = g_n + 200000 - 3000000;
    uint64_t a = 1, b = 2, c = 3, d = 4, e = 5, f = 6;
    for (uint64_t i = 0; i < n; i++) {
        a = a * 1664525 + 1013904223;
        b = b * 1664525 + 1013904223;
        c = c * 1664525 + 1013904223;
        d = d * 1664525 + 1013904223;
        e = e * 1664525 + 1013904223;
        f = f * 1664525 + 1013904223;
    }
    uint64_t r = a + b + c + d + e + f;
    sink = r;
    return r;
}

// ---- arr.vy: a[0..7] 环形求和, n=1000000 ----
static uint64_t b_arr(void) {
    uint64_t n = g_n + 1000000 - 3000000;
    static uint64_t a[8] = {1, 2, 3, 4, 5, 6, 7, 8};
    uint64_t s = 0, j = 0;
    for (uint64_t i = 0; i < n; i++) {
        s += a[j];
        j++;
        if (j == 8) j = 0;
    }
    sink = s;
    return s;
}

typedef struct { const char *name; uint64_t (*fn)(void); int rep; } bench;

int main(int argc, char **argv) {
    // g_n 是运行期值，阻止 gcc 把循环化简掉；传 3000000 时工作量与 .vy 一致
    g_n = argc > 1 ? (uint64_t)strtoull(argv[1], 0, 10) : 3000000;
    bench bs[] = {
        {"sum",  b_sum,  20},
        {"biz",  b_biz,  20},
        {"core", b_core, 100},
        {"arr",  b_arr,  100},
    };
    int nc = (int)(sizeof(bs) / sizeof(bs[0]));
    for (int i = 0; i < nc; i++) {
        bs[i].fn();
        double best = 1e18;
        uint64_t r = 0;
        for (int k = 0; k < 9; k++) {
            double t0 = now_ns();
            for (int q = 0; q < bs[i].rep; q++) r = bs[i].fn();
            double dt = (now_ns() - t0) / bs[i].rep;
            if (dt < best) best = dt;
        }
        printf("%-6s %12.3f ns  result=%llu\n", bs[i].name, best, (unsigned long long)r);
    }
    return 0;
}
