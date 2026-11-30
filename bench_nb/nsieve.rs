use std::env;
fn main(){
    let n: usize = env::args().nth(1).and_then(|s| s.parse().ok()).unwrap_or(1000000);
    let mut f = vec![0u8; n];
    for i in 2..n { f[i] = 1; }
    let mut c = 0usize;
    for i in 2..n { if f[i] == 1 { let mut k = i+i; while k < n { f[k] = 0; k += i; } c += 1; } }
    println!("{}", c);
}
