package main

import (
	"fmt"
	"time"
)

func main() {
	const n uint64 = 2000000
	var total uint64
	t0 := time.Now()
	for i := uint64(0); i < n; i++ {
		tmp := i*37 + 11
		amt := tmp - (tmp/100)*100
		if amt < 20 {
			total += amt * 3
		}
		if amt < 50 {
			total += amt * 2
		}
		if amt < 80 {
			total += amt
		}
		if amt > 90 {
			total += 5
		}
		total += 7
	}
	fmt.Printf("total= %d\nelapsed= %d ns\n", total, time.Since(t0).Nanoseconds())
}
