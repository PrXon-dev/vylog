#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <windows.h>
static double now_ms(void){
  LARGE_INTEGER f,c; QueryPerformanceFrequency(&f); QueryPerformanceCounter(&c);
  return (double)c.QuadPart*1000.0/(double)f.QuadPart;
}
int main(int argc,char**argv){
  int n = argc>1?atoi(argv[1]):1000000;
  int reps = argc>2?atoi(argv[2]):1;
  double best=1e18;
  long count=0;
  for(int r=0;r<reps;r++){
    unsigned char*flags = malloc(n);
    memset(flags,0,n);
    double t0=now_ms();
    for(int i=2;i<n;i++) flags[i]=1;
    for(int i=2;i<n;i++){
      if(flags[i]){
        for(int k=i+i;k<n;k+=i) flags[k]=0;
        count++;
      }
    }
    double t1=now_ms();
    if(t1-t0<best) best=t1-t0;
    free(flags);
  }
  printf("result=%ld  kernel=%.3f ms\n",count/reps,best);
  return 0;
}
