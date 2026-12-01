/* 标定这台机器的多线程上限：纯计算 / 内存绑定 两种。
 *   gcc -O2 -o cscale.exe cscale.c
 */
#include <stdio.h>
#include <stdlib.h>
#include <windows.h>

typedef long long i64;
static double qf(void){LARGE_INTEGER f;QueryPerformanceFrequency(&f);return (double)f.QuadPart;}
static double ns(void){LARGE_INTEGER c;QueryPerformanceCounter(&c);return (double)c.QuadPart/qf();}

typedef struct { int tid, nthreads; i64 iters; i64 *arr; i64 out; } Job;

static DWORD WINAPI comp(LPVOID p){
    Job *j=(Job*)p;
    i64 s = j->tid;
    for(i64 i=0;i<j->iters;i++){
        s = s*6364136223846793005LL + 1442695040888963407LL;
        s = (s>>7) ^ (s<<13);
    }
    j->out = s;
    return 0;
}

static DWORD WINAPI memb(LPVOID p){
    Job *j=(Job*)p;
    i64 span = j->iters;
    i64 acc = 0;
    for(i64 i=j->tid; i<span; i+=j->nthreads) acc += j->arr[i];
    j->out = acc;
    return 0;
}

static void run(const char *name, int kind, i64 iters, int nt, i64 *arr){
    Job *jobs = (Job*)malloc(sizeof(Job)*nt);
    HANDLE *th = (HANDLE*)malloc(sizeof(HANDLE)*nt);
    double best=1e9; i64 chk=0;
    for(int r=0;r<5;r++){
        double t0=ns();
        for(int k=0;k<nt;k++){
            jobs[k].tid=k; jobs[k].nthreads=nt; jobs[k].iters=iters; jobs[k].arr=arr; jobs[k].out=0;
            th[k]=CreateThread(0,0,kind?memb:comp,&jobs[k],0,0);
        }
        WaitForMultipleObjects(nt,th,TRUE,INFINITE);
        for(int k=0;k<nt;k++) CloseHandle(th[k]);
        double t1=ns();
        if(t1-t0<best) best=t1-t0;
        chk=0; for(int k=0;k<nt;k++) chk+=jobs[k].out;
    }
    printf("%-6s nt=%d  %.3f ms  chk=%lld\n", name, nt, best*1e3, chk);
    free(jobs); free(th);
}

int main(void){
    printf("logical CPUs: %lu\n", GetActiveProcessorCount(ALL_PROCESSOR_GROUPS));
    i64 N = 40000000;
    for(int nt=1; nt<=8; nt*=2) run("comp", 0, N/nt, nt, NULL);
    i64 M = 32000000;
    i64 *arr = (i64*)malloc((size_t)M*8);
    for(i64 i=0;i<M;i++) arr[i]=i;
    for(int nt=1; nt<=8; nt*=2) run("mem", 1, M, nt, arr);
    return 0;
}
