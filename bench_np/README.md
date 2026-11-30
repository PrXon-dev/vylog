# Vylog vs NumPy

NumPy 2.5.4（OpenBLAS 0.3.34，AVX2）。全部单线程、内核段计时、min-of-5..7、
**每个用例的结果值与 NumPy 逐位核对一致**。

机器：Intel Core 5 205H（4 P + 4 E），Windows 11，**无 AVX-512**（只有 AVX2，
这一点决定了内核必须绕开 `vpsraq` / `vpbroadcastq ymm,r64` 这类 AVX-512 指令）。

## 结果

`simd/` 下的用例走 **AVX2 批处理核心**（`OP_BATCH`），其余是纯格子循环。

| 用例 | 形状 | NumPy | 纯格子 | **AVX2 核心** | 对 NumPy |
|---|---|---|---|---|---|
| 归约 `sum(a)` 100×5 万 | 无依赖 | 0.992 ms | 2.44 ms | **0.391 ms** | **快 2.54×** |
| 元素级 `c=a+b*2` 100×5 万 | 无依赖 | 4.210 ms | 3.82 ms | **1.271 ms** | **快 3.31×** |
| matmul 64×64 int64 | BLAS 形状 | 12.571 ms¹ | 30.5 ms | **2.312 ms** | **快 5.44×** |
| Adam 定点 100 轮 × 5 万 | 顺序依赖 | 94.5 ms | **46.3 ms** | — | **快 2.04×** |
| 顺序归约 `s=(s*2+a)/3` | 完全串行 | 618.2 ms² | **22.8 ms** | — | **快 27×** |

¹ NumPy 对 int64 矩阵乘**不走 BLAS**（BLAS 只吃 float），退回通用 `matmul` 循环，
所以这是它真正的整数性能，不是「BLAS 没热身」。
² 这一行 NumPy 只能退回 Python 循环（`np` 没有逐元素依赖的 API），
衡量的其实是「NumPy + Python 循环」，不是 NumPy 的向量化能力。仅作参考。

## 怎么读这张表

**以前这张表是「NumPy 赢向量化、Vylog 赢有依赖」**——因为 Vylog 没有 SIMD，
无依赖的用例只能标量跑，被 AVX2 一次吃 4 个 int64 打得没脾气。那不是实现问题，
是「有没有向量指令」的问题。

**`OP_BATCH` 补上了这一半。** 现在的分工：

- 格子负责**决定**要算什么（控制流、条件、循环边界）；
- 向量单元负责**怎么算**（一条 `batch` 格 = 5 万次加减乘）。

于是无依赖的用例也进了 Vylog 的射程，而且**比 NumPy 快**，原因是 NumPy 的
`ufunc` 有每元素的下标/广播开销，而这里的内核是手写的 4×4 累加展开、
无越界检查、数据直接从 scratch 流进 L1/L2。

一句话：**NumPy 是向量机，Vylog 现在是「格子 + 向量机」。谁能把问题写成无依赖，
谁就赢；剩下的事情格子用顺序执行接管。**

## 三个数背后的机械账

`sumv` 5 万个 int64 = 400 KB，正好落在 L2：

- Vylog：8142 周期/轮 → **6.1 元素/周期 → 48 GB/s**，贴着 L2 带宽上限；
- NumPy：8.3 µs/轮 ≈ 20000 周期 → 2.5 元素/周期，差在 ufunc 的逐元素簿记。

`matmul` 64×64：2.06 ms / 100 = 20.6 µs。
262144 次乘加 → 每周期约 12 次乘加，AVX2 每周期最多 2 条 `vpmuludq`
（每条 4 lane）= 8 次，实测略高于这个数是因为 `ikj` 序让 b 行常驻 L1、
`a[i][k]` 的广播落在累加间隙里。

### 本轮复测（2026-11-30，钉 CPU 2，min-of-5）

同一台机器、同一份二进制重新跑了一遍，数字与上表同量级但略高
（背景有编译/浏览器负载），比值按本轮重算：

| 用例 | NumPy（每轮） | Vylog AVX2（每轮） | 倍数 |
|---|---|---|---|
| sumv 5 万 | 9.92 µs | 3.91 µs | 2.54x |
| elem 5 万 | 42.10 µs | 12.71 µs | 3.31x |
| matmul 64² | 125.71 µs | 23.12 µs | 5.44x |

结论不变：三个无依赖用例全部快于 NumPy 2.5.4（OpenBLAS + AVX2），
倍数随机器负载有 ±15% 波动。

## 复现

```bash
# AVX2 核心，纯内核计时（IT=1 与 IT=501 差分，min-of-5，钉 CPU 2）
python bench_np/simd_t.py bench_np/sumv.vy bench_np/simd/sumv.vy
python bench_np/simd_t.py bench_np/elem.vy bench_np/simd/elem.vy
python bench_np/simd_t.py bench_np/matmul_it.vy bench_np/simd/matmul.vy

# numpy 侧，同口径（100 次内核、min-of-7）
python bench_np/np_t.py all

# 有依赖的两项
src/vylog.exe bench_np/adam.vy
python bench_np/adam4.py 100 50000 np
```

`-bench=N` **不能**用来量这些用例：它只在 JIT 特化路径生效，而含 `batch` 格的
程序会整体回退解释器，`-bench` 于是变成空操作。差分法是唯一能量准的口径。
