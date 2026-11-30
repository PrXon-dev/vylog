// 七语言跑分 · Rust 版
// 算法与 bench_vs/*.vy、all_c.c 逐字对应。计时用 QPC，取 min-of-9。
// black_box 防止 LLVM 把循环折叠成闭式解。
use std::time::Instant;

#[inline(never)]
fn b_sum(n: u64) -> u64 {
    // LLVM 的 SCEV 会把「求和 i*i」直接换成闭式解 n(n+1)(2n+1)/6，循环整体
    // 消失（实测 0 ns）。gcc/Go 都不做这个变换，所以只有 Rust 需要屏障。
    // mask 取运行期未知的 0：它在循环外算一次，循环内只剩一条 xor，
    // 但优化器无法证明它是 0，于是整条代数恒等式不成立，循环保住。
    let mask = std::hint::black_box(0u64);
    let mut s: u64 = 0;
    for i in 0..n {
        s = s.wrapping_add(i.wrapping_mul(i) ^ mask);
    }
    std::hint::black_box(s)
}

#[inline(never)]
fn b_biz(n: u64) -> u64 {
    let mut total: u64 = 0;
    for i in 0..n {
        let tmp = i.wrapping_mul(37).wrapping_add(11);
        let amt = tmp.wrapping_sub((tmp / 100).wrapping_mul(100));
        if amt < 20 {
            total = total.wrapping_add(amt.wrapping_mul(3));
        }
        if amt < 50 {
            total = total.wrapping_add(amt.wrapping_mul(2));
        }
        if amt < 80 {
            total = total.wrapping_add(amt);
        }
        if amt > 90 {
            total = total.wrapping_add(5);
        }
        total = total.wrapping_add(7);
    }
    std::hint::black_box(total)
}

#[inline(never)]
fn b_core(n: u64) -> u64 {
    let (mut a, mut b, mut c) = (1u64, 2u64, 3u64);
    let (mut d, mut e, mut f) = (4u64, 5u64, 6u64);
    for _ in 0..n {
        a = a.wrapping_mul(1664525).wrapping_add(1013904223);
        b = b.wrapping_mul(1664525).wrapping_add(1013904223);
        c = c.wrapping_mul(1664525).wrapping_add(1013904223);
        d = d.wrapping_mul(1664525).wrapping_add(1013904223);
        e = e.wrapping_mul(1664525).wrapping_add(1013904223);
        f = f.wrapping_mul(1664525).wrapping_add(1013904223);
    }
    std::hint::black_box(
        a.wrapping_add(b)
            .wrapping_add(c)
            .wrapping_add(d)
            .wrapping_add(e)
            .wrapping_add(f),
    )
}

#[inline(never)]
fn b_arr(n: u64) -> u64 {
    let a: [u64; 8] = [1, 2, 3, 4, 5, 6, 7, 8];
    let mut s: u64 = 0;
    let mut j: u64 = 0;
    for _ in 0..n {
        s = s.wrapping_add(a[j as usize]);
        j += 1;
        if j == 8 {
            j = 0;
        }
    }
    std::hint::black_box(s)
}

fn bench(name: &str, f: fn(u64) -> u64, n: u64, rep: u32) {
    f(n);
    let mut best = u128::MAX;
    let mut r = 0u64;
    for _ in 0..9 {
        let t0 = Instant::now();
        for _ in 0..rep {
            r = f(n);
        }
        let dt = t0.elapsed().as_nanos() / rep as u128;
        if dt < best {
            best = dt;
        }
    }
    println!("{:<6} {:>12.3} ns  result={}", name, best as f64, r);
}

fn main() {
    // n 从命令行读，运行期未知，LLVM 无法把 b_sum 折成闭式解；
    // 同时轮次与 .vy 逐字一致（早期版本把 +1 并进 n，导致结果值全部错位）。
    let n: u64 = std::env::args()
        .nth(1)
        .and_then(|s| s.parse().ok())
        .unwrap_or(3_000_000);
    bench("sum", b_sum, n, 20);
    bench("biz", b_biz, n + 2_000_000 - 3_000_000, 20);
    bench("core", b_core, n + 200_000 - 3_000_000, 100);
    bench("arr", b_arr, n + 1_000_000 - 3_000_000, 100);
}
