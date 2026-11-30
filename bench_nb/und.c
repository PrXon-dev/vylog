#include <stdio.h>
#include <stdlib.h>
#include <windows.h>
static double now_ms(void){
  LARGE_INTEGER f,c; QueryPerformanceFrequency(&f); QueryPerformanceCounter(&c);
  return (double)c.QuadPart*1000.0/(double)f.QuadPart;
}
static unsigned long long run(long long n){
  unsigned long long a=0,b=1,t,i=0;
  while(i<n){ t=a+b; a=b; b=t; i++; }
  return a;
}
int main(int argc,char**argv){
  long long n = argc>1?atoll(argv[1]):1000000000LL;
  int reps = argc>2?atoi(argv[2]):7;
  double best=1e18; unsigned long long r=0;
  for(int k=0;k<reps;k++){ double t0=now_ms(); r=run(n); double t1=now_ms(); if(t1-t0<best) best=t1-t0; }
  printf("result=%llu  kernel=%.3f ms\n",r,best);
  return 0;
}
