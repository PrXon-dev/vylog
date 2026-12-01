# Vylog 64 —— 把主循环交到你手里

一门把「解释器/编译器查表分发」的过程摊开给程序员的语言。

程序不是 AST，不是对象图，是**一张 64 字节一格的表**。主循环只做三件事：取 `op`、执行、跳到 `next`。`next` 由编译器预先填好，所以「顺序执行」是一次**直接跳转**，不是循环里的分支预测。

用 FASM 写的 Windows x64 运行时，单文件、零依赖、手写 `kernel32.dll` 导入表，直接产出 PE64。

```
$ sdk\bin\vylog.exe sdk\examples\01_hello.vy
  output:7 3 20 60
```

---

## 它是什么

```
一格 = 64 字节

+0   op      操作码
+8   A       操作数 / 槽号
+16  B       操作数 / 槽号
+24  next    下一格（编译器填好的直接跳转）
+32  ver     版本号（每次改写 +1）
+40  true    条件为真时去哪
+48  false   条件为假时去哪
+56  aux     备用字段
```

三件别的语言做不到的事：

**1. 位置是格号，不是地址。** 保存一个 `(格号, 版本)` 就能冻结整个程序状态。断点续传、时间旅行、进程迁移是同一条指令。

**2. 表是可写的。** 程序运行期能 `emit` 新格子、`patch` 改旧格子。热路径可以就地变形状，不需要重新编译整个程序。

**3. 没有函数、没有栈、没有对象。** 「函数」是一段格子加一条槽号约定，参数和返回格号全在寄存器里，一次内存往返都没有。

---

## 快速开始

### 用现成的（不需要编译任何东西）

```
sdk\bin\vylog.exe sdk\examples\01_hello.vy
```

`sdk/` 里是完整的开发环境：`AGENTS.md` 语言说明书、解释器 + 编译器、六个跑得通的例子。

### 从源码重建运行时

```bash
python build.py                                # 把 src/*.asm 拼成一份
tools/FASM.EXE src/vylog_all.asm src/vylog.exe # 汇编成 PE64
src/vylog.exe ex1_basics.vy
```

需要 Python 3 和 FASM 1.73.x（`tools/FASM.EXE` 已随仓库提供）。

### 跑网站

```bash
cd site
npm install
npm run dev      # http://localhost:5173
npm run build    # 静态产物在 site/dist/
```

React 18 + Vite 5 + Tailwind 3 + shadcn/ui。

---

## 语言

长得像 JS 和 Go 的混合体，只有整数和数组。

```vylog
print 1 + 2 * 3                    ; 7

var xs = [10, 20, 30]
print len(xs), xs[1]               ; 3 20

var s = 0
var i = 0
while i < len(xs) {
  s = s + xs[i]
  i = i + 1
}
print s                            ; 60
```

`function` 不是关键字。库 = 一段格子 + 一条约定（槽 3 = 返回格号，槽 4 = 参数 a/结果，槽 5 = 参数 b）：

```vylog
var s0 = 0              ; 占位，让下面几项落在槽 3 之后
var s1 = 0
var s2 = 0
var ra = 0              ; 槽 3：返回格号
var a  = 0              ; 槽 4：参数 a / 结果
var b  = 0              ; 槽 5：参数 b
var L  = 0
var g1 = 0
var g3 = 0
var g5 = 0
var ex = 0

L  = emit(lt, 4, 5)     ; a < b ?
g1 = emit(lt, 5, 4)     ; b < a ?
g3 = emit(sub, 5, 4)    ; b -= a
     emit(jmp, 0, 0)
g5 = emit(sub, 4, 5)    ; a -= b
     emit(jmp, 0, 0)
ex = emit(jmpi, 3, 0)   ; 按槽 3 跳回调用点

patch L,  5, g3         ; 真分支
patch L,  6, g1
patch g1, 5, g5
patch g1, 6, ex
patch L+3, 3, L         ; 两条回边
patch L+5, 3, L

ra = cell(@after)       ; 返回地址 = 这一格的格号
a = 48
b = 18
jump L                  ; 调用

@after:
print a                 ; 6
```

完整可跑版本见 [`sdk/examples/02_lib.vy`](sdk/examples/02_lib.vy)。

完整语法、性能纪律、库与跨文件、`sys` 输入输出、向量单元、段表 —— 见 [`sdk/AGENTS.md`](sdk/AGENTS.md) 与 [`TUTORIAL.md`](TUTORIAL.md)。

### 四条性能纪律

| 纪律 | 原因 |
|---|---|
| 标量 ≤ 6 个 | 前 6 个住寄存器，第 7 个起退回内存，慢约 2.3 倍 |
| 不变量提到循环外 | 循环体内不重复计算 |
| 一格一动作 | `x = x + a*b` 折叠成一条 `madd`，别拆成三格 |
| 数组先取到标量 | 别让 `arr[i]` 参与每次运算，每次都是内存往返 |

---

## 跑分

同一台机器、同一份算法、同一把尺子（QPC 纳秒），取多次运行的中位数。
环境：Intel Core 5 205H（4P + 4E），DDR5，Windows 11。

### 对 C 的倍数（越小越接近）

| 用例 | Vylog-JIT / C | 说明 |
|---|---|---|
| 数组遍历 `arr` | **0.98×** | 内存墙，指令差距被延迟吃掉 |
| 归约求和 `sum` | 1.31× | 纯算术 |
| 计算核心 `core` | 1.51× | 6 链 LCG |
| 真实业务分支 `biz` | 1.89× | 每轮 4 个分支 |

### 对其它语言（四用例几何平均，相对 Vylog 的倍数）

> 数字 > 1 表示比 Vylog 快。数据源：`bench_vs/result_seven.json`。

| 实现 | 相对 Vylog | 备注 |
|---|---|---|
| Go 1.27 | 1.31× 快 | 四项都比我们快 |
| Rust | 1.25× 快 | `core` 上快 3×，其余接近 |
| **Vylog (JIT)** | **1.00** | 基准 |
| LuaJIT | 2.9× 慢（均值） | 但 `biz` 上快我们约 11×；`sum`/`arr` 上慢 1.5~6× |
| Node (V8) | ~50× 慢 | |
| CPython 3.12 | ~110× 慢 | |

Vylog 的强项在**结构**而不是单点算力：运行期改代码（diff / emit / patch）、把格号当程序位置保存、热区拖动编译 —— 这些场景里其它语言必须退回解释器写 `switch(table[pc])`，见 [`bench_vs/DESIGN.md`](bench_vs/DESIGN.md)。

跑分套件在 `bench_vs/`、`bench_mix/`、`bench_web/`、`bench_np/`、`bench_sci/` 等目录，每个都有 `run_*.sh` 或 `all_*.py`。

---

## 两种运行模式

| 模式 | 命令 | 启动 | 适用 |
|---|---|---|---|
| 解释 + JIT | `vylog.exe x.vy` | ~16 ms | 开发、交互、动态生成代码 |
| AOT 全量编译 | `vylog.exe x.vy -aot=x.exe` | ~1 ms | 生产部署，不依赖运行时 |

其他开关：`-nocomp` 关 JIT 纯解释、`-seg` 打印段表、`-nostep` 关计步（快 5~15%）。

---

## 仓库结构

```
src/           FASM 运行时源码（词法、编译、JIT、AOT、浮点、SIMD、GPU）
  build.py     把 20 多个 .asm 拼成一份 vylog_all.asm
sdk/           开发环境：bin/ + AGENTS.md + examples/
  bin/          vylog.exe（解释器 + 编译器）、FASM.EXE
  examples/     六个实测跑通的例子
site/          React + shadcn 介绍站
bench*/        基准测试套件（对 C/Go/Rust/Node/Python/LuaJIT/NumPy）
tools/         FASM.EXE
```

---

## 状态

实验性项目，语言和运行时都在演进中。已实测通过的能力：多文件 `import`、文件读写追加删除重命名、stdout/stderr 分离、TCP、AVX2 向量单元、段表、AOT 编译、运行期 emit/patch 自修改。

尚未完成的：浮点数的完整语义、GPU 后端只有 `gsumv` 一个内核真正可用、多租户共享内核还在原型阶段。

---

## License

MIT
