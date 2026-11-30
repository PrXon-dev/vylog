use std::env;
fn main(){
    let n: u64 = env::args().nth(1).and_then(|s| s.parse().ok()).unwrap_or(32);
    let (mut a, mut b) = (0u64, 1u64);
    for _ in 0..n { let t = a + b; a = b; b = t; }
    println!("{}", a);
}
