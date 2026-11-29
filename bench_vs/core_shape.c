// core.vy 的形状实验：差距是「按格序铺开」还是「指令数」？
#include <stdio.h>
#include <stdint.h>
#include <windows.h>
static uint64_t now_ns(void){LARGE_INTEGER f,c;QueryPerformanceFrequency(&f);QueryPerformanceCounter(&c);
    return (uint64_t)((c.QuadPart*1000000000ull)/f.QuadPart);}
uint64_t c_v1(uint64_t),c_v2(uint64_t),c_v3(uint64_t);
static uint64_t c_v0(uint64_t n){
    uint64_t a=1,b=2,c=3,d=4,e=5,f=6;
    for(uint64_t i=0;i<n;i++){
        a=a*1664525+1013904223; b=b*1664525+1013904223; c=c*1664525+1013904223;
        d=d*1664525+1013904223; e=e*1664525+1013904223; f=f*1664525+1013904223;
    }
    return a+b+c+d+e+f;}
int main(void){
    const uint64_t n=200000;
    typedef uint64_t(*F)(uint64_t);
    struct {const char*nm; F f; double best; uint64_t sink;} v[]={
        {"c0 gcc -O2",c_v0,1e18,0},
        {"c1 照抄JIT(按格序)",c_v1,1e18,0},
        {"c2 同指令,重排(imul全在前)",c_v2,1e18,0},
        {"c3 c1 + 两条链走内存(溢出形态)",c_v3,1e18,0}};
    SetProcessAffinityMask(GetCurrentProcess(), 1u<<2);
    for(int i=0;i<4;i++) v[i].f(n);
    for(int r=0;r<40;r++) for(int i=0;i<4;i++){
        uint64_t t0=now_ns(); uint64_t s=v[i].f(n); double d=(double)(now_ns()-t0)/1e6;
        if(d<v[i].best){v[i].best=d;v[i].sink=s;}}
    double b=v[0].best;
    for(int i=0;i<4;i++) printf("%-28s %6.3f ms  %5.2fx  (sink %llu)\n",
        v[i].nm,v[i].best,v[i].best/b,(unsigned long long)v[i].sink);
    return 0;
}
