# Web 后端对比

用 Vylog 写的极简 HTTP/1.1 服务器，与 Python `http.server` 同台比对。

## 实现边界

- **不链接 CRT**：运行时的 I/O 只走 `kernel32` 与 `ws2_32`，是系统调用层，不是 C 标准库。
- **语言层只有 8 个系统调用编号**：`0 WSAStartup`、`1 socket`、`2 bind`、`3 listen`、
  `4 accept`、`5 recv`、`6 send`、`7 closesocket`。全部经由一格 `sys`。
- `bind` 的 `sockaddr_in` 由运行时构造：程序只传 `(fd, port)`。

## 文件

| 文件 | 说明 |
|---|---|
| `web.vy` | 一连接一请求（`Connection: close`），压 accept/close 成本 |
| `web_ka.vy` | keep-alive，压格子本身吞吐 |
| `load.py` | 单连接顺序请求的压测器 |
| `run_py.py` | Python `http.server` 参照物 |

## 跑法

```bash
# Vylog JIT
src/vylog.exe bench_web/web_ka.vy &
python bench_web/load.py 8082 2000

# Vylog AOT
src/vylog.exe bench_web/web_ka.vy -aot=web_ka.exe
./web_ka.exe &
python bench_web/load.py 8082 2000

# Python 参照物
python bench_web/run_py.py &
python bench_web/load.py 8081 2000
```

## 实测（本机，单连接顺序请求，2000 次）

| 实现 | QPS | 相对 Python |
|---|---|---|
| Vylog AOT | **26,083** | 3.9x |
| Vylog JIT | **20,729** | 3.1x |
| Python `http.server` | 6,646 | 1.0x |

一连接一请求模式（`web.vy`）：单连接 210 QPS，8 并发 1,575 QPS。
这个数字的瓶颈是 TCP 握手/挥手，不是格子。

## 诚实标注

- 两个服务器**都只返回固定响应**，没有解析路由、没有读请求体。这是吞吐基线，不是完整 Web 框架。
- Python 参照物是 `ThreadingTCPServer` + `HTTP/1.1`，属于标准库中最接近的形态。
- Vylog 的 `sys` 不进 JIT（触碰 Win64 调用约定），所以两种模式的差异只在启动，不在热路径。
