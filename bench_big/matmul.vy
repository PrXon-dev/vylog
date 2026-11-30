; matmul · 192x192 int64，程序化填充（LCG），与 C/Go/Rust 版逐字同算法
var N  = 560
var NN = 313600
var i  = 0
var j  = 0
var k  = 0
var s  = 0
var t  = 0
var ib = 0
var kb = 0
var A  = w[313600]
var B  = w[313600]
var C  = w[313600]
var seed = 12345

i = 0
while i < NN {
    seed = seed * 1103515245 + 12345
    A[i] = seed
    seed = seed * 1103515245 + 12345
    B[i] = seed
    i = i + 1
}

i = 0
while i < N {
    ib = i * N
    j = 0
    while j < N {
        s = 0
        k = 0
        while k < N {
            s = s + A[ib + k] * B[k * N + j]
            k = k + 1
        }
        C[ib + j] = s
        j = j + 1
    }
    i = i + 1
}
print C[0], C[123457], C[313599]
