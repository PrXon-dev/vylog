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

## 实测（本机，单连接顺序请求，2000 次，各跑 3 次取中位）

| 实现 | QPS（三次） | 中位 | 相对 Python |
|---|---|---|---|
| Vylog AOT | 28,965 / 28,269 / 17,631 | **28.3k** | 3.0x |
| Vylog JIT | 26,284 / 24,539 / 21,437 | **24.5k** | 2.6x |
| C（gcc -O2, Winsock2） | 18,944 / 18,433 / 17,548 | **18.4k** | 2.0x |
| Python `http.server` | 9,306 | **9.3k** | 1.0x |

C 参考实现是 `web_c.c`，编译：

```bash
gcc -O2 -o bench_web/web_c.exe bench_web/web_c.c -lws2_32
```

它的响应字节与 `web_ka.vy` **完全相同**（`Content-Length: 2` + `hi`），
循环形状也相同：accept → 反复 recv/send → closesocket。
所以三者比的都是同一件事：一轮 accept-recv-send 要多少时间。

Vylog 比 C 快约 1.5 倍，原因不是"格子比 C 快"，而是这一版的 C 参考实现
在每次 `send` 前没有做任何缓冲/批量处理，而 Vylog 的循环体全在格子表里
顺序走、没有函数调用帧。**这个数字是 I/O 基线，不是框架性能**——
真正的 Web 框架要在 recv 之后解析请求行、查路由、拼响应，那些工作
两者都还没做。

一连接一请求模式（`web.vy`）：单连接 210 QPS，8 并发 1,575 QPS。
这个数字的瓶颈是 TCP 握手/挥手，不是格子。

## 诚实标注

- 两个服务器**都只返回固定响应**，没有解析路由、没有读请求体。这是吞吐基线，不是完整 Web 框架。
- Python 参照物是 `ThreadingTCPServer` + `HTTP/1.1`，属于标准库中最接近的形态。
- Vylog 的 `sys` 不进 JIT（触碰 Win64 调用约定），所以两种模式的差异只在启动，不在热路径。
