// matmul · 560x560 int64 —— 与 bench_big/matmul.vy 逐字同算法
// cl /O2 matmul.c /Fe:matmul_c.exe
#include <stdio.h>
#include <stdint.h>
#include <windows.h>

#define N  560
#define NN (N*N)

static uint64_t A[NN], B[NN], C[NN];

static double now_ns(void) {
    LARGE_INTEGER f, c;
    QueryPerformanceFrequency(&f);
    QueryPerformanceCounter(&c);
    return (double)c.QuadPart * 1e9 / (double)f.QuadPart;
}

int main(void) {
    SetProcessAffinityMask(GetCurrentProcess(), 1u << 2);
    uint64_t seed = 12345;
    for (int i = 0; i < NN; i++) {
        seed = seed * 1103515245ull + 12345ull;
        A[i] = seed;
        seed = seed * 1103515245ull + 12345ull;
        B[i] = seed;
    }

    double best = 1e18;
    for (int rep = 0; rep < 3; rep++) {
        double t0 = now_ns();
        for (int i = 0; i < N; i++) {
            uint64_t ib = (uint64_t)i * N;
            for (int j = 0; j < N; j++) {
                uint64_t s = 0;
                for (int k = 0; k < N; k++)
                    s += A[ib + k] * B[(uint64_t)k * N + j];
                C[ib + j] = s;
            }
        }
        double dt = now_ns() - t0;
        if (dt < best) best = dt;
    }
    printf("key\tmatmul\nms\t%.3f\n", best / 1e6);
    printf("sink\t%llu %llu %llu\n",
        (unsigned long long)C[0],
        (unsigned long long)C[123457],
        (unsigned long long)C[NN - 1]);
    return 0;
}
