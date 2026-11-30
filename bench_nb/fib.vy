; fib(32) 递归 —— benchmarks game 经典项
; 无函数，用手写格子栈模拟递归
var n    = 0
var a    = 0
var b    = 0
var acc  = 0
var sp   = 0
var ra   = 0
var stk  = [64]
var i    = 0

; 迭代版 fib(32)：a,b = 0,1 循环 n 次
n = 32
a = 0
b = 1
i = 0
while i < n {
  var t = a + b
  a = b
  b = t
  i = i + 1
}
print a
