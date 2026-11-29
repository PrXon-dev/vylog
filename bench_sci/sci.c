/* 科学计算内核对照：C，标量整数实现（-fno-tree-vectorize，与 Vylog 等价）。
   只计内核循环，取 min-of-9，不含数据初始化。 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <windows.h>

typedef unsigned long long u64;
#define CAP 16384
static u64 A[CAP], B[CAP], C[CAP], P[CAP];

static double ns_between(LARGE_INTEGER a, LARGE_INTEGER b, LARGE_INTEGER f) {
    return (double)(b.QuadPart - a.QuadPart) * 1e9 / (double)f.QuadPart;
}

__attribute__((noinline)) u64 k_dot(int n)   { u64 s=0; for (int i=0;i<n;i++) s += A[i]*B[i]; return s; }
__attribute__((noinline)) u64 k_reduce(int n){ u64 s=0; for (int i=0;i<n;i++) s += A[i];      return s; }
__attribute__((noinline)) u64 k_prefix(int n){ u64 s=0; for (int i=0;i<n;i++) { s += A[i]; P[i]=s; } return s; }
__attribute__((noinline)) u64 k_saxpy(int n, u64 K) {
    for (int i=0;i<n;i++) B[i] = K*A[i] + B[i];
    u64 s=0; for (int i=0;i<n;i++) s += B[i]; return s;
}
__attribute__((noinline)) u64 k_conv(int n) {
    for (int i=0;i<n-4;i++) C[i] = A[i] + 2*A[i+1] + 3*A[i+2] + 2*A[i+3] + A[i+4];
    u64 s=0; for (int i=0;i<n-4;i++) s += C[i]; return s;
}

int main(int argc, char** argv) {
    const char* which = argc>1 ? argv[1] : "dot";
    int n  = argc>2 ? atoi(argv[2]) : 3000;
    int R  = argc>3 ? atoi(argv[3]) : 100;
    LARGE_INTEGER f; QueryPerformanceFrequency(&f);
    for (int i=0;i<n;i++) { A[i]=(u64)(i*37+11)%1000; B[i]=(u64)(i*91+7)%1000; }

    u64 r = 0;
    double best = 1e30;
    for (int rep=0; rep<9; rep++) {
        LARGE_INTEGER t0,t1; QueryPerformanceCounter(&t0);
        /* r 累加 + 编译屏障：只写 r += k_dot(n) 时 gcc 仍能把调用提到循环外
           再乘 R（k_dot 只读 A/B，是循环不变的），测出来的就是一次调用的时间。 */
        if      (!strcmp(which,"dot"))    { for(int k=0;k<R;k++) { r += k_dot(n);    __asm__ __volatile__("" : "+r"(r) : : "memory"); } }
        else if (!strcmp(which,"reduce")) { for(int k=0;k<R;k++) { r += k_reduce(n); __asm__ __volatile__("" : "+r"(r) : : "memory"); } }
        else if (!strcmp(which,"prefix")) { for(int k=0;k<R;k++) { r += k_prefix(n); __asm__ __volatile__("" : "+r"(r) : : "memory"); } }
        else if (!strcmp(which,"saxpy"))  { for(int k=0;k<R;k++) { r += k_saxpy(n,7); __asm__ __volatile__("" : "+r"(r) : : "memory"); } }
        else if (!strcmp(which,"conv"))   { for(int k=0;k<R;k++) { r += k_conv(n);   __asm__ __volatile__("" : "+r"(r) : : "memory"); } }
        QueryPerformanceCounter(&t1);
        double ns = ns_between(t0,t1,f);
        if (ns < best) best = ns;
    }
    printf("%-7s n=%-5d R=%-4d result=%-14llu best=%8.0f ns\n", which, n, R, r, best);
    return 0;
}
