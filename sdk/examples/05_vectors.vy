; 向量单元
var N = 1000
var a = w[1000]
var b = w[1000]
var c = w[1000]
var i = 0

while i < N {
    a[i] = i
    b[i] = 2
    i = i + 1
}

print sumv(a, N)         ; 0+1+...+999 = 499500
print maxv(a, N)         ; 999
print minv(a, N)         ; 0
