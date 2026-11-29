// nsieve with internal QPC timing —— 与 Vylog 的 "kernel wall (ns)" 同口径
// 用法: nsieve_timed.exe 4 [u8|u64]
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <windows.h>

#ifdef USE_U64
typedef unsigned long long cell_t;
#define SET_TRUE(x) ((x) = 1ULL)
#else
typedef unsigned char cell_t;
#define SET_TRUE(x) ((x) = 1)
#endif

static void nsieve(int m) {
  unsigned int count = 0, i, j;
  cell_t *flags = (cell_t *)malloc((size_t)m * sizeof(cell_t));
  for (i = 0; i < (unsigned)m; ++i) SET_TRUE(flags[i]);

  for (i = 2; i < (unsigned)m; ++i)
    if (flags[i]) {
      ++count;
      for (j = i << 1; j < (unsigned)m; j += i)
        flags[j] = 0;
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
