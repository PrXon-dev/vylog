# Vylog vs NumPy

NumPy 2.5.4（OpenBLAS 0.3.34，AVX2）。全部单线程、内核段计时、min-of-5..7、
**每个用例的结果值与 NumPy 逐位核对一致**。

机器：Intel Core 5 205H（4 P + 4 E），Windows 11。
Vylog 侧报 `kernel wall (ns)`（不含编译）；NumPy 侧 `perf_counter`。

## 结果

| 用例 | 形状 | NumPy | **Vylog** | 倍数 |
|---|---|---|---|---|
| Adam 定点 100 轮 × 5 万参数 | 顺序依赖，逐元素三元更新 | 102.3 ms | **45.0 ms** | **Vylog 快 2.27×** |
| 元素级 `c=a+b*2` 100×5 万 | 无依赖，纯向量化 | **3.76 ms** | 4.59 ms | numpy 快 1.22× |
| 归约 `sum(a)` 100×5 万 | 无依赖，可 SIMD | **0.775 ms** | 2.61 ms | numpy 快 3.4× |
| matmul 64×64 int64 | BLAS | **0.088 ms** | 0.290 ms | numpy 快 3.3× |
| matmul 64×64 float64 | BLAS | **0.033 ms** | — | 无浮点 |
| 顺序归约 `s=(s*2+a[i])/3` 100×5 万 | 完全串行 | 292.7 ms¹ | **22.4 ms** | **Vylog 快 13×** |

¹ 这一行 NumPy 只能退回 Python 循环（`np` 没有提供逐元素依赖的 API），
所以它衡量的是「NumPy + Python 循环」，不是 NumPy 的向量化能力。仅作参考。

## 怎么读这张表

**NumPy 赢的地方全是「无依赖 + 可向量化」**：元素级三元运算、归约、BLAS。
这类问题 AVX2 一次吃 4 个 int64，标量路径没有任何胜算。这不是 Vylog 的实现
问题——**是「有没有 SIMD」的问题**。

**Vylog 赢的地方是「有依赖」**：Adam 每一步的 `m/v/w` 都依赖同一下标的上一步，
向量化无从下手；NumPy 只能退回标量循环，而它的标量循环要走 Python 解释器
（102ms 里绝大部分是 numpy 的 per-element 开销）。Vylog 是把整个循环编成
原生直线码再跑，所以快 2.27 倍。

一句话：**NumPy 是向量机，Vylog 是标量机。谁能把问题写成无依赖，谁就赢。**

## 复现

```bash
src/vylog.exe -f bench_np/adam.vy
python bench_np/adam4.py 100 50000 np
python bench_np/adam4.py 100 50000 py
```
