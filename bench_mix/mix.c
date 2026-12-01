/* Mixed-workload bench: the three taxes a "no objects" runtime is supposed to win.
 *
 *   dispatch : polymorphic per-element behaviour chosen by a tag array.
 *   churn    : millions of short-lived nodes through a free list.
 *   chase    : pointer-heavy traversal in random order.
 *
 * Build: gcc -O2 -o mix.exe mix.c
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <windows.h>

typedef long long i64;
typedef unsigned long long u64;

static double qpc_freq(void) {
    LARGE_INTEGER f; QueryPerformanceFrequency(&f); return (double)f.QuadPart;
}
static double now_s(void) {
    LARGE_INTEGER c; QueryPerformanceCounter(&c);
    return (double)c.QuadPart / qpc_freq();
}

#define N 200000

/* ---------------- 1. polymorphic dispatch ---------------- */
static i64 bench_dispatch(i64 n) {
    unsigned char *ty = (unsigned char *)malloc(n);
    i64 *a = (i64 *)malloc(n * 8);
    i64 *b = (i64 *)malloc(n * 8);
    i64 acc = 0;
    u64 s = 88172645463325252ULL;
    for (i64 i = 0; i < n; i++) {
        s ^= s << 13; s ^= s >> 7; s ^= s << 17;   /* xorshift: unpredictable tags */
        ty[i] = (unsigned char)(s & 3);
        a[i] = i + 1;
        b[i] = i + 2;
    }
    for (i64 i = 0; i < n; i++) {
        switch (ty[i]) {
        case 0: acc += a[i] * b[i]; break;
        case 1: acc += a[i] + b[i]; break;
        case 2: acc += a[i] - b[i]; break;
        default: acc += a[i]; break;
        }
    }
    free(ty); free(a); free(b);
    return acc;
}

/* ---------------- 2. short-lived nodes / free list ---------------- */
typedef struct Node { i64 v; struct Node *next; } Node;

static i64 bench_churn(i64 n) {
    Node *pool = (Node *)malloc(sizeof(Node) * (size_t)n);
    Node *freehead = NULL;
    i64 acc = 0;
    for (i64 i = 0; i < n; i++) { pool[i].v = i; pool[i].next = freehead; freehead = &pool[i]; }

    /* acquire / fill / release in waves, the shape a GC-free hand-rolled
       object pool has when a request allocates a few temporaries */
    for (i64 wave = 0; wave < 8; wave++) {
        Node *live = NULL;
        i64 cnt = 0;
        while (cnt < n && freehead) {
            Node *x = freehead; freehead = x->next;
            x->v = x->v * 3 + wave;
            x->next = live; live = x;
            cnt++;
        }
        while (live) {
            Node *x = live; live = x->next;
            acc += x->v;
            x->next = freehead; freehead = x;
        }
    }
    free(pool);
    return acc;
}

/* ---------------- 3. pointer chasing ---------------- */
static i64 bench_chase(i64 n) {
    i64 *next = (i64 *)malloc(n * 8);   /* index links, not pointers: same shape */
    i64 *val  = (i64 *)malloc(n * 8);
    for (i64 i = 0; i < n; i++) { next[i] = i; val[i] = i * 2 + 1; }
    /* Fisher-Yates on the link order -> random access pattern */
    u64 s = 2463534242ULL;
    for (i64 i = n - 1; i > 0; i--) {
        s ^= s << 13; s ^= s >> 7; s ^= s << 17;
        i64 j = (i64)(s % (u64)(i + 1));
        i64 t = next[i]; next[i] = next[j]; next[j] = t;
    }
    i64 acc = 0, p = 0;
    for (i64 k = 0; k < n; k++) { p = next[p]; acc += val[p]; }
    free(next); free(val);
    return acc;
}

int main(int argc, char **argv) {
    i64 n = (argc > 1) ? atoll(argv[1]) : N;
    int reps = (argc > 2) ? atoi(argv[2]) : 5;

    i64 sink = 0;
    double best[3] = {1e9, 1e9, 1e9};
    i64 res[3] = {0, 0, 0};
    for (int r = 0; r < reps; r++) {
        double t0 = now_s(); i64 x = bench_dispatch(n); double t1 = now_s();
        double u0 = now_s(); i64 y = bench_churn(n);    double u1 = now_s();
        double v0 = now_s(); i64 z = bench_chase(n);    double v1 = now_s();
        if (t1 - t0 < best[0]) best[0] = t1 - t0;
        if (u1 - u0 < best[1]) best[1] = u1 - u0;
        if (v1 - v0 < best[2]) best[2] = v1 - v0;
        res[0] = x; res[1] = y; res[2] = z;
        sink ^= x ^ y ^ z;
    }
    printf("dispatch %.3f ms  %lld\n", best[0] * 1e3, res[0]);
    printf("churn    %.3f ms  %lld\n", best[1] * 1e3, res[1]);
    printf("chase    %.3f ms  %lld\n", best[2] * 1e3, res[2]);
    printf("sink %lld\n", sink);
    return 0;
}
