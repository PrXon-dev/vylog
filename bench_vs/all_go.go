package main

import (
	"fmt"
	"os"
	"strconv"
	"time"
)

var sink uint64

// opaque 从命令行派生，防止编译器把循环化简成闭式解或整段删除。
var opaque uint64

func bSum(n uint64) uint64 {
	s := uint64(0)
	for i := uint64(0); i < n; i++ {
		s += i * i
	}
	sink = s
	return s
}

func bBiz(n uint64) uint64 {
	total := uint64(0)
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
	sink = total
	return total
}

// core.vy: 6 条 LCG 链，常数 1664525 / 1013904223，末尾六者相加
func bCore(n uint64) uint64 {
	a, b, c, d, e, f := uint64(1), uint64(2), uint64(3), uint64(4), uint64(5), uint64(6)
	for i := uint64(0); i < n; i++ {
		a = a*1664525 + 1013904223
		b = b*1664525 + 1013904223
		c = c*1664525 + 1013904223
		d = d*1664525 + 1013904223
		e = e*1664525 + 1013904223
		f = f*1664525 + 1013904223
	}
	r := a + b + c + d + e + f
	sink = r
	return r
}

func bArr(n uint64) uint64 {
	a := [8]uint64{1, 2, 3, 4, 5, 6, 7, 8}
	s := uint64(0)
	j := uint64(0)
	for i := uint64(0); i < n; i++ {
		s += a[j]
		j++
		if j == 8 {
			j = 0
		}
	}
	sink = s
	return s
}

type cas struct {
	name string
	fn   func(uint64) uint64
	n    uint64
	rep  int64
}

func main() {
	if len(os.Args) > 1 {
		opaque = uint64(len(os.Args[1])) - uint64(len(os.Args[1]))
	}
	cases := []cas{
		{"sum", bSum, 3000000, 20},
		{"biz", bBiz, 2000000, 20},
		{"core", bCore, 200000, 100},
		{"arr", bArr, 1000000, 100},
	}
	for _, c := range cases {
		n := c.n + opaque
		c.fn(n)
		best := int64(1 << 62)
		var r uint64
		for k := 0; k < 9; k++ {
			t0 := time.Now()
			for q := int64(0); q < c.rep; q++ {
				r = c.fn(n)
			}
			d := time.Since(t0).Nanoseconds() / c.rep
			if d < best {
				best = d
			}
		}
		fmt.Printf("%-6s %12.3f ns  result=%d\n", c.name, float64(best), r)
	}
	_ = strconv.Itoa
}
