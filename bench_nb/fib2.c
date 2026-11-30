#include <stdio.h>
#include <stdlib.h>
#include <windows.h>
static double now_ms(void){
  LARGE_INTEGER f,c; QueryPerformanceFrequency(&f); QueryPerformanceCounter(&c);
  return (double)c.QuadPart*1000.0/(double)f.QuadPart;
}
int main(int argc,char**argv){
  long long n = argc>1?atoll(argv[1]):32;
  int reps = argc>2?atoi(argv[2]):1;
  double best=1e18; unsigned long long res=0;
  for(int r=0;r<reps;r++){
    double t0=now_ms();
    unsigned long long a=0,b=1,t,i=0;
    while(i<n){ t=a+b; a=b; b=t; i++; }
    double t1=now_ms();
    res=a; if(t1-t0<best) best=t1-t0;
  }
  printf("result=%llu  kernel=%.3f ms\n",res,best);
  return 0;
}
