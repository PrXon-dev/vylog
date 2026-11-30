; ---------------------------------------------------------------
; ex3_lib.vy  ——  做东西给别人调用：一个可复用的数组统计库
;
; 本文件 = 库头（ABI）+ 库体（emit/patch 序列）+ 自测调用。
; 别人想用这个库，照抄三段即可，不需要链接、不需要头文件。
;
; 跑法：  .\src\vylog.exe ex3_lib.vy
; 期望：  output:199 91
;
; ---- ABI v1 ----
;   槽 0  ra    返回格号。调用方写 cell(@lbl)，库尾 jmpi 0 跳回
;   槽 1  acc   累加器 / 返回值
;   槽 2  ptr   数组当前指针（调用方初始化成「数组名」）
;   槽 3  endp  数组末尾后一位（调用方写「数组名 + 长度」）
;   槽 4  cur   库内部读出的当前元素
;
; 两个约束，都是硬性的：
;   1. 槽 0..4 必须是常驻寄存器。NREG=6，所以寄存器变量总数 ≤ 6
;      （含库自己用的），否则第 7 个起退回内存，emit 的槽号就变成
;      内存地址常数，ABI 立刻失效。
;   2. 数组必须用「指针槽」传，不能用 ldax —— ldax 的基址是
;      编译期常量，库拿不到运行期数组。ldw/stw 才是运行期地址。
; ---------------------------------------------------------------

var ra   = 0        ; 槽 0  返回格号
var acc  = 0        ; 槽 1  结果
var ptr  = 0        ; 槽 2  当前指针
var endp = 0        ; 槽 3  结尾指针
var cur  = 0        ; 槽 4  当前元素
var lim  = 0        ; 槽 5  剩余寄存器，给调用方算长度用

var sumH = 0        ; 库句柄（退回内存，存格号，用 jump 跳过去）
var maxH = 0

; ================= 库体 1：SUM =================
; acc = *ptr 累加到 endp 为止
sumH = emit(ldi, 1, 0)      ; +0: acc = 0
       emit(ldi, 4, 0)      ; +1: cur = 0（先给个值，避免读未初始化）
       emit(jmp, 0, 0)      ; +2: 进循环条件
       emit(lt, 2, 3)       ; +3: ptr < endp ?  真进体，假返回
       emit(ldw, 4, 2)      ; +4: cur = *ptr
       emit(add, 1, 4)      ; +5: acc += cur
       emit(addi, 2, 1)     ; +6: ptr += 1
       emit(jmp, 0, 0)      ; +7: 回条件
       emit(jmpi, 0, 0)     ; +8: 返回

patch sumH+2, 3, sumH+3     ; 跳到条件
patch sumH+3, 5, sumH+4     ; ptr<endp 为真 -> 循环体
patch sumH+3, 6, sumH+8     ; 为假 -> 返回
patch sumH+7, 3, sumH+3

; ================= 库体 2：MAX =================
; acc = *ptr 的最大值，元素要求非负
maxH = emit(ldi, 1, 0)      ; +0: acc = 0
       emit(ldi, 4, 1)      ; +1: cur = 1（占位）
       emit(jmp, 0, 0)      ; +2: 进条件
       emit(lt, 2, 3)       ; +3: ptr < endp ?
       emit(ldw, 4, 2)      ; +4: cur = *ptr
       emit(lt, 1, 4)       ; +5: acc < cur ? 真更新
       emit(mov, 1, 4)      ; +6: acc = cur
       emit(addi, 2, 1)     ; +7: ptr += 1
       emit(jmp, 0, 0)      ; +8: 回条件
       emit(jmpi, 0, 0)     ; +9: 返回

patch maxH+2, 3, maxH+3
patch maxH+3, 5, maxH+4
patch maxH+3, 6, maxH+9
patch maxH+5, 5, maxH+6
patch maxH+5, 6, maxH+7
patch maxH+8, 3, maxH+3

; ================= 自测：调用方 =================
var arr = [17, 4, 91, 23, 8, 56]
var n   = 6

print sumH
print maxH
lim  = arr + n
ptr  = arr
ra   = cell(@ok1)
jump sumH
@ok1:
print acc                 ; 199

ptr  = arr
ra   = cell(@ok2)
jump maxH
@ok2:
print acc                 ; 91
