#include <stdio.h>
#include <windows.h>
int main(void){
    DWORD len=0;
    GetLogicalProcessorInformationEx(RelationProcessorCore,NULL,&len);
    void *b=malloc(len+4096);
    if(!GetLogicalProcessorInformationEx(RelationProcessorCore,b,&len)){printf("fail\n");return 1;}
    unsigned char *p=b,*e=p+len; int i=0;
    while(p<e){
        DWORD sz=*(DWORD*)(p+4);
        if(!sz) break;
        unsigned long long m32=*(unsigned long long*)(p+32);
        unsigned char eff=p[9], flags=p[8];
        printf("rec %d size=%lu flags=%u eff=%u groupcount=%u mask+32=0x%llx", i, sz, flags, eff, *(WORD*)(p+30), m32);
        if(m32){ unsigned long idx; _BitScanForward64(&idx,(unsigned long long)m32); printf(" bsf=%lu",idx); }
        printf("\n");
        p+=sz; i++;
    }
    return 0;
}
