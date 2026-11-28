; ---- diff 模式：跑到一半「删掉」一段代码，再「插回」 ----
;
; 没有删除指令，也不需要：patch 前一格的 next 指过这一段 = 删掉；
; 指回段头 = 插回。格子还在表里，只是暂时不可达。
;
;   加   -> emit        往表尾长一格
;   改   -> patch 字段   改任意字段
;   删   -> patch next  指过这一段
;   插回 -> patch next  指回段头
;
; 跳板必须是 jmp 格，不能是 nop：
; h_nop 用的是「当前格+1」，根本不读 next 字段，patch 它没用。
;
; 三个阶段共用同一个循环体，只是 ent 的 next 被改写：
;   A 段开着  300000 轮 × 2000 = 600000000
;   B 段删掉  300000 轮 × 0    = 0
;   C 段插回  300000 轮 × 2000 = 600000000
;   合计 1200000000
var acc = 0
var i = 0
var n = 300000
var ent = 0
var h0 = 0
var resume = 0
var lt = 0
var ext = 0

; ---- 循环体 ----
ent = emit(jmp, 0, 0)        ; 跳板：next 默认 = h0
h0 = emit(addi, 0, 1000)     ; 段内第 1 格
emit(addi, 0, 1000)          ; 段内第 2 格
resume = emit(jmp, 0, 0)     ; 段后跳板，next 默认 = i+=1
emit(addi, 1, 1)             ; i += 1
lt = emit(lt, 1, 2)          ; i < n ?   （槽 2 = n；写成 0 会变成 i < acc，永不退出）
patch lt, 5, ent             ; 真 -> 回跳板
ext = emit(jmp, 0, 0)        ; 假 -> 阶段出口
patch lt, 6, ext

; ---- 阶段 A：段开着，跑完去 setupB ----
patch ext, 3, cell(@setupB)
i = 0
jump ent

; ---- 阶段 B：删掉段 ----
@setupB:
patch ent, 3, resume         ; ent.next 指过整个段 = 删除
patch ext, 3, cell(@setupC)
i = 0
jump ent

; ---- 阶段 C：插回段 ----
@setupC:
patch ent, 3, h0             ; ent.next 指回段头 = 插回
patch ext, 3, cell(@exitz)
i = 0
jump ent

@exitz:
print acc
