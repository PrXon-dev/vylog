/* calib.c -- 测出「核心频率 / 不变量 TSC 频率」的比值。
 *
 * 为什么必须先测这个：
 *   Vylog 自报的 `TSC cycles` 是 RDTSC 的差，而不变量 TSC 跑在固定
 *   基频上（这台机器约 2.69 GHz），核心实际频率会 boost 到 4 GHz 以上。
 *   把 TSC 数当核心周期用，会把所有「每周期多少指令」的推算压低 40-60%，
 *   得出一堆物理上不可能的结论。
 *
 * 测法一：一条严格串行的 add 链，每次迭代 1 周期（延迟 1、无 ILP）。
 *   必须写内联汇编——写成 x += 1 的循环会被 gcc 折成 x += N，一次都不迭代。
 * 测法二：6 条独立 imul，吞吐上限正好反映发射宽度。
 */
#include <stdio.h>
#include <stdint.h>
#include <windows.h>

static volatile uint64_t sink;

int main(void)
{
    LARGE_INTEGER f, a, b;
    QueryPerformanceFrequency(&f);

    const uint64_t N = 1000000000ULL;
    uint64_t N2 = N;
    uint64_t x = 0;

    /* --- add 链：1 周期/次 --- */
    uint64_t t0 = __rdtsc();
    QueryPerformanceCounter(&a);
    __asm__ __volatile__("1:\n\t"
                         "addq $1, %0\n\t"
                         "decq %1\n\t"
                         "jnz 1b\n\t"
                         : "+r"(x), "+r"(N2)
                         :
                         : "cc");
    QueryPerformanceCounter(&b);
    uint64_t t1 = __rdtsc();
    sink = x;

    double wall = (double)(b.QuadPart - a.QuadPart) * 1e9 / (double)f.QuadPart;
    double tsc = (double)(t1 - t0);

    printf("add-chain   N=%llu  wall=%.1f ms  TSC=%.0f\n",
           (unsigned long long)N, wall / 1e6, tsc);
    printf("  f_core / f_tsc     = %.3f\n", (double)N / tsc);
    printf("  f_core (estimated) = %.2f GHz\n", (double)N / wall);
    printf("  f_tsc              = %.2f GHz\n", tsc / wall);

    /* --- 6 条独立 imul --- */
    uint64_t a1 = 1, a2 = 2, a3 = 3, a4 = 4, a5 = 5, a6 = 6;
    const uint64_t K = 1664525, C = 1013904223;
    const uint64_t M = N / 4;
    t0 = __rdtsc();
    QueryPerformanceCounter(&a);
    for (uint64_t i = 0; i < M; i++) {
        a1 = a1 * K + C; a2 = a2 * K + C; a3 = a3 * K + C;
        a4 = a4 * K + C; a5 = a5 * K + C; a6 = a6 * K + C;
    }
    QueryPerformanceCounter(&b);
    t1 = __rdtsc();
    sink = a1 + a2 + a3 + a4 + a5 + a6;

    double wall2 = (double)(b.QuadPart - a.QuadPart) * 1e9 / (double)f.QuadPart;
    double tsc2 = (double)(t1 - t0);
    double fr = (double)N / tsc;            /* core / tsc */
    printf("\n6x imul     N=%llu  wall=%.1f ms  TSC=%.0f\n",
           (unsigned long long)M, wall2 / 1e6, tsc2);
    printf("  ns/iteration       = %.3f\n", wall2 / M);
    printf("  TSC/iteration      = %.3f\n", tsc2 / M);
    printf("  core cyc/iteration = %.3f   (6 imul -> lower bound 6)\n",
           tsc2 / M * fr);
    return 0;
}
