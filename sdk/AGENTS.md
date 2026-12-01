# Vylog 64 —— 写程序用的说明书

这份文件写给要**用 Vylog 写程序**的人（或 AI agent）。读完这一份就够了，
不需要读运行时源码。

工具链在 `sdk/bin/`：

```
sdk/bin/vylog.exe <file.vy>                  解释执行（JIT）
sdk/bin/vylog.exe <file.vy> -aot=<out.exe>   全量编译成独立 exe
sdk/bin/vylog.exe <file.vy> -nocomp          关 JIT，纯解释
sdk/bin/vylog.exe <file.vy> -seg             打印段表
sdk/bin/vylog.exe <file.vy> -nostep          关计步（快 5~15%）
```

---

## 1. 这门语言是什么

**程序是一张格子表，主循环顺序走它。**

一格 64 字节：

```
[op:8][A:8][B:8][next:8][ver:8][true:8][false:8][aux:8]
```

走法固定：取 `op` → 执行 → 跳 `next`。`next` 由编译器预先填好，
所以"顺序执行"是一次**直接跳转**，不是循环里的分支预测。

这带来两个别的语言没有的性质：

- **位置是格号，不是地址。** 保存 `(格号, 版本)` 就能冻结整个程序状态。
- **表是可写的。** 程序运行期能 `emit` 新格子、`patch` 改已有的格子。

第二个是这门语言存在的理由——**没有任何别的语言把"主循环"暴露给程序员改。**

---

## 2. 十分钟上手

```vylog
; 注释用分号
print 1 + 2 * 3                    ; 7，优先级正常

var xs = [10, 20, 30]              ; 字面量数组
print len(xs), xs[1]               ; 3 20，len 是编译期常量

var s = 0
var i = 0
while i < len(xs) {
  s = s + xs[i]
  i = i + 1
}
print s                            ; 60
```

跑：`sdk\bin\vylog.exe hello.vy`

---

## 3. 语法速查

这一节是**完整清单**。37 个关键词，每个都实测过。

### 3.1 全部关键词

```
var  while  for  if  else  then  break  continue
print  len  cell  jump  goto  sys  par
emit  patch
sumv dotv addv am2v mulv axpyv maddv matmul minv maxv absv
fsumv fdotv faddv fmulv fsaxpy fscalev fmaddv gsumv
requires
```

### 3.2 变量

```vylog
var x = 0                  ; 标量
var a = u8[1000]           ; 字节数组，全零
var b = w[1000]            ; 64 位字数组，全零
var c = [1, 2, 3]          ; 字面量
var d = bit[1000]          ; 位数组（省内存，但每次访问 8 条指令）
```

**声明顺序就是槽号，从 0 开始数。** 前 6 个变量（槽 0~5）住寄存器，第 7 个（槽 6）起退回内存。

一行只能声明一个变量，`var a, b, c = 0` 是编译错误。

### 3.3 控制流

```vylog
if a < b { ... }
if a < b { ... } else { ... }

; 跳到标签的形式：条件为真时跳到 @x，跳过中间语句
if a == 1 then @x
print 88      ; 条件为真时这行被跳过
@x:
print 99

while i < n { ... }       ; 花括号必须有，不能省
for 条件 { }              ; 和 while 等价，没有三段式 for

break
continue

@label:
goto @label               ; 直接跳标签（编译期解析）
t = cell(@label)          ; 取标签的格号
jump t                    ; 跳变量里的格号
```

**`else` 只能配花括号，不能 `else @label`。** 实测报错。

**没有 `jump @label`。** 跳转只能 `jump <变量>`，目标必须是变量，
所以插入新语句不会静默断掉跳转。

### 3.4 运算

```vylog
+ - * / %                 ; 算术
== != < <= > >=           ; 比较
```

**比较结果不能当值用。** `c = a < b` 编译不过，比较只能出现在
`if` / `while` / `for` 的条件位置：

```vylog
if a < b { print 1 }      ; 对
c = a < b                 ; 错：编译错误
```

复合赋值全部支持：

```vylog
a += b    a -= b    a *= b    a /= b    a %= b
```

**没有位运算。** `&` `|` `^` `<<` `>>` 都不支持，写了会报
`expression expected`。要用移位就乘除 2 的幂，要用位掩码就用 `%`。

**标量没有浮点。** 浮点只在 `fsumv` 那组内核里。

> ⚠️ `var x = 1.5` **能编译通过、不报错，但 `print x` 什么都不输出**。
> 这是静默失败，不是语法错误。要检查的是：你的标量是不是被写成了小数。

### 3.5 输出

```vylog
print a                   ; 一个值
print a, b, c             ; 多个值，空格分隔
```

没有字符串字面量，`print "abc"` 编译错误。

### 3.6 程序即数据

```vylog
H = emit(op, A, B)        ; 追加一格，返回格号
patch H, 字段, 值          ; 改一格的一个字段
```

字段号（qword 下标）：`0=op 1=A 2=B 3=next 4=ver 5=true 6=false 7=aux`

**条件是 5/6，`jmp` 是 3。** 写错不报错，静默跳错地方。

### 3.7 向量内核（`batch` 核心）

两类签名，别混：

| 类型 | 签名 | 结果 |
|---|---|---|
| **归约** | `sumv(a,n)` `dotv(a,b,n)` `minv(a,n)` `maxv(a,n)` | **返回值** |
| **逐元素** | `addv(c,a,b,n)` `am2v(c,a,b,n)` `mulv(c,a,b,n)` `axpyv(c,a,b,n)` `maddv(c,a,b,n)` `absv(c,a,n)` `matmul(c,a,b,n)` | **写进 c，不返回值** |

逐元素那几个如果写成 `r = addv(c,a,b,n)`，`r` 拿到的是一个**垃圾值**
（内核留下的指针残数），不是结果。要读 `c`。

语义：

```vylog
sumv(a,n)        → a[0]+a[1]+...+a[n-1]
dotv(a,b,n)      → a·b
addv(c,a,b,n)    → c = a + b
am2v(c,a,b,n)    → c = a + b*2        (移位实现，和加法一样快)
mulv(c,a,b,n)    → c = a * b
axpyv(c,a,b,n)   → c = a * b
maddv(c,a,b,n)   → c += a * b
absv(c,a,n)      → c = |a|
matmul(c,a,b,n)  → n×n 方阵乘
```

浮点版前缀 `f`：`fsumv fdotv faddv fmulv fsaxpy fscalev fmaddv`。
GPU 版：`gsumv(a,n)`，数组 ≥ 4 MB 才走 GPU。

### 3.8 并行：`par`

```vylog
par for i < n {
  o[i] = a[i] * b[i]
}
```

编译成 `parfor` + `parend` 两格，中间的身体按块切给多个核。
每个核写**自己的那一段**，所以不能有跨迭代的数据依赖。

### 3.9 段

```vylog
<name requires a, b>
  ...
</name>
```

纯编译期的东西，只产生一张表（起始格、长度、依赖），运行时不占格。
`-seg` 打印这张表。


---

## 4. 性能纪律（违反会慢几倍）

### 纪律一：标量 ≤ 6 个

只有 6 个标量住寄存器（`NREG=6`）。第 7 个起每次读写多一次内存往返，
**慢约 2.3 倍**。

超过 6 个时：把冷数据（一次性的中间值、配置项）挪进数组。

### 纪律二：循环不变量提到循环外

```vylog
; 错：每轮都算一遍
while i < n {
  s = s + a[i] * K1 + K2
  i = i + 1
}

; 对：先算好
var kk = K2
while i < n {
  s = s + a[i]
  i = i + 1
}
```

### 纪律三：写成一格一动作

```vylog
; 差：三个中间赋值 = 三格
x = a
x = x * b
x = x + c

; 好：折叠成 madd
x = x + a * b
```

`x = x + k` 折叠成 `addi`，`x = x + a*b` 折叠成 `madd`。
**别拆开写。**

### 纪律四：数组元素别在循环里反复取

```vylog
; 错：每次 arr[i] 都是一次内存往返 + 掩码
while i < n {
  t = t + arr[i] * arr[i]
  i = i + 1
}

; 对：先取到标量
while i < n {
  v = arr[i]
  t = t + v * v
  i = i + 1
}
```

### 纪律五：别在热区 emit/patch

`emit` / `patch` 会让 JIT 区间失效，回退到解释速度。热循环里不要有它们。

---

## 5. 库：没有函数，只有"一段格子 + 一条约定"

**这门语言没有函数、没有调用帧、没有栈。**

"函数" = 表上连续的一段格子 + 槽号约定（ABI）。

```vylog
; ---- ABI：槽 3 = 返回格号，槽 4 = 参数a/结果，槽 5 = 参数b ----
var s0 = 0
var s1 = 0
var s2 = 0
var ra = 0        ; 槽 3
var a  = 0        ; 槽 4
var b  = 0        ; 槽 5
var L  = 0
var g1 = 0
var g3 = 0
var g5 = 0
var ex = 0

; ---- 库体：7 格 ----
L  = emit(lt, 4, 5)      ; +0: a < b ?  真->g3，假->g1
g1 = emit(lt, 5, 4)      ; +1: b < a ?
g3 = emit(sub, 5, 4)     ; +2: b -= a
     emit(jmp, 0, 0)     ; +3: 回 L
g5 = emit(sub, 4, 5)     ; +4: a -= b
     emit(jmp, 0, 0)     ; +5: 回 L
ex = emit(jmpi, 3, 0)    ; +6: 返回到槽 3

patch L,  5, g3          ; 真 -> b -= a
patch L,  6, g1          ; 假 -> 试 b < a
patch g1, 5, g5
patch g1, 6, ex
patch L+3, 3, L          ; +3 的 next -> L
patch L+5, 3, L

; ---- 调用 ----
ra = cell(@after)        ; 记住"回来时站哪"
a = 48
b = 18
jump L                   ; 跳进库

@after:
print a                  ; 6
```

### 三个动作

| 动作 | 写法 | 作用 |
|---|---|---|
| 造一格 | `H = emit(op, A, B)` | 追加一格，返回格号 |
| 补跳转 | `patch(格号, 字段, 值)` | 事后填目标 |
| 返回 | `emit(jmpi, 槽号, 0)` | 跳到槽里的格号 |

`patch` 的字段是**字偏移**（qword 下标）：

```
0=op  1=A  2=B  3=next  4=ver  5=true  6=false  7=aux
```

`L+3` = "L 往后第 3 格"。

**注意：条件跳转的目标在 5/6 字段，无条件 `jmp` 的目标在 3 字段。**
写错不报错，会静默跳错地方。

### 三条硬约束

1. **ABI 槽必须在前 6 个变量里。** 第 7 个起退化成 scratch 内存地址，
   ABI 静默失效。先声明 ABI 槽，再声明临时变量。
2. **`emit` 的操作码必须是编译期字面量。** `emit(op, ...)` 用变量是编译错误。
   要动态操作码，先 `emit(0,0,0)` 占位，再 `patch H, 0, op`。
3. **`patch` 的值参数不接受带下标的表达式。** `patch c, 0, buf[0]-48` 是
   编译错误。先落进标量。

### 数组传给库

不能用 `ldax`（`a[i]` 的基址是编译期常量）。要用**指针槽**：

```vylog
var ptr  = 0     ; 当前指针
var endp = 0     ; 结尾指针

ptr  = arr
endp = arr + n
ra   = cell(@done)
jump sumH
@done:
print acc
```

库内部用 `ldw`/`stw`（运行期地址）。

### 库调用库

`ra` 只有一个，调子库前先存起来：

```vylog
quadH = emit(mov, 3, 0)     ; saver = ra       ← 存返回地址
        emit(ldi, 0, 0)     ; ra = <格号>       ← patch B 字段
        emit(jmp, 0, 0)     ; jump sqH
        emit(mov, 2, 1)     ; r1: x = acc
        ...
patch quadH+1, 2, quadH+3   ; ldi 的数值在 B 字段，不是 A
```

---

## 6. 跨文件

**编译期没有 import。** 但运行期可以：把另一个文件当**数据**读进来，
解析成操作码，再 `emit` 成格子。

库文件（纯数据，每行 `op A B`）：

```
2 1 2
6 1 2
33 0 0
```

加载器（实测输出 `22 190 192 81`）：

```vylog
while i < n {
    ch = buf[i]
    if ch == 10 {                    ; 换行 = 一行结束
        cur = emit(0, 0, 0)          ; 先占位
        patch cur, 0, op
        patch cur, 1, A
        patch cur, 2, B
        if have > 0 { patch prev, 3, cur }
        if have < 1 { first = cur }
        prev = cur
        have = 1
        op = 0
        A  = 0
        B  = 0
        fld = 0
    }
    if ch == 32 { fld = fld + 1 }    ; 空格 = 换字段
    if ch >= 48 {
        if ch <= 57 {
            if fld == 0 { op = op * 10 + (ch - 48) }
            if fld == 1 { A  = A  * 10 + (ch - 48) }
            if fld == 2 { B  = B  * 10 + (ch - 48) }
        }
    }
    i = i + 1
}

ra = cell(@done)
x  = 9
jump first
@done:
print acc
```

**生成区上限 4096 格**（静态表 16384）。

---

## 7. 输入输出：`sys`

语言层只有整数运算，**`sys` 是唯一通向操作系统的门**。

**编号必须是字面量**——`sys(1+0, ...)` 是编译错误。一格的语义不能在运行期变。

### 文件（8..12）

| 编号 | 调用 | 参数 | 返回 |
|---|---|---|---|
| 8 | `fopen` | `(path, len, mode)` | 句柄，失败 -1 |
| 9 | `fread` | `(fh, buf, len)` | 读到的字节数，EOF 是 0 |
| 10 | `fwrite` | `(fh, buf, len)` | 写出的字节数 |
| 11 | `fclose` | `(fh)` | 0 |
| 12 | `fsize` | `(fh)` | 文件字节数（只低 32 位） |

**`mode`**：`0` 读（必须存在）｜`1` 覆写（截断）｜`2` **追加**（不截断）

> mode=2 以前会落进 `CREATE_ALWAYS` 而**静默清空文件**。已修复。

### 输出

| 编号 | 调用 | 参数 |
|---|---|---|
| 13 | `write` | `(buf, len)` → stdout |
| 14 | `eprint` | `(buf, len)` → stderr |

### 文件管理（15..16）

| 编号 | 调用 | 参数 | 返回 |
|---|---|---|---|
| 15 | `fremove` | `(path)` | 成功 1，失败 0 |
| 16 | `frename` | `(oldpath, newpath)` | 成功 1，失败 0 |

### 网络（0..7）

| 编号 | 调用 | 参数 |
|---|---|---|
| 0 | `WSAStartup` | 忽略 |
| 1 | `socket` | `(af, type, proto)` |
| 2 | `bind` | `(fd, port)` |
| 3 | `listen` | `(fd, backlog)` |
| 4 | `accept` | `(fd)` |
| 5 | `recv` | `(fd, buf, len)` |
| 6 | `send` | `(fd, buf, len)` |
| 7 | `closesocket` | `(fd)` |

### 三条必须知道的

- **没有字符串字面量。** 文件名只能逐字节拼进 `u8[]`。
- **顺序读写，没有 seek。** 要跳到别处就重新 `fopen`。
- **`sys` 不进 JIT。** 遇到它整段回退解释器——但 I/O 本来就在循环外。

### 处理多个文件

句柄可以同时开多个（`fh1`、`fh2` 各自独立）。典型形状：

```vylog
; 边读边写
fin  = sys(8, path_in,  len_in,  0)
fout = sys(8, path_out, len_out, 1)
while n > 0 {
    n = sys(9, fin, buf, 65536)
    if n > 0 {
        m = sys(10, fout, buf, n)
    }
}
i = sys(11, fin)
i = sys(11, fout)
```

**读大文件**：按 64 KB 分块循环，`fread` 返回 0 就是 EOF。
**写大文件**：先拼好再 `fwrite`，不要一字节一字节写。

---

## 8. 向量单元：`batch`

格子擅长**顺序**。纯逐元素的活交给第二个核心。

```vylog
var N = 50000
var a = w[50000]
var b = w[50000]
var c = w[50000]

var s = sumv(a, N)                  ; 求和
var d = dotv(a, b, N)               ; 点积
var m = minv(a, N)
var x = maxv(a, N)
var r = addv(c, a, b, N)            ; c = a + b
```

浮点版本前缀 `f`：`fsumv` / `fdotv` / `faddv` / `fmulv` / `fsaxpy` / `fscalev` / `fmaddv`。

**GPU 归约**：`gsumv(a, N)`。数组 ≥ 4 MB 才走 GPU，否则回退 AVX2。
适用于"一次上传、多次内核"（迭代求解、训练循环），**单次调用必输**。

---

## 9. 段：给自己的程序排版

```vylog
<server requires config>
...
</server>
```

段是**纯编译期的**：只产生一张表（起始格、长度、依赖），运行时不多一格。
依赖是**声明的**，不是推导的——写 `requires` 就是写一条能被检查的注释。

用 `-seg` 打印整张段表。

---

## 10. 编译成独立 exe

```
vylog.exe prog.vy -aot=prog.exe
```

产出 PE64，不依赖运行时。启动成本从 ~16 ms 降到 ~1 ms。

---

## 11. 调试

**程序不输出？** 先看 `[2] compile-time defences` 是不是全 PASS。
再确认没有 `stop reason: 3`（非法操作码）——那通常是跳进了未生成的格。

**输出为空但步骤数正常？** 检查 `print` 的变量是不是被后续赋值覆盖了。
`sys(11, fh)` 的返回值经常这样毁掉一个变量——**换个变量接**。

**ABI 静默失效？** 数一下 ABI 槽是不是前 6 个 `var`。

**跳转跳到错地方？** 检查 `patch` 的字段号：条件是 5/6，`jmp` 是 3。

---

## 12. 一张速查表

| 想干什么 | 写法 |
|---|---|
| 造一格 | `H = emit(op, A, B)` |
| 改一格 | `patch H, 字段, 值` |
| 返回 | `emit(jmpi, 槽, 0)` |
| 取标签格号 | `t = cell(@label)` |
| 跳转 | `jump 变量` |
| 平台跳转 | `t = cell(@x)` + `jump t` |
| 数组长度 | `len(arr)` |
| 打开文件 | `sys(8, path, len, mode)` |
| 追加 | `sys(8, path, len, 2)` |
| 写 stdout | `sys(13, buf, len)` |
| 写 stderr | `sys(14, buf, len)` |

**不支持，别试**：

| 不支持 | 替代 |
|---|---|
| `for i:=0; i<n; i++` | `while` / `for 条件` |
| `arr = [0]*1000` | `var arr = u8[1000]` |
| `jump @label` | `t = cell(@label)` + `jump t` |
| 字符串字面量 | 逐字节拼 `u8[]` |
| 浮点标量 | 用 `fsumv` 那组批量函数 |
| 函数/栈 | 库（一段格子 + ABI） |
| 对象 | 平行数组 + 下标当句柄 |
