#include <stdio.h>
#include <windows.h>
typedef long long i64; typedef unsigned long long u64;
static double qf(void){LARGE_INTEGER f;QueryPerformanceFrequency(&f);return (double)f.QuadPart;}
static double ns(void){LARGE_INTEGER c;QueryPerformanceCounter(&c);return (double)c.QuadPart/qf();}
int main(void){
  i64 acc=0; u64 s=2463534242ULL; double t0=ns();
  for(i64 i=0;i<200000;i++){ s=s*6364136223846793005ULL+1442695040888963407ULL;
    u64 q=s/4096; u64 d=(u64)(i+1); i64 j=(i64)(q-(q/d)*d); acc+=j; }
  double t1=ns();
  printf("%.3f ms %lld\n",(t1-t0)*1e3,acc); return 0;}
