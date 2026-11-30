#include <stdio.h>
#include <stdlib.h>
int main(int argc,char**argv){
  long long n = argc>1?atoll(argv[1]):32;
  unsigned long long a=0,b=1,i=0,t;
  while(i<n){ t=a+b; a=b; b=t; i++; }
  printf("%llu\n",a);
  return 0;
}
