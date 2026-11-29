// nsieve：零初始化语义（0 = 素数），与 Go 的 make([]bool, n) 完全同构。
// 用途：把「数组初始化成本」从实现速度里单独分离出来。
#include <stdio.h>
#include <stdlib.h>
#include <windows.h>

typedef unsigned long long cell_t;

static void nsieve(int m) {
  unsigned int count = 0, i, j;
  cell_t *flags = (cell_t *)calloc((size_t)m, sizeof(cell_t));  // 零页，不实际写

  for (i = 2; i < (unsigned)m; ++i)
    if (!flags[i]) {
      ++count;
      for (j = i << 1; j < (unsigned)m; j += i)
        flags[j] = 1;
    }

  free(flags);
  printf("Primes up to %8u %8u\n", m, count);
}

int main(int argc, char **argv) {
  int n = argc > 1 ? atoi(argv[1]) : 4;
  LARGE_INTEGER f, a, b;
  QueryPerformanceFrequency(&f);
  int ms[3];
  for (int i = 0; i < 3; i++) ms[i] = 10000 << (n - i);

  QueryPerformanceCounter(&a);
  for (int i = 0; i < 3; i++) nsieve(ms[i]);
  QueryPerformanceCounter(&b);

  long long ns = (b.QuadPart - a.QuadPart) * 1000000000LL / f.QuadPart;
  printf("elapsed (ns): %lld\n", ns);
  return 0;
}
