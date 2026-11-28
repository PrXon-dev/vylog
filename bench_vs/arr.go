package main

import (
	"fmt"
	"time"
)

func main() {
	const n = 10000000
	a := []uint64{1, 2, 3, 4, 5, 6, 7, 8}
	var s, j uint64
	t0 := time.Now()
	for i := 0; i < n; i++ {
		s += a[j]
		j++
		if j == 8 {
			j = 0
		}
	}
	fmt.Printf("sum= %d\nelapsed= %d ns\n", s, time.Since(t0).Nanoseconds())
}
