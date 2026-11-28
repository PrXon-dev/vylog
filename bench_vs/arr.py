import time

n = 10000000
a = [1, 2, 3, 4, 5, 6, 7, 8]
s = 0
j = 0
t0 = time.perf_counter_ns()
for i in range(n):
    s += a[j]
    j += 1
    if j == 8:
        j = 0
print("sum=", s)
print("elapsed=", time.perf_counter_ns() - t0, "ns")
