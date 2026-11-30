use std::{env,time};
fn nsieve(n: usize) -> usize {
    let mut f = vec![0u8; n];
    for i in 2..n { f[i] = 1; }
    let mut c = 0usize;
    for i in 2..n { if f[i] == 1 { let mut k = i+i; while k < n { f[k] = 0; k += i; } c += 1; } }
    c
}
fn fib(n: u64) -> u64 {
    let (mut a, mut b) = (0u64, 1u64);
    for _ in 0..n { let t = a.wrapping_add(b); a = b; b = t; }
    a
}
fn main(){
    let which = env::args().nth(1).unwrap_or("nsieve".into());
    let p: u64 = env::args().nth(2).and_then(|s| s.parse().ok()).unwrap_or(1000000);
    let reps: usize = env::args().nth(3).and_then(|s| s.parse().ok()).unwrap_or(7);
    let mut best = time::Duration::from_secs(3600);
    let mut out = 0u64;
    for _ in 0..reps {
        let t0 = time::Instant::now();
        out = if which == "nsieve" { nsieve(p as usize) as u64 } else { fib(p) };
        let d = t0.elapsed();
        if d < best { best = d; }
    }
    println!("result={}  kernel={:.3} ms", out, best.as_secs_f64()*1000.0);
}
