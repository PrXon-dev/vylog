#include <stdio.h>
#include <windows.h>
/* 只做一件事：按 Vylog 的算法绑核，然后把每条线程真正跑在哪个 CPU 上打出来。
 * 这样能直接看出 g_sh_pcore 是否把 8 条线程绑到了 8 颗不同的物理核。*/
static DWORD WINAPI w(LPVOID p){ return (DWORD)(ULONG_PTR)GetCurrentProcessorNumber(); }
int main(void){
    DWORD len=0;
    GetLogicalProcessorInformationEx(RelationProcessorCore,NULL,&len);
    void *b=malloc(len+4096);
    GetLogicalProcessorInformationEx(RelationProcessorCore,b,&len);
    unsigned char *p=b,*e=p+len; int n=0; unsigned long long cores[16]; unsigned char eff[16];
    while(p<e){ DWORD sz=*(DWORD*)(p+4); if(!sz)break;
        unsigned long long m=*(unsigned long long*)(p+32);
        if(m){ unsigned long i; _BitScanForward64(&i,m); cores[n]=i; eff[n]=p[9]; n++; }
        p+=sz; }
    printf("physical cores: %d\n", n);
    for(int i=0;i<n;i++) printf("  core %d -> logical %llu eff=%u\n", i, cores[i], eff[i]);
    /* pick highest eff class */
    unsigned char top=0; for(int i=0;i<n;i++) if(eff[i]>top) top=eff[i];
    int pick[16],np=0; for(int i=0;i<n;i++) if(eff[i]==top) pick[np++]=i;
    printf("P cores: %d\n", np);
    HANDLE h[16];
    for(int i=0;i<np;i++){
        h[i]=CreateThread(0,0,w,0,CREATE_SUSPENDED,0);
        SetThreadAffinityMask(h[i], 1ULL<<cores[pick[i]]);
        ResumeThread(h[i]);
    }
    WaitForMultipleObjects(np,h,TRUE,INFINITE);
    for(int i=0;i<np;i++){ DWORD c; GetExitCodeThread(h[i],&c); printf("  worker %d ran on CPU %lu\n", i, c); CloseHandle(h[i]); }
    return 0;
}
