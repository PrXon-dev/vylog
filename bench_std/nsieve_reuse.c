// nsieve：数组只分配一次、循环内复用 —— 纯算法成本，零分配零缺页。
// 这是唯一能同时对齐 Vylog 的版本：Vylog 的 scratch 是进程启动时一次性
// 提交的固定 8MB，三轮筛选都不再碰页表。
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <windows.h>

typedef unsigned long long cell_t;

static cell_t *g_flags;

static void nsieve(int m) {
  unsigned int count = 0, i, j;
  cell_t *flags = g_flags;
  memset(flags, 1, (size_t)m * sizeof(cell_t));   // u64：memset 1 = 每字节全 1

  for (i = 2; i < (unsigned)m; ++i)
    if (flags[i]) {
      ++count;
      for (j = i << 1; j < (unsigned)m; j += i)
        flags[j] = 0;
    }

  printf("Primes up to %8u %8u\n", m, count);
}

int main(int argc, char **argv) {
  int n = argc > 1 ? atoi(argv[1]) : 4;
  LARGE_INTEGER f, a, b;
  QueryPerformanceFrequency(&f);
  int ms[3];
  for (int i = 0; i < 3; i++) ms[i] = 10000 << (n - i);

  g_flags = (cell_t *)malloc((size_t)ms[0] * sizeof(cell_t));
  memset(g_flags, 0, (size_t)ms[0] * sizeof(cell_t));   // 预热页表

  QueryPerformanceCounter(&a);
  for (int i = 0; i < 3; i++) nsieve(ms[i]);
  QueryPerformanceCounter(&b);

  long long ns = (b.QuadPart - a.QuadPart) * 1000000000LL / f.QuadPart;
  printf("elapsed (ns): %lld\n", ns);
  free(g_flags);
  return 0;
}
