/* churn 的两种内存形态，同算法、同工作量。
 *
 *   aos : 节点交错存放，16 字节一条，v 和 next 同一条缓存行
 *   soa : v 和 next 各一条数组，每次访问碰两条缓存行
 *
 * 与 Vylog 的 churn.vy（SoA）和 churn_aos.vy（AoS）逐字对账。
 *
 *   gcc -O2 -o churnshape.exe churnshape.c
 */
#include <stdio.h>
#include <stdlib.h>
#include <windows.h>

typedef long long i64;

static double qpc_freq(void) {
    LARGE_INTEGER f; QueryPerformanceFrequency(&f); return (double)f.QuadPart;
}
static double now_s(void) {
    LARGE_INTEGER c; QueryPerformanceCounter(&c); return (double)c.QuadPart / qpc_freq();
}

/* ---- AoS: one 16-byte node, index links (exactly churn_aos.vy) ---- */
static __attribute__((noinline)) i64 churn_aos(i64 n) {
    i64 *nd = (i64 *)malloc((size_t)(2 * n) * 8);
    i64 freehead = -1, acc = 0;
    for (i64 i = 0; i < n; i++) {
        nd[2 * i] = i;
        nd[2 * i + 1] = freehead;
        freehead = 2 * i;
    }
    for (int wave = 0; wave < 8; wave++) {
        i64 live = -1, cnt = 0;
        while (cnt < n) {
            i64 x = freehead;
            nd[x] = nd[x] * 3 + wave;
            freehead = nd[x + 1];
            nd[x + 1] = live;
            live = x;
            cnt++;
        }
        while (live != -1) {
            i64 x = live;
            acc += nd[x];
            live = nd[x + 1];
            nd[x + 1] = freehead;
            freehead = x;
        }
    }
    free(nd);
    return acc;
}

/* ---- SoA: two arrays, index links (exactly churn.vy) ---- */
static __attribute__((noinline)) i64 churn_soa(i64 n) {
    i64 *val = (i64 *)malloc((size_t)n * 8);
    i64 *nxt = (i64 *)malloc((size_t)n * 8);
    i64 freehead = -1, acc = 0;
    for (i64 i = 0; i < n; i++) {
        val[i] = i;
        nxt[i] = freehead;
        freehead = i;
    }
    for (int wave = 0; wave < 8; wave++) {
        i64 live = -1, cnt = 0;
        while (cnt < n) {
            i64 x = freehead;
            val[x] = val[x] * 3 + wave;
            freehead = nxt[x];
            nxt[x] = live;
            live = x;
            cnt++;
        }
        while (live != -1) {
            i64 x = live;
            acc += val[x];
            live = nxt[x];
            nxt[x] = freehead;
            freehead = x;
        }
    }
    free(val); free(nxt);
    return acc;
}

int main(int argc, char **argv) {
    i64 n = (argc > 1) ? atoll(argv[1]) : 200000;
    int reps = (argc > 2) ? atoi(argv[2]) : 7;
    double ba = 1e9, bs = 1e9;
    i64 ra = 0, rs = 0;
    for (int r = 0; r < reps; r++) {
        double t0 = now_s(); i64 a = churn_aos(n); double t1 = now_s();
        double u0 = now_s(); i64 s = churn_soa(n); double u1 = now_s();
        if (t1 - t0 < ba) ba = t1 - t0;
        if (u1 - u0 < bs) bs = u1 - u0;
        ra = a; rs = s;
    }
    printf("aos %.3f ms  %lld\n", ba * 1e3, ra);
    printf("soa %.3f ms  %lld\n", bs * 1e3, rs);
    return 0;
}
