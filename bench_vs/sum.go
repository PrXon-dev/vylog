package main

import (
	"fmt"
	"time"
)

func main() {
	const n uint64 = 3000000
	var s uint64
	t0 := time.Now()
	for i := uint64(0); i < n; i++ {
		s += i * i
	}
	el := time.Since(t0)
	fmt.Printf("sum= %d\nelapsed= %d ns\n", s, el.Nanoseconds())
}
