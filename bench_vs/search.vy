; ---- 运行期造程序、立刻跑：候选内核搜索 ----
; 每个候选是一次 countdown 循环，块与块之间用 patch 串成一条链：
;   [块头] cnt=0 ; [循环体] acc += k ; cnt += 1 ; cnt<n ? 循环体 : 下一个候选
; 全部在运行时生成；32 个块首尾相接，链尾是运行期生成的 out/halt。
; 生成完从 first 跳进去跑 —— 这条链在编译期并不存在。
;
; Go 侧要拿到同样能力只有两条路：
;   (a) 写解释器 —— 每步多一次查表分派（bench_vs/interp.go）
;   (b) 生成 .go 源文件再 go build —— 每个候选一次完整编译
;
; 注意真分支必须跳「循环体」而不是「块头」，否则每轮都把 cnt 清零。
var acc = 0
var cnt = 0
var n = 20000
var k = 0
var head = 0
var body = 0
var lt = 0
var first = 0
var lastlt = 0
var tail = 0

for k < 32 {
    head = emit(ldi, 1, 0)        ; 块头：cnt = 0，每次进块只走一次
    if k == 0 {
        first = head
    }
    if k > 0 {
        patch lastlt, 6, head     ; 上一个候选的出口 -> 本块头
    }
    body = emit(addi, 0, 1)       ; 循环体：acc += <本候选常数>
    patch body, 2, k
    emit(addi, 1, 1)              ; cnt += 1
    lt = emit(lt, 1, 2)           ; cnt < n ?
    patch lt, 5, body             ; 真 -> 循环体（跳过 cnt 清零）
    lastlt = lt
    k = k + 1
}
tail = emit(out, 0, 0)
emit(halt, 0, 0)
patch lastlt, 6, tail
jump first
