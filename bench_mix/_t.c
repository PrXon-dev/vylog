#include <stdio.h>
typedef long long i64; typedef unsigned long long u64;
int main(void){i64 s=88172645463325252LL;unsigned char ty[8];
for(int i=0;i<8;i++){s=(i64)((u64)s*6364136223846793005ULL+1442695040888963407ULL);
i64 q=s/8192; ty[i]=(unsigned char)(q-(q/4)*4);}
for(int i=0;i<8;i++)printf("%d ",ty[i]);printf("\n");return 0;}
