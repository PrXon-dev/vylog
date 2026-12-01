import os
body = """  a[i] = i*i
  a[i] = a[i]*3
  a[i] = a[i] + 7
  a[i] = a[i]*5
  a[i] = a[i] + i
"""
for n,arr in ((1000000,1048576),(2000000,2097152),(3000000,3145728)):
    par=f"""var n = {n}
var i = 0
var a = w[{arr}]
par for i < n {{
{body}}}
var k = 0
i = 0
while i < n {{ k = k + a[i]  i = i + 1 }}
print k
"""
    seq=par.replace("par for i < n {","i = 0\nwhile i < n {").replace(body, body+"  i = i + 1\n")
    open(f'bench_mix/sw/p{n}.vy','w').write(par)
    open(f'bench_mix/sw/s{n}.vy','w').write(seq)
print('ok')
