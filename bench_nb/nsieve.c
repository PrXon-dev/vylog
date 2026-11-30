#include <stdio.h>
#include <stdlib.h>
#include <string.h>
int main(int argc,char**argv){
  int n = argc>1?atoi(argv[1]):1000000;
  unsigned char*flags = malloc(n);
  memset(flags,0,n);
  for(int i=2;i<n;i++) flags[i]=1;
  long count=0;
  for(int i=2;i<n;i++){
    if(flags[i]){
      for(int k=i+i;k<n;k+=i) flags[k]=0;
      count++;
    }
  }
  printf("%ld\n",count);
  free(flags);
  return 0;
}
