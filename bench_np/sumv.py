import time, numpy as np
N=50000; IT=100
i=np.arange(N,dtype=np.int64); a=(i*7919)%1000
best=1e18;s=0
for _ in range(5):
    t0=time.perf_counter()
    for _ in range(IT):
        s=int(np.add.reduce(a))
    dt=(time.perf_counter()-t0)*1000
    if dt<best: best,s=dt,s
print(f"numpy add.reduce  {best:9.3f} ms  {s}")
