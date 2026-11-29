// fannkuch-redux 参考实现：直接移植 D 版，用于和 fannkuch.vy 逐项对账
#include <stdio.h>
#include <stdlib.h>

static int perm1[32], perm[32], count[32];

int main(int argc, char **argv) {
  int n = argc > 1 ? atoi(argv[1]) : 7;
  for (int i = 0; i < n; i++) perm1[i] = i;
  unsigned maxFlips = 0, permCount = 0, checksum = 0;
  int r = n;
  for (;;) {
    while (r > 1) { count[r-1] = r; r--; }
    for (int i = 0; i < n; i++) perm[i] = perm1[i];
    unsigned flips = 0;
    int k = perm[0];
    while (k != 0) {
      int k2 = (k+1) >> 1;
      for (int i = 0; i < k2; i++) {
        int j = k - i;
        int t = perm[i]; perm[i] = perm[j]; perm[j] = t;
      }
      flips++;
      k = perm[0];
    }
    if (flips > maxFlips) maxFlips = flips;
    checksum += (permCount % 2 == 0) ? flips : -(int)flips;
    for (;;) {
      if (n == r) {
        printf("%u\nPfannkuchen(%d) = %u\n", checksum, n, maxFlips);
        return 0;
      }
      int perm0 = perm1[0];
      for (int i = 0; i < r; i++) {
        int j = i + 1;
        int t = perm1[i]; perm1[i] = perm1[j]; perm1[j] = t;
      }
      perm1[r] = perm0;
      if (--count[r] > 0) break;
      r++;
    }
    permCount++;
  }
}
