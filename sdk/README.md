# Vylog SDK

写 Vylog 程序需要的东西都在这一个文件夹里。

```
sdk/
  bin/vylog.exe      解释器 + 编译器（同一个可执行文件）
  bin/FASM.EXE       如果你想自己重建运行时
  AGENTS.md          语言说明书 —— 从这里开始
  examples/          能跑的例子
  run.bat            一键跑 example
  build-runtime.bat  从 src/ 重建 vylog.exe
```

## 三十秒上手

```
cd sdk\examples
..\bin\vylog.exe 01_hello.vy
```

输出：

```
  output:7 3 20 60
```

## 写你自己的程序

```vylog
var s = 0
var i = 0
while i < 10 {
  s = s + i
  i = i + 1
}
print s
```

存成 `x.vy`，然后 `vylog.exe x.vy`。

## 编译成独立 exe

```
vylog.exe x.vy -aot=x.exe
```

产出 PE64，不依赖运行时。启动成本从 ~16 ms 降到 ~1 ms。

## 这门语言是什么

**程序是一张格子表，主循环顺序走它。** 一格 64 字节：

```
[op:8][A:8][B:8][next:8][ver:8][true:8][false:8][aux:8]
```

没有函数、没有对象、没有栈。但表是**可写的**——程序运行期能造新格子、
改已有格子。这是别的语言没有的东西。

完整说明看 `AGENTS.md`。

## 例子

| 文件 | 演示 |
|---|---|
| `01_hello.vy` | 变量、数组、循环、打印 |
| `02_lib.vy` | 库 = 一段格子 + 一条 ABI |
| `03_files.vy` | 文件读写、追加、删除 |
| `04_stderr.vy` | stdout / stderr 分离 |
| `05_vectors.vy` | AVX2 向量内核 |
