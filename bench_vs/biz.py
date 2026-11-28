import time

n = 2000000
total = 0
t0 = time.perf_counter_ns()
for i in range(n):
    tmp = i * 37 + 11
    amt = tmp - (tmp // 100) * 100
    if amt < 20:
        total += amt * 3
    if amt < 50:
        total += amt * 2
    if amt < 80:
        total += amt
    if amt > 90:
        total += 5
    total += 7
print("total=", total)
print("elapsed=", time.perf_counter_ns() - t0, "ns")
