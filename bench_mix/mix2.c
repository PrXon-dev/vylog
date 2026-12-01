/* Same-workload twin of disp.vy / chase.vy -- for byte-exact cross-checking.
 *
 * Why this file exists: earlier comparisons used a C xorshift PRNG on one
 * side and a LCG on the other, so the two sides processed *different data*.
 * A ratio computed from that measures two distributions, not two runtimes.
 *
 * The .vy side has no bitwise operators, so its PRNG is
 *     s = s*6364136223846793005 + 1442695040888963407   (mod 2^64)
 * and / , % are *unsigned* (TUTORIAL.md: "`/` and `%` are unsigned").
 * This file mirrors that exactly: u64 arithmetic, unsigned division.
 *
 *   gcc -O2 -o mix2.exe mix2.c
 */
#include <stdio.h>
#include <stdlib.h>
#include <windows.h>

typedef long long i64;
typedef unsigned long long u64;

static double qf(void){LARGE_INTEGER f;QueryPerformanceFrequency(&f);return (double)f.QuadPart;}
static double ns(void){LARGE_INTEGER c;QueryPerformanceCounter(&c);return (double)c.QuadPart/qf();}

#define N 200000
#define MUL 6364136223846793005ULL
#define INC 1442695040888963407ULL

/* Vylog: ty[i] = (s/8192) - ((s/8192)/4)*4   with unsigned division */
static i64 bench_dispatch(i64 n){
    unsigned char *ty=(unsigned char*)malloc((size_t)n);
    i64 *a=(i64*)malloc((size_t)n*8), *b=(i64*)malloc((size_t)n*8);
    i64 acc=0; u64 s=88172645463325252ULL;
    for(i64 i=0;i<n;i++){
        s = s*MUL + INC;
        u64 q = s/8192;
        ty[i] = (unsigned char)(q - (q/4)*4);
        a[i]=i+1; b[i]=i+2;
    }
    for(i64 i=0;i<n;i++){
        i64 t=ty[i];
        if(t==0)      acc = (i64)((u64)acc + (u64)(a[i]*b[i]));
        else if(t==1) acc = (i64)((u64)acc + (u64)a[i] + (u64)b[i]);
        else if(t==2) acc = (i64)((u64)acc + (u64)a[i] - (u64)b[i]);
        else          acc = (i64)((u64)acc + (u64)a[i]);
    }
    free(ty);free(a);free(b);
    return acc;
}

/* Vylog: j = (s/4096) - ((s/4096)/(i+1))*(i+1)   with unsigned division */
static i64 bench_chase(i64 n){
    i64 *nxt=(i64*)malloc((size_t)n*8), *val=(i64*)malloc((size_t)n*8);
    for(i64 i=0;i<n;i++){ nxt[i]=i; val[i]=i*2+1; }
    u64 s=2463534242ULL;
    for(i64 i=n-1;i>0;i--){
        s = s*MUL + INC;
        u64 q = s/4096;
        u64 d = (u64)(i+1);
        i64 j = (i64)(q - (q/d)*d);
        i64 t=nxt[i]; nxt[i]=nxt[j]; nxt[j]=t;
    }
    i64 acc=0,p=0;
    for(i64 k=0;k<n;k++){ p=nxt[p]; acc=(i64)((u64)acc+(u64)val[p]); }
    free(nxt);free(val);
    return acc;
}

int main(void){
    double b1=1e9,b2=1e9; i64 r1=0,r2=0;
    for(int r=0;r<9;r++){
        double t0=ns(); i64 x=bench_dispatch(N); double t1=ns();
        double u0=ns(); i64 y=bench_chase(N);    double u1=ns();
        if(t1-t0<b1) b1=t1-t0;
        if(u1-u0<b2) b2=u1-u0;
        r1=x; r2=y;
    }
    printf("dispatch %.3f ms  %lld\n", b1*1e3, r1);
    printf("chase    %.3f ms  %lld\n", b2*1e3, r2);
    return 0;
}
