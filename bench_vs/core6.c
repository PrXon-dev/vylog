#include <stdio.h>
#include <stdint.h>
#include <windows.h>
static uint64_t now_ns(void){LARGE_INTEGER f,c;QueryPerformanceFrequency(&f);QueryPerformanceCounter(&c);
    return (uint64_t)((c.QuadPart*1000000000ull)/f.QuadPart);}
uint64_t k_vylog6(uint64_t),k_gcc6(uint64_t);
static uint64_t c_gcc(uint64_t n){
    uint64_t a=1,b=2,c=3,d=4;
    for(uint64_t i=0;i<n;i++){a=a*1664525+1013904223;b=b*1664525+1013904223;
        c=c*1664525+1013904223;d=d*1664525+1013904223;}
    return a+b+c+d;}
int main(void){
    const uint64_t n=200000;
    typedef uint64_t(*F)(uint64_t);
    struct{const char*nm;F f;double best;uint64_t s;} v[]={
        {"gcc -O2 自由编排",c_gcc,1e18,0},
        {"照抄 Vylog 6 标量形状",k_vylog6,1e18,0},
        {"同指令重排(imul 全在前)",k_gcc6,1e18,0}};
    SetProcessAffinityMask(GetCurrentProcess(),1u<<2);
    for(int i=0;i<3;i++)v[i].f(n);
    for(int r=0;r<40;r++)for(int i=0;i<3;i++){
        uint64_t t0=now_ns();uint64_t s=v[i].f(n);double d=(double)(now_ns()-t0)/1e6;
        if(d<v[i].best){v[i].best=d;v[i].s=s;}}
    double b=v[0].best;
    for(int i=0;i<3;i++)printf("%-26s %6.3f ms  %5.2fx  (sink %llu)\n",
        v[i].nm,v[i].best,v[i].best/b,(unsigned long long)v[i].s);
    return 0;
}
