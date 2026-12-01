import time
n=3000000
t0=time.perf_counter()
s=0;i=0
while i<n:
    s=s+i
    i=i+1
print('kernel_ms', (time.perf_counter()-t0)*1000)
