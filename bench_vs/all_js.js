// 六语言跑分 · V8 (Node) 版
// JS 的数字是双精度浮点，不能精确表示 64 位整数。为了让结果与 C/Go 可比，
// 用 BigInt 做 64 位运算 —— 这会比浮点慢很多，是 JS 在这个场景的真实代价。
'use strict';

function now_ns() {
  const [s, ns] = process.hrtime();
  return s * 1e9 + ns;
}

function b_sum(n) {
  let s = 0n;
  for (let i = 0n; i < n; i++) s += i * i;
  return s;
}

function b_biz(n) {
  let total = 0n;
  for (let i = 0n; i < n; i++) {
    const tmp = i * 37n + 11n;
    const amt = tmp - (tmp / 100n) * 100n;
    if (amt < 20n) total += amt * 3n;
    if (amt < 50n) total += amt * 2n;
    if (amt < 80n) total += amt;
    if (amt > 90n) total += 5n;
    total += 7n;
  }
  return total;
}

const M = (1n << 64n) - 1n;

// core.vy: 6 条 LCG 链，常数 1664525 / 1013904223，末尾六者相加
function b_core(n) {
  let a = 1n, b = 2n, c = 3n, d = 4n, e = 5n, f = 6n;
  for (let i = 0n; i < n; i++) {
    a = (a * 1664525n + 1013904223n) & M;
    b = (b * 1664525n + 1013904223n) & M;
    c = (c * 1664525n + 1013904223n) & M;
    d = (d * 1664525n + 1013904223n) & M;
    e = (e * 1664525n + 1013904223n) & M;
    f = (f * 1664525n + 1013904223n) & M;
  }
  return (a + b + c + d + e + f) & M;
}

function b_arr(n) {
  const a = [1n, 2n, 3n, 4n, 5n, 6n, 7n, 8n];
  let s = 0n, j = 0;
  for (let i = 0n; i < n; i++) {
    s += a[j];
    j++;
    if (j === 8) j = 0;
  }
  return s;
}

const cases = [
  ['sum', b_sum, 3000000n],
  ['biz', b_biz, 2000000n],
  ['core', b_core, 200000n],
  ['arr', b_arr, 1000000n],
];

for (const [name, fn, n] of cases) {
  fn(n);
  let best = Infinity, r = 0n;
  for (let k = 0; k < 3; k++) {
    const t0 = now_ns();
    r = fn(n);
    const dt = now_ns() - t0;
    if (dt < best) best = dt;
  }
  console.log(`${name.padEnd(6)} ${best.toFixed(3).padStart(12)} ns  result=${r}`);
}
