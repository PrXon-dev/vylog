body = """  a[i] = i*i
  a[i] = a[i]*3
  a[i] = a[i] + 7
  a[i] = a[i]*5
  a[i] = a[i] + i
"""
for n in (1000, 100000, 500000, 2000000, 4000000):
    par=f"""var n = {n}
var i = 0
var a = w[4194304]
par for i < n {{
{body}}}
var k = 0
i = 0
while i < n {{ k = k + a[i]  i = i + 1 }}
print k
"""
    seq=par.replace("par for i < n {","i = 0\nwhile i < n {").replace(body, body+"  i = i + 1\n")
    open(f'bench_mix/sw/P{n}.vy','w').write(par)
    open(f'bench_mix/sw/S{n}.vy','w').write(seq)
print('ok')
