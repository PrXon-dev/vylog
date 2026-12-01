/* 多核版本：N 线程按块切分同一个「四路分派 + 算术」循环，结果写 out[]。
 * 这是 par for 的对等形状：每线程处理独立区间，无共享写。
 *
 *   gcc -O2 -o mixpar.exe mixpar.c
 *   ./mixpar.exe <n> <threads>
 */
#include <stdio.h>
#include <stdlib.h>
#include <windows.h>

typedef long long i64;
typedef unsigned long long u64;

typedef struct {
    int tid;
    i64 n, lo, hi;
    unsigned char *ty;
    i64 *a, *b, *out;
} Job;

static DWORD WINAPI worker(LPVOID p) {
    Job *j = (Job *)p;
    for (i64 i = j->lo; i < j->hi; i++) {
        i64 av = j->a[i], bv = j->b[i];
        unsigned t = j->ty[i];
        i64 r;
        switch (t) {
        case 0: r = av * bv; break;
        case 1: r = av + bv; break;
        case 2: r = av - bv; break;
        default: r = av; break;
        }
        j->out[i] = r;
    }
    return 0;
}

static double qpc_freq(void) {
    LARGE_INTEGER f; QueryPerformanceFrequency(&f); return (double)f.QuadPart;
}
static double now_s(void) {
    LARGE_INTEGER c; QueryPerformanceCounter(&c); return (double)c.QuadPart / qpc_freq();
}

int main(int argc, char **argv) {
    i64 n = (argc > 1) ? atoll(argv[1]) : 1000000;
    int nt = (argc > 2) ? atoi(argv[2]) : 8;
    if (nt < 1) nt = 1;
    if (nt > 64) nt = 64;

    unsigned char *ty = (unsigned char *)malloc((size_t)n);
    i64 *a = (i64 *)malloc((size_t)n * 8);
    i64 *b = (i64 *)malloc((size_t)n * 8);
    i64 *o = (i64 *)malloc((size_t)n * 8);
    u64 s = 88172645463325252ULL;
    for (i64 i = 0; i < n; i++) {
        s = s * 6364136223846793005ULL + 1442695040888963407ULL;
        ty[i] = (unsigned char)((s / 8192) - ((s / 8192) / 4) * 4);
        a[i] = i + 1;
        b[i] = i + 2;
    }

    Job *jobs = (Job *)malloc(sizeof(Job) * (size_t)nt);
    HANDLE *th = (HANDLE *)malloc(sizeof(HANDLE) * (size_t)nt);
    i64 chunk = (n + nt - 1) / nt;

    double best = 1e9;
    for (int r = 0; r < 5; r++) {
        double t0 = now_s();
        for (int k = 0; k < nt; k++) {
            jobs[k].tid = k;
            jobs[k].n = n;
            jobs[k].lo = (i64)k * chunk;
            jobs[k].hi = jobs[k].lo + chunk;
            if (jobs[k].hi > n) jobs[k].hi = n;
            jobs[k].ty = ty; jobs[k].a = a; jobs[k].b = b; jobs[k].out = o;
            th[k] = CreateThread(0, 0, worker, &jobs[k], 0, 0);
        }
        WaitForMultipleObjects((DWORD)nt, th, TRUE, INFINITE);
        for (int k = 0; k < nt; k++) CloseHandle(th[k]);
        double t1 = now_s();
        if (t1 - t0 < best) best = t1 - t0;
    }

    i64 chk = 0;
    for (i64 i = 0; i < n; i += 4096) chk += o[i];
    printf("mixpar n=%lld threads=%d  %.3f ms  chk=%lld\n", n, nt, best * 1e3, chk);
    return 0;
}
