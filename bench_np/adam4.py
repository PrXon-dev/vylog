import sys,time
def run_np(iters,n):
    import numpy as np
    i=np.arange(n,dtype=np.int64)
    w=(i*7919)%1000
    g=(i*104729)%1000
    m=np.zeros(n,dtype=np.int64); v=np.zeros(n,dtype=np.int64)
    t0=time.perf_counter()
    for _ in range(iters):
        m=(9*m+g)//10
        v=(999*v+g*g)//1000
        w=w+(m//10+v//1000)
    return (time.perf_counter()-t0)*1000,int(w[0]),int(w[-1])
def run_py(iters,n):
    w=[(i*7919)%1000 for i in range(n)]
    g=[(i*104729)%1000 for i in range(n)]
    m=[0]*n; v=[0]*n
    t0=time.perf_counter()
    for _ in range(iters):
        for i in range(n):
            m[i]=(9*m[i]+g[i])//10
            v[i]=(999*v[i]+g[i]*g[i])//1000
            w[i]=w[i]+(m[i]//10+v[i]//1000)
    return (time.perf_counter()-t0)*1000,w[0],w[n-1]
if __name__=="__main__":
    iters=int(sys.argv[1]);n=int(sys.argv[2]);mode=sys.argv[3] if len(sys.argv)>3 else "np"
    best=1e18;a=b=0
    for _ in range(5):
        dt,a2,b2=(run_np if mode=="np" else run_py)(iters,n)
        if dt<best: best,a,b=dt,a2,b2
    print(f"{mode:>4} iters={iters} n={n}  {best:9.3f} ms  {a} {b}")
