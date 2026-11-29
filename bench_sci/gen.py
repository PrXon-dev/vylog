import os
def lit(v): return '[' + ','.join(str(x) for x in v) + ']'
def w(n, t):
    t = t.replace('\r\n', '\n').replace('\n', '\r\n')
    open('bench_sci/'+n, 'w', encoding='utf-8', newline='').write(t)

# 同一份程序分别以 R=1 与 R=1000 存盘。两次运行之差 /999 就是单次内核成本，
# 这样能抵掉 JIT 编译与一次性初始化，和 C/numpy 的 per-call 口径对齐。
def variants(base):
    t = open('bench_sci/'+base+'.vy', encoding='utf-8', newline='').read()
    for tag, R in (('_r1', 1), ('_r1000', 1000)):
        w(base+tag+'.vy', t.replace('var R = 100', 'var R = %d' % R))

# 与 sci_np.py / sci.c 同数据同规模。
# Vylog 没有"单次调用"概念：格子表就是一个程序。为了和 C/numpy 的
# per-call 对比等价，用例自带外层 R 次重复循环，然后取 R=1 与 R=100
# 两次运行之差 /99 得到单次内核成本（抵消掉 JIT 编译与一次性初始化）。
N_DOT, N_RED, N_PRE, N_SAX, N_CONV = 4000, 8000, 4000, 2500, 4000

# ---------- dot ----------
N=N_DOT
a=[(i*37+11)%1000 for i in range(N)]
b=[(i*91+7)%1000 for i in range(N)]
w('dot.vy', f"""var N = {N}
var R = 100
var r = 0
var i = 0
var s = 0
var A = {lit(a)}
var B = {lit(b)}
for r < R {{
  i = 0
  for i < N {{
    s = s + A[i] * B[i]
    i = i + 1
  }}
  r = r + 1
}}
print s
""")
variants('dot')

# ---------- reduce ----------
N=N_RED
a=[(i*37+11)%1000 for i in range(N)]
w('reduce.vy', f"""var N = {N}
var R = 100
var r = 0
var i = 0
var s = 0
var A = {lit(a)}
for r < R {{
  i = 0
  for i < N {{
    s = s + A[i]
    i = i + 1
  }}
  r = r + 1
}}
print s
""")
variants('reduce')

# ---------- prefix ----------
N=N_PRE
a=[(i*37+11)%1000 for i in range(N)]
w('prefix.vy', f"""var N = {N}
var R = 100
var r = 0
var i = 0
var s = 0
var A = {lit(a)}
var P = {lit([0]*N)}
for r < R {{
  i = 0
  for i < N {{
    s = s + A[i]
    P[i] = s
    i = i + 1
  }}
  r = r + 1
}}
print P[N-1]
""")
variants('prefix')

# ---------- saxpy ----------
# Y 是累加目标，重复跑会掩盖前一轮，所以基准数组单独放 Y0，每轮从 Y0 重算。
N=N_SAX; K=7
x=[(i*37+11)%1000 for i in range(N)]
y=[(i*91+7)%1000 for i in range(N)]
w('saxpy.vy', f"""var N = {N}
var R = 100
var r = 0
var K = {K}
var i = 0
var s = 0
var X = {lit(x)}
var Y0 = {lit(y)}
var Y = {lit([0]*N)}
for r < R {{
  i = 0
  for i < N {{
    Y[i] = K * X[i] + Y0[i]
    i = i + 1
  }}
  r = r + 1
}}
i = 0
for i < N {{
  s = s + Y[i]
  i = i + 1
}}
print s
""")
variants('saxpy')

# ---------- conv ----------
N=N_CONV
a=[(i*37+11)%1000 for i in range(N)]
w('conv.vy', f"""var N = {N}
var R = 100
var r = 0
var i = 0
var s = 0
var A = {lit(a)}
var C = {lit([0]*N)}
for r < R {{
  i = 0
  for i < N - 4 {{
    C[i] = A[i] + 2 * A[i + 1] + 3 * A[i + 2] + 2 * A[i + 3] + A[i + 4]
    i = i + 1
  }}
  r = r + 1
}}
i = 0
for i < N - 4 {{
  s = s + C[i]
  i = i + 1
}}
print s
""")
variants('conv')
print('generated')
