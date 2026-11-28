import time

n = 3000000
s = 0
t0 = time.perf_counter_ns()
for i in range(n):
    s += i * i
el = time.perf_counter_ns() - t0
print("sum=", s)
print("elapsed=", el, "ns")
