#include <stdio.h>
#include <stdlib.h>
#include <windows.h>
static double now_ms(void){
  LARGE_INTEGER f,c; QueryPerformanceFrequency(&f); QueryPerformanceCounter(&c);
  return (double)c.QuadPart*1000.0/(double)f.QuadPart;
}
/* fannkuch redux, n<=12, 用 chen-Kuo 风格计数：只算 checksum 与最大翻转数 */
static int perm[16], perm1[16], cnt[16];
static long long run(int n){
  for(int i=0;i<n;i++) perm1[i]=i;
  long long checksum=0; int maxflips=0, flips=0, r=n;
  long long it=0;
  for(;;){
    while(r>1){ cnt[r-1]=r; r--; }
    /* 计算翻转次数 */
    for(int i=0;i<n;i++) perm[i]=perm1[i];
    flips=0;
    while(perm[0]!=0){
      int k=perm[0]+1;
      for(int i=0;i<k/2;i++){ int t=perm[i]; perm[i]=perm[k-1-i]; perm[k-1-i]=t; }
      flips++; if(flips>1000000) break;
    }
    if(flips>maxflips) maxflips=flips;
    checksum += (it%2==0)? flips : -flips;
    it++;
    /* 下一个排列 */
    for(;;){
      if(r==n){ printf("result=%lld  maxflips=%d\n",checksum,maxflips); return checksum; }
      int p0=perm1[0];
      for(int i=0;i<r;i++) perm1[i]=perm1[i+1];
      perm1[r]=p0;
      cnt[r]--;
      if(cnt[r]>0) break;
      r++;
    }
  }
}
int main(int argc,char**argv){
  int n=argc>1?atoi(argv[1]):10;
  int reps=argc>2?atoi(argv[2]):5;
  double best=1e18; long long c=0;
  for(int k=0;k<reps;k++){ double t0=now_ms(); c=run(n); double t1=now_ms(); if(t1-t0<best) best=t1-t0; }
  printf("kernel=%.3f ms\n",best);
  return 0;
}
